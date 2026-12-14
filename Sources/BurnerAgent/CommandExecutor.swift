import BurnerCore

struct CommandExecutor {
  private typealias Pending = (request: Request, result: CheckedContinuation<Response, Never>)
  private let queue: AsyncStream<Pending>.Continuation

  init() {
    let (commands, queue) = AsyncStream<Pending>.makeStream()
    self.queue = queue

    // A single consumer awaits each command, including any asynchronous app launch, before taking another.
    Task.detached {
      for await command in commands {
        command.result.resume(returning: await handle(command.request))
      }
    }
  }

  func execute(_ request: Request) async -> Response {
    await withCheckedContinuation { queue.yield((request, $0)) }
  }
}
