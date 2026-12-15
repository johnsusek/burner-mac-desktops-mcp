import BurnerCore

public typealias BurnerError = BurnerCore.BurnerError
public typealias Display = BurnerCore.Display
public typealias InputSettings = BurnerCore.InputSettings
public typealias Request = BurnerCore.Request
public typealias Response = BurnerCore.Response

public let sharedRoot = BurnerCore.sharedRoot
public let ownerFiles = BurnerCore.ownerFiles
public let dropFolder = BurnerCore.dropFolder
public func socketPath(_ user: String) -> String { BurnerCore.socketPath(user) }
