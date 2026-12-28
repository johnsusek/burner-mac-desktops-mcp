import CoreGraphics

// Virtual codes of the keys that sit in the same place on every keyboard layout. The agent looks up any other key by
// the character it types.
package let namedKeys: KeyValuePairs<String, CGKeyCode> = [
  "return": 36, "tab": 48, "space": 49, "delete": 51, "forwarddelete": 117, "escape": 53,
  "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
  "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
  "f11": 103, "f12": 111, "f13": 105, "f14": 107, "f15": 113, "f16": 106, "f17": 64, "f18": 79, "f19": 80, "f20": 90,
]

package let keyNameList = namedKeys.map(\.key).joined(separator: ", ")
