import enum BurnerCore.CommandLimits
import let BurnerCore.keyNameList
import BurnerShared
import CoreGraphics
import MCP

let instructions = """
  Drives burner accounts: macOS accounts whose GUI sessions run in the background on this Mac, apart from the person's own screen. Use them for screenshots, recordings and UI checks instead of `screencapture`, computer use or posting events in the person's session.
  To read or operate an app, prefer `elements` and `press`, which need no image. Take a `shot` to check how something looks, or when an app's elements leave out what you need.
  Pointer tools (`click`, `move`, `drag`, `scroll`...) and a `shot` region take pixel positions in the last image `shot` or `stream` returned for that account. Take a new shot after the screen changes. `windows`, `elements`, `place` and `display` use global points, which pointer tools don't take.
  `batch` runs several tools in order in one call.
  If a tool finds no agent, call `login`.
  Tools claim the account they use for this session, and refuse an account another session holds. A claim ends when its session exits or makes no call for 15 minutes. Leave `user` out to keep your account or get a free one, and call `release` when done.
  Never send Apple events to other apps through `run` (osascript, `tell application`): a background session can't answer Automation prompts, and each unanswered one is saved as a denial. Use `open`, `windows`, `place` and `activate` instead. AppleScript that stays in-process, such as `set the clipboard to`, is fine.
  `run` runs zsh as the burner user, with its own `$HOME`. It sees other users' processes, so scope kills: `pkill -U "$(id -u)" -x App`.
  A burner account can't read the person's home folder, so `open` and `install` send it copies. Write in its home or `$TMPDIR`, and hand files over through `/Users/Shared/burner/USER/`.
  """

let number: Value = ["type": "number"]
let userProperty: Value = ["type": "string", "description": "Burner account; can be left out while there is only one."]

func schema(_ properties: [String: Value] = [:], required: [String] = [], withUser: Bool = true) -> Value {
  var all = properties
  if withUser { all["user"] = userProperty }
  return ["type": "object", "properties": .object(all), "required": .array(required.map { .string($0) }), "additionalProperties": false]
}

typealias ToolInput = [String: Value]

struct ToolDefinition {
  let tool: Tool
  let run: (ToolInput) async throws -> [Tool.Content]
}

func burnerTool(_ name: String, _ description: String, _ properties: ToolInput = [:], required: [String] = [], annotations: Tool.Annotations, run: @escaping (ToolInput, String) async throws -> [Tool.Content]) -> ToolDefinition {
  let tool = Tool(name: name, description: description, inputSchema: schema(properties, required: required), annotations: annotations)
  return ToolDefinition(tool: tool) { input in
    let user = try await pickUser(input["user"]?.stringValue)
    let claimed = try Claims.claim(user)
    if !["logout", "update"].contains(name) { try await AgentUpdates.shared.refresh(user) }
    let output = try await run(input, user)
    return claimed ? [reply("claimed \(user)")] + output : output
  }
}

private func account(_ name: String, _ description: String, _ properties: ToolInput = [:]) -> ToolDefinition {
  let tool = Tool(name: name, description: description, inputSchema: schema(properties.merging(["user": ["type": "string"]]) { $1 }, required: ["user"], withUser: false), annotations: readOnly)
  return ToolDefinition(tool: tool) { input in
    let account = try text(input, "user")
    try Burner.requireAccountName(account)
    let admin = input["admin"]?.boolValue == true ? " --admin" : ""
    return [reply("Run this in a terminal, where it asks for a password:\nburner \(name) \(account)\(admin)")]
  }
}

private func agent(_ name: String, _ description: String, _ properties: ToolInput = [:], required: [String] = [], annotations: Tool.Annotations, decode: @escaping (ToolInput, String) throws -> [String] = { _, _ in [] }) -> ToolDefinition {
  burnerTool(name, description, properties, required: required, annotations: annotations) { input, user in
    let output = try await forward(name, decode(input, user), user: user)
    return [reply(output.isEmpty ? "done" : output)]
  }
}

