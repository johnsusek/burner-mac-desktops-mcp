import CoreGraphics
import Foundation

// Every part must be a finite number, so a typo fails instead of leaving the other numbers to name a different place.
package func numbers(_ text: String, _ count: Int, _ shape: String) throws -> [Double] {
  let parts = text.split(separator: ",", omittingEmptySubsequences: false).map { Double($0.trimmingCharacters(in: .whitespaces)) }
  let values = parts.compactMap { $0 }.filter(\.isFinite)
  guard parts.count == count, values.count == count else { throw StagehandError.refused("expected \(shape) but got '\(text)'") }
  return values
}

package func rect(_ text: String) throws -> CGRect {
  let values = try numbers(text, 4, "x,y,w,h")
  guard values[2] > 0, values[3] > 0 else { throw StagehandError.refused("width and height must be positive in '\(text)'") }
  return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
}
