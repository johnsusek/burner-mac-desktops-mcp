import CoreGraphics
import Foundation
import ImageIO
import os

// Captures come from a Screen Sharing viewer attached to the burner session, so the agent needs no Screen Recording
// grant, and the viewer itself turns on rendering of Metal content in a switched-out session.
extension Burner {
  public static func displays(user: String) async throws -> [Display] {
    let response = try await send("displays", user: user)
    guard response.ok else { throw BurnerError.refused(response.output) }
    let all = try JSONDecoder().decode([Display].self, from: Data(response.output.utf8))
    // The agent runs as the burner account, so its frames are checked before they size a capture.
    let bounds = CGRect(x: -100_000, y: -100_000, width: 200_000, height: 200_000)
    guard all.allSatisfy({ $0.frame.size.width >= 1 && $0.frame.size.height >= 1 && bounds.contains($0.frame) }) else { throw BurnerError.refused("the agent reported unusable displays: \(response.output)") }
    return all
  }

  // The framebuffer is the union of the displays at one scale. Displays at different scales have no single mapping,
  // so they are refused rather than captured misaligned.
  static func framebufferLayout(_ viewer: Viewer, _ displays: [Display]) throws -> (origin: CGPoint, scale: Double) {
    let union = displays.map(\.frame).reduce(CGRect.null) { $0.union($1) }
    let scale = Double(viewer.width) / union.width
    guard abs(Double(viewer.height) - union.height * scale) < 1 else { throw BurnerError.screenSharing("the \(viewer.width)x\(viewer.height) framebuffer doesn't match displays spanning \(union.width)x\(union.height) points; displays at different scales aren't supported") }
    return (union.origin, scale)
  }

  static func captureArea(_ viewer: Viewer, _ area: CGRect, _ layout: (origin: CGPoint, scale: Double)) throws -> Canvas {
    let pixels = { (value: Double) in Int((value * layout.scale).rounded()) }
    guard pixels(area.width) >= 1, pixels(area.height) >= 1 else { throw BurnerError.refused("\(area) is smaller than a pixel") }
    return try viewer.capture(x: pixels(area.minX - layout.origin.x), y: pixels(area.minY - layout.origin.y), width: pixels(area.width), height: pixels(area.height))
  }

  // Captures the main display, or a region in points that fits on one display, at `scale` pixels per point, or at the
  // display's own scale when it is nil. Also returns how the PNG's pixels map back to the points that pointer commands take.
  public static func shot(user: String, region: CGRect? = nil, scale: Double? = nil) async throws -> (png: Data, mapping: String) {
    let (png, image) = try await captureShot(user: user, region: region, scale: scale, maximumEdge: nil)
    return (png, mapping(image.origin, image.scale))
  }

  package static func captureShot(user: String, region: CGRect?, display: UInt32? = nil, scale: Double? = nil, maximumEdge: Int?) async throws -> (png: Data, image: ImageArea) {
    let (area, displays) = try await captureLayout(user, region: region, display: display)
    let scale = outputScale(area, scale, maximumEdge: maximumEdge)
    let password = try ScreenSharing.password(user: user)

    return try await offThread {
      let viewer = try ScreenSharing.attach(user: user, password: password)
      let layout = try framebufferLayout(viewer, displays)
      var image = try captureArea(viewer, area, layout).image
      if let scale { image = resized(image, width: Int((area.width * scale).rounded()), height: Int((area.height * scale).rounded())) }
      return (try encode(image, as: "public.png"), ImageArea(origin: area.origin, scale: scale ?? layout.scale, width: image.width, height: image.height))
    }
  }

