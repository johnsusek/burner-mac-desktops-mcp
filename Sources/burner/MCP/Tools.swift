import enum BurnerCore.CommandLimits
import BurnerShared
import MCP

let instructions = """
  Drives stage accounts: macOS accounts whose GUI sessions run in the background on this Mac, apart from the person's own screen.
  Coordinates are global points with a top-left origin. Read them off a `shot`, which reports how its pixels map to points.
  If a tool finds no agent, call `login`.
  Never send Apple events to other apps through `run` (osascript, `tell application`): a background session can't answer Automation prompts, and each unanswered one is saved as a denial. Use `open`, `windows`, `place` and `activate` instead.
  `create`, `setup`, `delete` and `password` only return a command for the person to run in a terminal, because it asks them for a password.
  """

let number: Value = ["type": "number"]
let stageProperty: Value = ["type": "string", "description": "Stage account; can be left out while there is only one."]

func schema(_ properties: [String: Value] = [:], required: [String] = [], stage: Bool = true) -> Value {
  var all = properties
  if stage { all["user"] = stageProperty }
  return ["type": "object", "properties": .object(all), "required": .array(required.map { .string($0) }), "additionalProperties": false]
}

typealias ToolInput = [String: Value]

struct ToolDefinition {
  let tool: Tool
  let run: (ToolInput) async throws -> [Tool.Content]
}

func stageTool(_ name: String, _ description: String, _ properties: ToolInput = [:], required: [String] = [], annotations: Tool.Annotations = .init(), run: @escaping (ToolInput, String) async throws -> [Tool.Content]) -> ToolDefinition {
  let tool = Tool(name: name, description: description, inputSchema: schema(properties, required: required), annotations: annotations)
  return ToolDefinition(tool: tool) { input in
    try await run(input, stageUser(input["user"]?.stringValue))
  }
}

