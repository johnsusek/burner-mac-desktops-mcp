import BurnerShared
import CoreGraphics
import MCP

private let maximumEdge = 1920
private let displayProperty: Value = ["type": "integer", "minimum": 0, "description": "Display id from `display`; the main display when left out."]

let shotTool = burnerTool("shot", "Captures a display, or a region of the last image to see it closer, as a PNG.", frame.merging(["display": displayProperty, "native": ["type": "boolean", "default": false, "description": "Capture at the display's own scale instead of capping the long edge at 1920 pixels."]]) { $1 }, annotations: readOnly) { input, user in
  let fields = frame.keys.filter { input[$0] != nil }
  guard fields.isEmpty || fields.count == frame.count else { throw BurnerError.refused("a region needs x, y, width and height") }
  guard fields.isEmpty || input["display"] == nil else { throw BurnerError.refused("give a region or a display, not both") }
  var region: CGRect?

  if !fields.isEmpty {
    let last = try lastImage(user)
    let corner = try last.point(try amount(input, "x"), try amount(input, "y"))
    let far = try last.point(try amount(input, "x") + amount(input, "width"), try amount(input, "y") + amount(input, "height"))
    guard far.x > corner.x, far.y > corner.y else { throw BurnerError.refused("width and height must be positive") }
    region = CGRect(x: corner.x, y: corner.y, width: far.x - corner.x, height: far.y - corner.y)
  }

  let limit = input["native"]?.boolValue == true ? nil : maximumEdge
  let (png, image) = try await Burner.captureShot(user: user, region: region, display: try display(input), maximumEdge: limit)
  remember(image, user: user)
  return [.image(data: png.base64EncodedString(), mimeType: "image/png", annotations: nil, _meta: nil), reply(describe(image))]
}

private let frameCount = 1...20
private let defaultFrameCount = 4

let streamTool = burnerTool("stream", "Captures live JPEG frames of a display at about four frames per second, with a maximum long edge of 1920 pixels.", ["display": displayProperty, "count": ["type": "integer", "minimum": .int(frameCount.lowerBound), "maximum": .int(frameCount.upperBound), "default": .int(defaultFrameCount)]], annotations: readOnly) { input, user in
  let count = try whole(input, "count", default: defaultFrameCount)
  guard frameCount.contains(count) else { throw BurnerError.refused("count must be 1 to 20") }
  var frames: [Tool.Content] = []

  for try await (jpeg, image) in Burner.mappedStream(user: user, display: try display(input), maximumEdge: maximumEdge) {
    frames.append(.image(data: jpeg.base64EncodedString(), mimeType: "image/jpeg", annotations: nil, _meta: nil))
    if frames.count < count { continue }
    remember(image, user: user)
    return frames + [reply(describe(image))]
  }

  throw BurnerError.refused("the stream ended after \(frames.count) of \(count) frames")
}

private func display(_ input: ToolInput) throws -> UInt32? {
  guard input["display"] != nil else { return nil }
  guard let id = UInt32(exactly: try whole(input, "display")) else { throw BurnerError.refused("display must be an id from `display`") }
  return id
}
