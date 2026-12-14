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

func account(_ name: String, _ description: String) -> Tool {
  Tool(name: name, description: description, inputSchema: schema(["user": ["type": "string"]], required: ["user"], stage: false))
}

let point = ["x": number, "y": number]
let path = ["fromX": number, "fromY": number, "toX": number, "toY": number]
let clicks: [String: Value] = ["count": ["type": "integer", "minimum": 1, "maximum": 3, "default": 1]]
let frame = ["x": number, "y": number, "width": number, "height": number]
let readOnly = Tool.Annotations(readOnlyHint: true)

let tools = [
  Tool(name: "users", description: "Lists stage accounts and whether each is logged in.", inputSchema: schema(stage: false), annotations: readOnly),
  account("create", "Returns the terminal command that makes, sets up and logs in a new stage account."),
  account("setup", "Returns the terminal command that installs the agent in an existing account whose password is stored."),
  account("delete", "Returns the terminal command that logs a stage account out and deletes it with its home folder."),
  account("password", "Returns the terminal command that stores an existing account's password in this account's keychain."),
  Tool(name: "login", description: "Logs the stage account in over Screen Sharing and waits for its agent.", inputSchema: schema()),
  Tool(name: "logout", description: "Quits every app in the stage account and logs it out.", inputSchema: schema()),
  Tool(name: "update", description: "Replaces the stage account's agent with the one build.sh last published.", inputSchema: schema()),
  Tool(name: "display", description: "Reports the stage user, whether its agent may post events, and each display's origin, size in points and scale.", inputSchema: schema(), annotations: readOnly),
  Tool(name: "shot", description: "Captures the main display, or a region in points that fits on one display, as a PNG at most 1920 pixels wide.", inputSchema: schema(frame.merging(["native": ["type": "boolean", "default": false, "description": "Capture at the display's own scale instead."]]) { $1 }), annotations: readOnly),
  Tool(name: "stream", description: "Captures live JPEG frames of the main display, at most 1920 pixels wide, about 4 a second.", inputSchema: schema(["count": ["type": "integer", "minimum": 1, "maximum": 20, "default": 4]]), annotations: readOnly),
  Tool(name: "dismiss", description: "Swipes notification banners off the top right of the main display.", inputSchema: schema()),
  Tool(name: "move", description: "Moves the pointer to a point.", inputSchema: schema(point, required: ["x", "y"])),
  Tool(name: "glide", description: "Moves the pointer between two points along an eased path, so hover menus open on the way.", inputSchema: schema(path, required: Array(path.keys))),
  Tool(name: "drag", description: "Drags from one point to another with the left button held, along an eased path.", inputSchema: schema(path, required: Array(path.keys))),
  Tool(name: "click", description: "Left-clicks at a point, with count 2 or 3 for double and triple clicks.", inputSchema: schema(point.merging(clicks) { $1 }, required: ["x", "y"])),
  Tool(name: "rightclick", description: "Right-clicks at a point, with count 2 or 3 for double and triple clicks.", inputSchema: schema(point.merging(clicks) { $1 }, required: ["x", "y"])),
  Tool(name: "scroll", description: "Scrolls by lines at a point, where negative lines scroll content down.", inputSchema: schema(point.merging(["lines": ["type": "integer", "minimum": -500, "maximum": 500]]) { $1 }, required: ["x", "y", "lines"])),
  Tool(name: "pointer", description: "Moves the pointer and reports where the stage session reads it back.", inputSchema: schema(point, required: ["x", "y"])),
  Tool(name: "key", description: "Presses a virtual key code, such as 36 for Return, with modifier keys held.", inputSchema: schema(["code": ["type": "integer", "minimum": 0, "maximum": 127], "modifiers": ["type": "array", "items": ["type": "string", "enum": ["cmd", "shift", "option", "ctrl"]]]], required: ["code"])),
  Tool(name: "type", description: "Types text, sending newlines as Return and tabs as Tab.", inputSchema: schema(["text": ["type": "string"]], required: ["text"])),
  Tool(name: "open", description: "Opens a URL, a file path, a bundle id or an app name, tried in that order.", inputSchema: schema(["target": ["type": "string"]], required: ["target"])),
  Tool(name: "activate", description: "Brings a running app, named by its name or bundle id, to the front.", inputSchema: schema(["app": ["type": "string"]], required: ["app"])),
  Tool(name: "windows", description: "Lists the windows of every regular app, or of one app, with their frames in points.", inputSchema: schema(["app": ["type": "string"]]), annotations: readOnly),
  Tool(name: "place", description: "Moves and resizes an app's window to a frame in points.", inputSchema: schema(frame.merging(["app": ["type": "string"], "index": ["type": "integer", "minimum": 0, "default": 0]]) { $1 }, required: ["app", "x", "y", "width", "height"])),
  Tool(name: "install", description: "Copies a local .app into the stage account's ~/Applications, quitting running copies first, and launches it.", inputSchema: schema(["path": ["type": "string"]], required: ["path"])),
  Tool(name: "run", description: "Runs a zsh command in the stage account's GUI session for up to 60 seconds and returns its output.", inputSchema: schema(["command": ["type": "string"]], required: ["command"])),
]