private func account(_ name: String, _ description: String, _ properties: ToolInput = [:]) -> ToolDefinition {
  let tool = Tool(name: name, description: description, inputSchema: schema(properties.merging(["user": ["type": "string"]]) { $1 }, required: ["user"], stage: false))
  return ToolDefinition(tool: tool) { input in
    let account = try text(input, "user")
    guard account.wholeMatch(of: #/[a-z_][a-z0-9_]{0,30}/#) != nil else { throw BurnerError.refused("not a short account name: \(account)") }
    let admin = input["admin"]?.boolValue == true ? " --admin" : ""
    return [reply("Run this in a terminal, where it asks for a password:\nburner \(name) \(account)\(admin)")]
  }
}

private func agent(_ name: String, _ description: String, _ properties: ToolInput = [:], required: [String] = [], annotations: Tool.Annotations = .init(), decode: @escaping (ToolInput) throws -> [String] = { _ in [] }) -> ToolDefinition {
  stageTool(name, description, properties, required: required, annotations: annotations) { input, user in
    let output = try await forward(name, decode(input), user: user)
    return [reply(output.isEmpty ? "done" : output)]
  }
}

private let point = ["x": number, "y": number]
private let path = ["fromX": number, "fromY": number, "toX": number, "toY": number]
let frame = ["x": number, "y": number, "width": number, "height": number]
let readOnly = Tool.Annotations(readOnlyHint: true)

private func clickTool(_ name: String, _ description: String) -> ToolDefinition {
  let count: Value = ["type": "integer", "minimum": .int(CommandLimits.clickCount.lowerBound), "maximum": .int(CommandLimits.clickCount.upperBound), "default": .int(CommandLimits.defaultClickCount)]
  return agent(name, description, point.merging(["count": count]) { $1 }, required: ["x", "y"]) { input in
    let count = try whole(input, "count", default: CommandLimits.defaultClickCount)
    return [try coordinates(input), String(count)]
  }
}

let tools: [ToolDefinition] = [
  ToolDefinition(tool: Tool(name: "users", description: "Lists GUI session and agent status for each stage account.", inputSchema: schema(stage: false), annotations: readOnly)) { _ in
    let report = await usersReport()
    return [reply(report.isEmpty ? "no stage accounts" : report)]
  },
  account("create", "Returns the terminal command that makes, sets up and logs in a new stage account.", ["admin": ["type": "boolean", "default": false, "description": "Make an admin account, for apps that install helpers or packages."]]),
  account("setup", "Returns the terminal command that installs the agent in an existing account whose password is stored."),
  account("delete", "Returns the terminal command that logs a stage account out and deletes it with its home folder."),
  account("password", "Returns the terminal command that stores an existing account's password in this account's keychain."),
  stageTool("login", "Logs the stage account in over Screen Sharing and waits for its agent.") { _, user in
    [reply(try await Burner.login(user: user))]
  },
  stageTool("logout", "Quits every app in the stage account and logs it out.") { _, user in
    [reply(try await Burner.logout(user: user))]
  },
  agent("update", "Replaces the stage account's agent with the one build.sh last published."),
  agent("display", "Reports the stage user, whether its agent may post events, and each display's origin, size in points and scale.", annotations: readOnly),
  shotTool,
  streamTool,
  stageTool("dismiss", "Swipes notification banners off the top right of the main display.") { _, user in
    [reply("dismissed \(try await Burner.dismissBanners(user: user)) banners")]
  },
  agent("move", "Moves the pointer to a point.", point, required: ["x", "y"]) { input in
    [try coordinates(input)]
  },
  agent("glide", "Moves the pointer between two points along an eased path, so hover menus open on the way.", path, required: ["fromX", "fromY", "toX", "toY"], decode: endpoints),
  agent("drag", "Drags from one point to another with the left button held, along an eased path.", path, required: ["fromX", "fromY", "toX", "toY"], decode: endpoints),
  clickTool("click", "Left-clicks at a point, with count 2 or 3 for double and triple clicks."),
  clickTool("rightclick", "Right-clicks at a point, with count 2 or 3 for double and triple clicks."),
  agent("scroll", "Scrolls by lines at a point, where negative lines scroll content down.", point.merging(["lines": ["type": "integer", "minimum": .int(CommandLimits.scrollLines.lowerBound), "maximum": .int(CommandLimits.scrollLines.upperBound)]]) { $1 }, required: ["x", "y", "lines"]) { input in
    [try coordinates(input), String(try whole(input, "lines"))]
  },
  agent("pointer", "Moves the pointer and reports where the stage session reads it back.", point, required: ["x", "y"]) { input in
    [try coordinates(input)]
  },
  agent("key", "Presses a virtual key code, such as 36 for Return, with modifier keys held.", ["code": ["type": "integer", "minimum": 0, "maximum": 127], "modifiers": ["type": "array", "items": ["type": "string", "enum": ["cmd", "shift", "option", "ctrl"]]]], required: ["code"]) { input in
    [String(try whole(input, "code"))] + (input["modifiers"]?.arrayValue ?? []).compactMap(\.stringValue)
  },
  agent("type", "Types text, sending newlines as Return and tabs as Tab.", ["text": ["type": "string"]], required: ["text"]) { input in
    [try text(input, "text")]
  },
  agent("open", "Opens a URL, a file path, a bundle id or an app name, tried in that order.", ["target": ["type": "string"]], required: ["target"]) { input in
    [try text(input, "target")]
  },
  agent("activate", "Brings a running app, named by its name or bundle id, to the front.", ["app": ["type": "string"]], required: ["app"]) { input in
    [try text(input, "app")]
  },
  agent("windows", "Lists the windows of every regular app, or of one app, with their frames in points.", ["app": ["type": "string"]], annotations: readOnly) { input in
    input["app"]?.stringValue.map { [$0] } ?? []
  },
  agent("place", "Moves and resizes an app's window to a frame in points.", frame.merging(["app": ["type": "string"], "index": ["type": "integer", "minimum": .int(CommandLimits.firstWindowIndex), "default": .int(CommandLimits.firstWindowIndex)]]) { $1 }, required: ["app", "x", "y", "width", "height"]) { input in
    let index = try whole(input, "index", default: CommandLimits.firstWindowIndex)
    return [try text(input, "app"), try frameArgument(input), String(index)]
  },
  agent("install", "Copies a local .app into the stage account's ~/Applications, quitting running copies first, and launches it.", ["path": ["type": "string"]], required: ["path"]) { input in
    [try text(input, "path")]
  },
  agent("run", "Runs a zsh command in the stage account's GUI session for up to 60 seconds and returns its output.", ["command": ["type": "string"]], required: ["command"]) { input in
    [try text(input, "command")]
  },
]

private func endpoints(_ input: ToolInput) throws -> [String] {
  [try coordinates(input, "fromX", "fromY"), try coordinates(input, "toX", "toY")]
}

private func coordinates(_ input: ToolInput, _ horizontal: String = "x", _ vertical: String = "y") throws -> String {
  "\(try amount(input, horizontal)),\(try amount(input, vertical))"
}

func frameArgument(_ input: ToolInput) throws -> String {
  "\(try coordinates(input)),\(try amount(input, "width")),\(try amount(input, "height"))"
}

func text(_ input: ToolInput, _ key: String) throws -> String {
  guard let value = input[key]?.stringValue else { throw BurnerError.refused("\(key) must be a string") }
  return value
}

func whole(_ input: ToolInput, _ key: String, default defaultValue: Int? = nil) throws -> Int {
  if input[key] == nil, let defaultValue { return defaultValue }
  guard let value = input[key]?.intValue else { throw BurnerError.refused("\(key) must be an integer") }
  return value
}

// JSON numbers arrive as integers or doubles depending on how they were written.
func amount(_ input: ToolInput, _ key: String) throws -> Double {
  guard let value = input[key]?.doubleValue ?? input[key]?.intValue.map(Double.init) else { throw BurnerError.refused("\(key) must be a number") }
  return value
}

func reply(_ text: String) -> Tool.Content { .text(text: text, annotations: nil, _meta: nil) }
