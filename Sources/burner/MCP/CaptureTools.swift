import BurnerShared
import MCP
import func BurnerCore.rect

private let maximumEdge = 1920

let shotTool = stageTool("shot", "Captures the main display or a region on one display as a PNG.", frame.merging(["native": ["type": "boolean", "default": false, "description": "Capture at the display's own scale instead of capping the long edge at 1920 pixels."]]) { $1 }, annotations: readOnly) { input, user in
  let fields = frame.keys.filter { input[$0] != nil }
  guard fields.isEmpty || fields.count == frame.count else { throw BurnerError.refused("a region needs x, y, width and height") }
  let region = fields.isEmpty ? nil : try rect(frameArgument(input))
  let limit = input["native"]?.boolValue == true ? nil : maximumEdge
  let (png, mapping) = try await Burner.captureShot(user: user, region: region, maximumEdge: limit)
  return [.image(data: png.base64EncodedString(), mimeType: "image/png", annotations: nil, _meta: nil), reply(mapping)]
}

private let frameCount = 1...20
private let defaultFrameCount = 4

let streamTool = stageTool("stream", "Captures live JPEG frames of the main display at about four frames per second, with a maximum long edge of 1920 pixels.", ["count": ["type": "integer", "minimum": .int(frameCount.lowerBound), "maximum": .int(frameCount.upperBound), "default": .int(defaultFrameCount)]], annotations: readOnly) { input, user in
  let count = try whole(input, "count", default: defaultFrameCount)
  guard frameCount.contains(count) else { throw BurnerError.refused("count must be 1 to 20") }
  var frames: [Tool.Content] = []

  for try await (jpeg, mapping) in Burner.mappedStream(user: user, maximumEdge: maximumEdge) {
    frames.append(.image(data: jpeg.base64EncodedString(), mimeType: "image/jpeg", annotations: nil, _meta: nil))
    if frames.count == count { return frames + [reply(mapping)] }
  }

  throw BurnerError.refused("the stream ended after \(frames.count) of \(count) frames")
}