private let pixel = ["x": number, "y": number]
private let path = ["fromX": number, "fromY": number, "toX": number, "toY": number]
let frame = ["x": number, "y": number, "width": number, "height": number]
let readOnly = Tool.Annotations(readOnlyHint: true, openWorldHint: false)
private let destructive = Tool.Annotations(destructiveHint: true, openWorldHint: false)
private let idempotent = Tool.Annotations(destructiveHint: false, idempotentHint: true, openWorldHint: false)
private let additive = Tool.Annotations(destructiveHint: false, openWorldHint: false)

private func clickTool(_ name: String, _ description: String) -> ToolDefinition {
  let count: Value = ["type": "integer", "minimum": .int(CommandLimits.clickCount.lowerBound), "maximum": .int(CommandLimits.clickCount.upperBound), "default": .int(CommandLimits.defaultClickCount)]
  return agent(name, description, pixel.merging(["count": count]) { $1 }, required: ["x", "y"], annotations: additive) { input, user in
    let count = try whole(input, "count", default: CommandLimits.defaultClickCount)
    return [try point(input, user), String(count)]
  }
}

let tools: [ToolDefinition] = [
  ToolDefinition(tool: Tool(name: "users", description: "Lists GUI session, agent status and claim for each burner account.", inputSchema: schema(withUser: false), annotations: readOnly)) { _ in
    let report = await usersReport()
    return [reply(report.isEmpty ? "no burner accounts" : report)]
  },
  ToolDefinition(tool: Tool(name: "claim", description: "Claims a burner account for this session, or with take, takes it from a session that has stopped.", inputSchema: schema(["take": ["type": "boolean", "default": false]]), annotations: idempotent)) { input in
    let user = try await pickUser(input["user"]?.stringValue)
    try Claims.claim(user, take: input["take"]?.boolValue == true)
    return [reply("claimed \(user)")]
  },
  ToolDefinition(tool: Tool(name: "release", description: "Frees the burner account this session holds for other sessions.", inputSchema: schema(), annotations: idempotent)) { input in
    guard let user = try input["user"]?.stringValue.map(burnerUser) ?? Claims.held() else { throw BurnerError.refused("this session holds no burner account") }
    try Claims.release(user)
    return [reply("released \(user)")]
  },
  account("create", "Returns the terminal command that makes, sets up and logs in a new burner account.", ["admin": ["type": "boolean", "default": false, "description": "Make an admin account, for apps that install helpers or packages."]]),
  account("setup", "Returns the terminal command that reinstalls the agent and input settings in a burner account."),
  account("delete", "Returns the terminal command that logs a burner account out and deletes it with its home folder."),
  burnerTool("login", "Logs the burner account in over Screen Sharing and waits for its agent.", annotations: idempotent) { _, user in
    [reply(try await Burner.login(user: user))]
  },
  burnerTool("logout", "Quits every app in the burner account and logs it out.", annotations: destructive) { _, user in
    [reply(try await Burner.logout(user: user))]
  },
  agent("update", "Reinstalls and restarts the burner account's agent.", annotations: idempotent),
  agent("display", "Reports the burner user, whether its agent may post events, and each display's origin, size in points and scale.", annotations: readOnly),
  shotTool,
  streamTool,
  burnerTool("dismiss", "Closes every notification banner and stack on the burner screen.", annotations: additive) { _, user in
    [reply("dismissed \(try await Burner.dismissNotices(user: user)) notices")]
  },
  agent("move", "Moves the pointer to a pixel.", pixel, required: ["x", "y"], annotations: idempotent) { input, user in
    [try point(input, user)]
  },
  agent("glide", "Moves the pointer between two pixels along an eased path, so hover menus open on the way.", path, required: ["fromX", "fromY", "toX", "toY"], annotations: additive, decode: endpoints),
  agent("drag", "Drags from one pixel to another with the left button held, along an eased path.", path, required: ["fromX", "fromY", "toX", "toY"], annotations: additive, decode: endpoints),
  clickTool("click", "Left-clicks at a pixel, with count 2 or 3 for double and triple clicks."),
  clickTool("rightclick", "Right-clicks at a pixel, with count 2 or 3 for double and triple clicks."),
  agent("scroll", "Scrolls by lines at a pixel, where negative lines scroll content down.", pixel.merging(["lines": ["type": "integer", "minimum": .int(CommandLimits.scrollLines.lowerBound), "maximum": .int(CommandLimits.scrollLines.upperBound)]]) { $1 }, required: ["x", "y", "lines"], annotations: additive) { input, user in
    [try point(input, user), String(try whole(input, "lines"))]
  },
  burnerTool("pointer", "Moves the pointer to a pixel and reports the pixel where the burner session reads it back.", pixel, required: ["x", "y"], annotations: idempotent) { input, user in
    let image = try lastImage(user)
    let output = try await forward("pointer", [try point(input, user)], user: user)
    guard let match = output.firstMatch(of: #/read (-?\d+),(-?\d+)/#), let x = Double(match.1), let y = Double(match.2) else { throw BurnerError.refused("unexpected pointer answer: \(output)") }
    let pixel = image.pixel(CGPoint(x: x, y: y))
    return [reply("read \(pixel.x),\(pixel.y)")]
  },
  agent("key", "Presses a key, with modifier keys held.", ["key": ["type": "string", "description": .string("A character, such as s or ?, or one of: \(keyNameList). Letters ignore case; add shift for a capital.")], "modifiers": ["type": "array", "items": ["type": "string", "enum": ["cmd", "shift", "option", "ctrl"]]]], required: ["key"], annotations: additive) { input, _ in
    [try text(input, "key")] + (input["modifiers"]?.arrayValue ?? []).compactMap(\.stringValue)
  },
  agent("type", "Types text, sending newlines as Return and tabs as Tab.", ["text": ["type": "string"]], required: ["text"], annotations: additive) { input, _ in
    [try text(input, "text")]
  },
  agent("open", "Opens a URL, a file path, a bundle id or an app name, tried in that order; a file in the person's home folder opens as a copy.", ["target": ["type": "string"]], required: ["target"], annotations: Tool.Annotations(destructiveHint: false, openWorldHint: true)) { input, _ in
    [try text(input, "target")]
  },
  agent("activate", "Brings a running app, named by its name or bundle id, to the front.", ["app": ["type": "string"]], required: ["app"], annotations: idempotent) { input, _ in
    [try text(input, "app")]
  },
  agent("windows", "Lists the windows of every regular app, or of one app, with their frames in points.", ["app": ["type": "string"]], annotations: readOnly) { input, _ in
    input["app"]?.stringValue.map { [$0] } ?? []
  },
  agent("elements", "Lists what the front app, or a named one, shows as an indented tree from Accessibility: each element's [ref], kind, label, value, state and frame in points. Tables list only the rows on screen, and menus only while open.", ["app": ["type": "string"]], annotations: readOnly) { input, _ in
    input["app"]?.stringValue.map { [$0] } ?? []
  },
  agent("press", "Presses an element by its ref in the last `elements` list, or selects a row or focuses a field.", ["ref": ["type": "integer"]], required: ["ref"], annotations: additive) { input, _ in
    [String(try whole(input, "ref"))]
  },
  agent("place", "Moves and resizes an app's window to a frame in points.", frame.merging(["app": ["type": "string"], "index": ["type": "integer", "minimum": .int(CommandLimits.firstWindowIndex), "default": .int(CommandLimits.firstWindowIndex)]]) { $1 }, required: ["app", "x", "y", "width", "height"], annotations: idempotent) { input, _ in
    let index = try whole(input, "index", default: CommandLimits.firstWindowIndex)
    return [try text(input, "app"), "\(try amount(input, "x")),\(try amount(input, "y")),\(try amount(input, "width")),\(try amount(input, "height"))", String(index)]
  },
  agent("close", "Closes every app's windows, menu-bar apps' too, leaving the apps running.", annotations: destructive),
  agent("install", "Copies a local .app into the burner account's ~/Applications, quitting running copies first, and launches it.", ["path": ["type": "string"]], required: ["path"], annotations: destructive) { input, _ in
    [try text(input, "path")]
  },
  agent("run", "Runs a zsh command in the burner account's GUI session for up to 60 seconds and returns its output.", ["command": ["type": "string"]], required: ["command"], annotations: Tool.Annotations(destructiveHint: true, openWorldHint: true)) { input, _ in
    [try text(input, "command")]
  },
  batchTool,
]

private func endpoints(_ input: ToolInput, _ user: String) throws -> [String] {
  [try point(input, user, "fromX", "fromY"), try point(input, user, "toX", "toY")]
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
