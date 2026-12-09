import AppKit
import CoreImage
import Foundation
import ScreenCaptureKit
import StagehandShared
import os

// Runs async work to completion from one of the agent's plain connection threads.
func blocking<Value>(_ body: @escaping () async throws -> Value) throws -> Value {
  let done = DispatchSemaphore(value: 0)
  nonisolated(unsafe) var result: Result<Value, Error>?
  Task {
    do { result = .success(try await body()) } catch { result = .failure(error) }
    done.signal()
  }
  done.wait()
  return try result!.get()
}

func displays() async throws -> [SCDisplay] {
  let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
  guard !content.displays.isEmpty else { throw CommandError("ScreenCaptureKit sees no display (is Screen Recording granted?)") }
  return content.displays
}

func mainDisplay(_ all: [SCDisplay]) -> SCDisplay { all.first { $0.displayID == CGMainDisplayID() } ?? all[0] }

// The PNG goes back over the socket, so no screenshot of the stage screen is left world-readable in the shared folder.
// Also returns how the PNG's pixels map back to the points that pointer commands take.
func shot(_ args: [String]) async throws -> (png: Data, mapping: String) {
  let regionArgs = args.filter { $0 != "--1x" }
  guard regionArgs.count <= 1 else { throw CommandError("usage: shot [x,y,w,h] [--1x]") }
  let region = try regionArgs.first.map(rect)
  let all = try await displays()
  let display = try region.map { region -> SCDisplay in
    guard let match = all.first(where: { $0.frame.contains(region) }) else { throw CommandError("region \(regionArgs[0]) does not fit on one display") }
    return match
  } ?? mainDisplay(all)
  let filter = SCContentFilter(display: display, excludingWindows: [])
  let area = region?.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY) ?? CGRect(origin: .zero, size: display.frame.size)
  let scale = args.contains("--1x") ? 1 : CGFloat(filter.pointPixelScale)
  let configuration = SCStreamConfiguration()
  configuration.sourceRect = area
  configuration.width = Int((area.width * scale).rounded())
  configuration.height = Int((area.height * scale).rounded())
  configuration.showsCursor = false
  let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
  guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CommandError("could not encode the PNG") }
  let origin = region?.origin ?? display.frame.origin
  return (png, String(format: "pixel px,py is point %g + px/%g, %g + py/%g", origin.x, scale, origin.y, scale))
}

// Keeps the newest complete frame as a JPEG; the connection thread sends it at a steady rate, so an unchanged
// screen still produces frames and a closed client is noticed within one frame interval.
final class FrameSink: NSObject, SCStreamOutput, SCStreamDelegate {
  let latest = OSAllocatedUnfairLock<Data?>(initialState: nil)
  let stopped = OSAllocatedUnfairLock(initialState: false)
  let context = CIContext()
  let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

  func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .screen, let pixels = buffer.imageBuffer else { return }
    let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]
    guard let raw = attachments?.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
    let options = [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.6]
    guard let jpeg = context.jpegRepresentation(of: CIImage(cvPixelBuffer: pixels), colorSpace: colorSpace, options: options) else { return }
    latest.withLock { $0 = jpeg }
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    log("stream stopped: \(error)")
    stopped.withLock { $0 = true }
  }
}

func streamScreen(_ connection: Int32, _ args: [String]) {
  let fps = args.first.flatMap(Double.init) ?? 4
  let sink = FrameSink()
  let capture: SCStream
  let size: String

  guard (1...30).contains(fps) else {
    reply(connection, Response(ok: false, output: "usage: stream [FPS 1-30]"))
    return
  }

  do {
    (capture, size) = try blocking {
      let display = mainDisplay(try await displays())
      let configuration = SCStreamConfiguration()
      configuration.width = Int(display.frame.width)
      configuration.height = Int(display.frame.height)
      configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
      configuration.queueDepth = 3
      configuration.showsCursor = true
      let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration, delegate: sink)
      try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: DispatchQueue(label: "stagehand.stream"))
      try await stream.startCapture()
      return (stream, "\(configuration.width)x\(configuration.height)")
    }
  } catch {
    reply(connection, Response(ok: false, output: "could not start the stream: \(error)"))
    return
  }

  defer { try? blocking { try await capture.stopCapture() } }
  guard reply(connection, Response(ok: true, output: size)) else { return }
  log("streaming \(size) at \(fps) fps")

  while !sink.stopped.withLock({ $0 }) {
    usleep(UInt32(1_000_000 / fps))
    guard let frame = sink.latest.withLock({ $0 }) else { continue }
    guard writeAll(connection, encodeFrame(frame)) else { break }
  }

  log("stream ended")
}

@discardableResult
func reply(_ connection: Int32, _ response: Response) -> Bool {
  writeAll(connection, encodeFrame((try? JSONEncoder().encode(response)) ?? Data()))
}
