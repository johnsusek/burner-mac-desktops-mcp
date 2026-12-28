import MCP
import BurnerShared

// `burner mcp`: the commands as MCP tools over stdio, where stdout carries only the protocol.
func serveMCP() async throws {
  let server = Server(name: "burner", version: Installation.version, instructions: instructions, capabilities: .init(tools: .init(listChanged: false)))
  await server.withMethodHandler(ListTools.self) { _ in .init(tools: tools.map(\.tool)) }

  await server.withMethodHandler(CallTool.self) { params in
    do {
      return .init(content: try await definition(named: params.name).run(params.arguments ?? [:]))
    } catch let failure as BatchFailure {
      return .init(content: failure.content, isError: true)
    } catch {
      return .init(content: [reply("\(error)")], isError: true)
    }
  }

  try await server.start(transport: StdioTransport())
  await server.waitUntilCompleted()
}
