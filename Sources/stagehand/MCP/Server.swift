import Foundation
import MCP
import StagehandShared

// `stagehand mcp`: the commands as MCP tools over stdio, where stdout carries only the protocol.
func serveMCP() async throws {
  let server = Server(name: "stagehand", version: "1.0.0", instructions: instructions, capabilities: .init(tools: .init(listChanged: false)))
  await server.withMethodHandler(ListTools.self) { _ in .init(tools: tools) }

  await server.withMethodHandler(CallTool.self) { params in
    do {
      return .init(content: try await call(params.name, params.arguments ?? [:]))
    } catch {
      return .init(content: [reply("\(error)")], isError: true)
    }
  }

  try await server.start(transport: StdioTransport())
  await server.waitUntilCompleted()
}

func call(_ name: String, _ input: [String: Value]) async throws -> [Tool.Content] {
  guard tools.contains(where: { $0.name == name }) else { throw StagehandError.refused("unknown tool '\(name)'") }

  if name == "users" {
    let report = await usersReport()
    return [reply(report.isEmpty ? "no stage accounts" : report)]
  }

  if ["create", "setup", "delete", "password"].contains(name) {
    let account = try text(input, "user")
    guard account.wholeMatch(of: #/[a-z_][a-z0-9_]{0,30}/#) != nil else { throw StagehandError.refused("not a short account name: \(account)") }
    return [reply("Run this in a terminal, where it asks for a password:\nstagehand \(name) \(account)")]
  }

  let user = try stageUser(input["user"]?.stringValue)

  switch name {
  case "login": return [reply(try await Stagehand.login(user: user))]
  case "logout": return [reply(try await Stagehand.logout(user: user))]
  case "dismiss": return [reply("dismissed \(try await Stagehand.dismissBanners(user: user)) banners")]

  case "shot":
    let corners = ["x", "y", "width", "height"].filter { input[$0] != nil }
    guard corners.isEmpty || corners.count == 4 else { throw StagehandError.refused("a region needs x, y, width and height") }
    let region = corners.isEmpty ? nil : try rect("\(try amount(input, "x")),\(try amount(input, "y")),\(try amount(input, "width")),\(try amount(input, "height"))")
    var area = region ?? .zero
    if region == nil { area = try await mainFrame(user) }
    let (png, mapping) = try await Stagehand.shot(user: user, region: region, scale: input["native"]?.boolValue == true ? nil : fit(area))
    return [.image(data: png.base64EncodedString(), mimeType: "image/png", annotations: nil, _meta: nil), reply(mapping)]

  case "stream":
    let count = input["count"]?.intValue ?? 4
    guard (1...20).contains(count) else { throw StagehandError.refused("count must be 1 to 20") }
    let main = try await mainFrame(user)
    var frames: [Tool.Content] = []

    for try await frame in Stagehand.stream(user: user, scale: fit(main)) {
      frames.append(.image(data: frame.base64EncodedString(), mimeType: "image/jpeg", annotations: nil, _meta: nil))
      if frames.count == count { break }
    }

    guard frames.count == count else { throw StagehandError.refused("the stream ended after \(frames.count) of \(count) frames") }
    return frames + [reply(Stagehand.mapping(main.origin, fit(main)))]

  default:
    let output = try await forward(name, try agentArgs(name, input), user: user)
    return [reply(output.isEmpty ? "done" : output)]
  }
}

// Claude reads images up to 2576 px on the long edge, and its docs suggest about 1080p for screens; captures never go
// above one pixel per point.
func fit(_ area: CGRect) -> Double { min(1, 1920 / max(area.width, area.height)) }

func mainFrame(_ user: String) async throws -> CGRect {
  let all = try await Stagehand.displays(user: user)
  guard let main = all.first(where: \.main) ?? all.first else { throw StagehandError.refused("the stage session has no display") }
  return main.frame
}

// The agent takes the CLI's string arguments.
func agentArgs(_ name: String, _ input: [String: Value]) throws -> [String] {
  let at = { (x: String, y: String) in "\(try amount(input, x)),\(try amount(input, y))" }

  switch name {
  case "update", "display": return []
  case "move", "pointer": return [try at("x", "y")]
  case "glide", "drag": return [try at("fromX", "fromY"), try at("toX", "toY")]
  case "click", "rightclick": return [try at("x", "y"), String(input["count"]?.intValue ?? 1)]
  case "scroll": return [try at("x", "y"), String(try whole(input, "lines"))]
  case "key": return [String(try whole(input, "code"))] + (input["modifiers"]?.arrayValue ?? []).compactMap(\.stringValue)
  case "type": return [try text(input, "text")]
  case "open": return [try text(input, "target")]
  case "activate": return [try text(input, "app")]
  case "windows": return input["app"]?.stringValue.map { [$0] } ?? []
  case "place": return [try text(input, "app"), "\(try at("x", "y")),\(try amount(input, "width")),\(try amount(input, "height"))", String(input["index"]?.intValue ?? 0)]
  case "install": return [try text(input, "path")]
  default: return [try text(input, "command")]
  }
}

func text(_ input: [String: Value], _ key: String) throws -> String {
  guard let value = input[key]?.stringValue else { throw StagehandError.refused("\(key) must be a string") }
  return value
}

func whole(_ input: [String: Value], _ key: String) throws -> Int {
  guard let value = input[key]?.intValue else { throw StagehandError.refused("\(key) must be an integer") }
  return value
}

// JSON numbers arrive as integers or doubles depending on how they were written.
func amount(_ input: [String: Value], _ key: String) throws -> Double {
  guard let value = input[key]?.doubleValue ?? input[key]?.intValue.map(Double.init) else { throw StagehandError.refused("\(key) must be a number") }
  return value
}

func reply(_ text: String) -> Tool.Content { .text(text: text, annotations: nil, _meta: nil) }
