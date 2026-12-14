import MCP
import BurnerShared

// `burner mcp`: the commands as MCP tools over stdio, where stdout carries only the protocol.
func serveMCP() async throws {
  let server = Server(name: "burner", version: "1.0.0", instructions: instructions, capabilities: .init(tools: .init(listChanged: false)))
  await server.withMethodHandler(ListTools.self) { _ in .init(tools: tools.map(\.tool)) }

  await server.withMethodHandler(CallTool.self) { params in
    do {
      guard let definition = tools.first(where: { $0.tool.name == params.name }) else {
        throw BurnerError.refused("unknown tool '\(params.name)'")
      }

      return .init(content: try await definition.run(params.arguments ?? [:]))
    } catch {
      return .init(content: [reply("\(error)")], isError: true)
    }
  }

  try await server.start(transport: StdioTransport())
  await server.waitUntilCompleted()
}
