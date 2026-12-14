import CoreGraphics

// Where a captured image sits in global points, so a pixel in it can be turned back into the point it shows.
package struct ImageArea: Sendable {
  package var origin: CGPoint
  package var scale: Double
  package var width: Int
  package var height: Int

  package init(origin: CGPoint, scale: Double, width: Int, height: Int) {
    self.origin = origin
    self.scale = scale
    self.width = width
    self.height = height
  }

  package func point(_ x: Double, _ y: Double) throws -> CGPoint {
    guard (0...Double(width)).contains(x), (0...Double(height)).contains(y) else { throw BurnerError.refused("pixel \(Int(x)),\(Int(y)) is outside the last \(width)x\(height) image") }
    return CGPoint(x: origin.x + x / scale, y: origin.y + y / scale)
  }

  package func pixel(_ point: CGPoint) -> (x: Int, y: Int) { (Int(((point.x - origin.x) * scale).rounded()), Int(((point.y - origin.y) * scale).rounded())) }
}
