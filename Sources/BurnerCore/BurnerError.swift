public enum BurnerError: Error, CustomStringConvertible {
  case noAgent(path: String, reason: String)
  case noAnswer
  case timedOut(seconds: Int)
  case refused(String)
  case screenSharing(String)

  public var description: String {
    switch self {
    case .noAgent(let path, let reason): "no agent at \(path) (\(reason)); log the burner account in with `burner login`, or set it up with `burner setup USER`"
    case .noAnswer: "the agent closed the connection without an answer (wrong uid? see ~/Library/Logs/burner-agent.log in the burner account)"
    case .timedOut(let seconds): "the agent did not answer within \(seconds) seconds"
    case .refused(let message), .screenSharing(let message): message
    }
  }
}
