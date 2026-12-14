import BurnerShared
import Foundation
import MCP

// A failed step ends the batch; the steps before it already ran, so their output comes back with the error.
struct BatchFailure: Error {
  let content: [Tool.Content]
}

private let longestWait = 10.0
private let step: Value = ["type": "object", "properties": ["tool": ["type": "string", "description": "A burner tool's name, or `wait` with `seconds` up to 10."], "input": ["type": "object", "description": "That tool's arguments; `user` defaults to the batch's."]], "required": ["tool"], "additionalProperties": false]

let batchTool = ToolDefinition(tool: Tool(name: "batch", description: "Runs tools in order, stopping at the first that fails.", inputSchema: schema(["actions": ["type": "array", "items": step, "minItems": 1]], required: ["actions"]))) { input in
  guard let actions = input["actions"]?.arrayValue, !actions.isEmpty else { throw BurnerError.refused("actions must be a list of steps") }
  var content: [Tool.Content] = []

  for (index, action) in actions.enumerated() {
    let name = action.objectValue?["tool"]?.stringValue ?? "?"
    var arguments = action.objectValue?["input"]?.objectValue ?? [:]
    if arguments["user"] == nil, let user = input["user"] { arguments["user"] = user }

    do {
      if name == "wait" {
        let seconds = try amount(arguments, "seconds")
        guard (0...longestWait).contains(seconds) else { throw BurnerError.refused("seconds must be 0 to 10") }
        try await Task.sleep(for: .seconds(seconds))
        content.append(reply("\(index + 1). wait: done"))
        continue
      }

      guard name != "batch" else { throw BurnerError.refused("a batch can't hold a batch") }
      let output = try await definition(named: name).run(arguments)
      content += [reply("\(index + 1). \(name):")] + output
    } catch {
      throw BatchFailure(content: content + [reply("\(index + 1). \(name) failed: \(error)")])
    }
  }

  return content
}

func definition(named name: String) throws -> ToolDefinition {
  guard let definition = tools.first(where: { $0.tool.name == name }) else { throw BurnerError.refused("unknown tool '\(name)'") }
  return definition
}
