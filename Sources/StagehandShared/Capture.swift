import CoreGraphics
import Foundation
import ImageIO
import os

// Captures come from a Screen Sharing viewer attached to the stage session, so the agent needs no Screen Recording
// grant, and the viewer itself turns on rendering of Metal content in a switched-out session.
extension Stagehand {
  public static func displays(user: String) async throws -> [Display] {
    let response = try await send("displays", user: user)
    guard response.ok else { throw StagehandError.refused(response.output) }
    return try JSONDecoder().decode([Display].self, from: Data(response.output.utf8))
  }

  // The framebuffer is the union of the displays at one scale. Displays at different scales have no single mapping,
  // so they are refused rather than captured misaligned.
  static func framebufferLayout(_ viewer: Viewer, _ displays: [Display]) throws -> (origin: CGPoint, scale: Double) {
    let union = displays.map(\.frame).reduce(CGRect.null) { $0.union($1) }
    let scale = Double(viewer.width) / union.width
    guard abs(Double(viewer.height) - union.height * scale) < 1 else { throw StagehandError.screenSharing("the \(viewer.width)x\(viewer.height) framebuffer doesn't match displays spanning \(union.width)x\(union.height) points; displays at different scales aren't supported") }
    return (union.origin, scale)
  }

  static func captureArea(_ viewer: Viewer, _ area: CGRect, _ layout: (origin: CGPoint, scale: Double)) throws -> Canvas {
    let pixels = { (value: Double) in Int((value * layout.scale).rounded()) }
    return try viewer.capture(x: pixels(area.minX - layout.origin.x), y: pixels(area.minY - layout.origin.y), width: pixels(area.width), height: pixels(area.height))
  }

  // Captures the main display, or a region in points that fits on one display, at `scale` pixels per point, or at the
  // display's own scale when it is nil. Also returns how the PNG's pixels map back to the points that pointer commands take.
  public static func shot(user: String, region: CGRect? = nil, scale: Double? = nil) async throws -> (png: Data, mapping: String) {
    let all = try await displays(user: user)
    guard let main = all.first(where: \.main) ?? all.first else { throw StagehandError.refused("the stage session has no display") }
    if let region, !all.contains(where: { $0.frame.contains(region) }) { throw StagehandError.refused("region \(region) does not fit on one display") }
    let area = region ?? main.frame
    let password = try ScreenSharing.password(user: user)

    return try await offThread {
      let viewer = try ScreenSharing.attach(user: user, password: password)
      let layout = try framebufferLayout(viewer, all)
      var image = try captureArea(viewer, area, layout).image
      if let scale { image = resized(image, width: Int((area.width * scale).rounded()), height: Int((area.height * scale).rounded())) }
      return (try encode(image, as: "public.png"), mapping(area.origin, scale ?? layout.scale))
    }
  }

  public static func mapping(_ origin: CGPoint, _ scale: Double) -> String {
    String(format: "pixel px,py is point %g + px/%g, %g + py/%g", origin.x, scale, origin.y, scale)
  }

  // JPEG frames of the main display at `scale` pixels per point, about `fps` a second, until the caller stops iterating.
  // Frames keep coming while the screen is unchanged; only changed areas are fetched after the first.
  public static func stream(user: String, scale: Double = 1, fps: Int = 4) -> AsyncThrowingStream<Data, Error> {
    AsyncThrowingStream { continuation in
      let stopped = OSAllocatedUnfairLock(initialState: false)
      continuation.onTermination = { _ in stopped.withLock { $0 = true } }

      Task {
        do {
          let all = try await displays(user: user)
          guard let main = all.first(where: \.main) ?? all.first else { throw StagehandError.refused("the stage session has no display") }
          let password = try ScreenSharing.password(user: user)

          try await offThread {
            let viewer = try ScreenSharing.attach(user: user, password: password)
            var canvas = try captureArea(viewer, main.frame, try framebufferLayout(viewer, all))
            let interval = 1 / Double(fps)
            var waiting = false

            while !stopped.withLock({ $0 }) {
              let started = Date()

              if !waiting {
                try viewer.request(canvas, incremental: true)
                waiting = true
              }

              if viewer.readable(within: interval) {
                _ = try viewer.applyUpdate(&canvas)
                waiting = false
              }

              let frame = resized(canvas.image, width: Int((main.frame.width * scale).rounded()), height: Int((main.frame.height * scale).rounded()))
              continuation.yield(try encode(frame, as: "public.jpeg", quality: 0.6))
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
    guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { throw StagehandError.refused("could not encode \(type)") }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw StagehandError.refused("could not encode \(type)") }
    return data as Data
  }
}