  private static func captureLayout(_ user: String, region: CGRect? = nil, display: UInt32? = nil) async throws -> (area: CGRect, displays: [Display]) {
    let all = try await displays(user: user)
    if let region, !all.contains(where: { $0.frame.contains(region) }) { throw BurnerError.refused("region \(region) does not fit on one display") }
    if let region { return (region, all) }

    if let display {
      guard let chosen = all.first(where: { $0.id == display }) else { throw BurnerError.refused("no display \(display); the display ids are \(all.map { String($0.id) }.joined(separator: ", "))") }
      return (chosen.frame, all)
    }

    guard let main = all.first(where: \.main) ?? all.first else { throw BurnerError.refused("the burner session has no display") }
    return (main.frame, all)
  }

  private static func outputScale(_ area: CGRect, _ scale: Double?, maximumEdge: Int?) -> Double? {
    guard let maximumEdge else { return scale }
    return min(scale ?? 1, Double(maximumEdge) / max(area.width, area.height))
  }

  public static func mapping(_ origin: CGPoint, _ scale: Double) -> String {
    String(format: "pixel px,py is point %g + px/%g, %g + py/%g", origin.x, scale, origin.y, scale)
  }

  // JPEG frames of the main display at `scale` pixels per point, about `fps` a second, until the caller stops iterating.
  // Frames keep coming while the screen is unchanged; only changed areas are fetched after the first.
  public static func stream(user: String, scale: Double = 1, fps: Int = 4) -> AsyncThrowingStream<Data, Error> {
    streamFrames(user: user, scale: scale, fps: fps) { jpeg, _ in jpeg }
  }

  package static func mappedStream(user: String, display: UInt32?, maximumEdge: Int) -> AsyncThrowingStream<(jpeg: Data, image: ImageArea), Error> {
    streamFrames(user: user, display: display, scale: 1, fps: 4, maximumEdge: maximumEdge) { ($0, $1) }
  }

  private static func streamFrames<Frame>(user: String, display: UInt32? = nil, scale: Double, fps: Int, maximumEdge: Int? = nil, frame: @escaping (Data, ImageArea) -> Frame) -> AsyncThrowingStream<Frame, Error> {
    AsyncThrowingStream { continuation in
      let stopped = OSAllocatedUnfairLock(initialState: false)
      continuation.onTermination = { _ in stopped.withLock { $0 = true } }

      Task {
        do {
          let (area, displays) = try await captureLayout(user, display: display)
          let outputScale = outputScale(area, scale, maximumEdge: maximumEdge) ?? scale
          let width = Int((area.width * outputScale).rounded())
          let height = Int((area.height * outputScale).rounded())
          let image = ImageArea(origin: area.origin, scale: outputScale, width: width, height: height)
          let password = try ScreenSharing.password(user: user)

          try await offThread {
            let viewer = try ScreenSharing.attach(user: user, password: password)
            var canvas = try captureArea(viewer, area, try framebufferLayout(viewer, displays))
            let size = (viewer.width, viewer.height)
            let interval = 1 / Double(fps)
            var waiting = false

            while !stopped.withLock({ $0 }) {
              let started = Date()

              if !waiting {
                try viewer.request(canvas, incremental: true)
                waiting = true
              }

              if viewer.readable(within: interval), try viewer.applyUpdate(&canvas) != nil { waiting = false }
              guard (viewer.width, viewer.height) == size else { throw BurnerError.screenSharing("the burner session's displays changed during the stream") }

              continuation.yield(frame(try encode(resized(canvas.image, width: width, height: height), as: "public.jpeg", quality: 0.6), image))
              let rest = interval - Date().timeIntervalSince(started)
              if rest > 0 { usleep(UInt32(rest * 1_000_000)) }
            }
          }

          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
    }
  }

  static func resized(_ image: CGImage, width: Int, height: Int) -> CGImage {
    let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: image.colorSpace!, bitmapInfo: info)!
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
  }

  static func encode(_ image: CGImage, as type: String, quality: Double = 1) throws -> Data {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { throw BurnerError.refused("could not encode \(type)") }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw BurnerError.refused("could not encode \(type)") }
    return data as Data
  }
}
