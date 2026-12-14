import BurnerShared
import CoreGraphics
import os

// The last image each burner account's `shot` or `stream` returned. Pointer tools take pixels in it, so a model never
// converts to points itself.
private let lastImages = OSAllocatedUnfairLock(initialState: [String: ImageArea]())

func remember(_ image: ImageArea, user: String) { lastImages.withLock { $0[user] = image } }

func lastImage(_ user: String) throws -> ImageArea {
  guard let image = lastImages.withLock({ $0[user] }) else { throw BurnerError.refused("no image of \(user) yet; take a shot first") }
  return image
}

// A pixel in the last image as the X,Y point the agent takes.
func point(_ input: ToolInput, _ user: String, _ horizontal: String = "x", _ vertical: String = "y") throws -> String {
  let point = try lastImage(user).point(try amount(input, horizontal), try amount(input, vertical))
  return "\(point.x),\(point.y)"
}

func describe(_ image: ImageArea) -> String { "\(image.width)x\(image.height) pixels; pointer tools now take pixels in this image" }
