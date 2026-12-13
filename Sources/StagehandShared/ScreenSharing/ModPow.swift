import Foundation

// Big-endian modular exponentiation for the DH exchange, by Montgomery multiplication on 32-bit limbs.
// The result has the modulus's length. The modulus is odd, as a DH prime is.
func modPow(_ base: [UInt8], _ exponent: [UInt8], _ modulus: [UInt8]) -> [UInt8] {
  func limbs(_ bytes: [UInt8], _ count: Int) -> [UInt32] {
    var result = [UInt32](repeating: 0, count: count)
    for (index, byte) in bytes.reversed().enumerated() { result[index / 4] |= UInt32(byte) << (8 * UInt32(index % 4)) }
    return result
  }

  let size = (modulus.count + 3) / 4
  let modulusLimbs = limbs(modulus, size)
  var inverse: UInt32 = 1
  for _ in 0..<5 { inverse = inverse &* (2 &- modulusLimbs[0] &* inverse) }
  let factor = 0 &- inverse

  // value has size + 1 limbs and is below twice the modulus.
  func reduce(_ value: inout [UInt32]) {
    var below = value[size] == 0

    if below {
      below = false

      for index in stride(from: size - 1, through: 0, by: -1) where value[index] != modulusLimbs[index] {
        below = value[index] < modulusLimbs[index]
        break
      }
    }

    if below { return }

    var borrow: Int64 = 0

    for index in 0...size {
      let difference = Int64(value[index]) - Int64(index < size ? modulusLimbs[index] : 0) + borrow
      value[index] = UInt32(truncatingIfNeeded: difference)
      borrow = difference < 0 ? -1 : 0
    }
  }

  func multiply(_ left: [UInt32], _ right: [UInt32]) -> [UInt32] {
    var total = [UInt32](repeating: 0, count: size + 2)

    for outer in 0..<size {
      var carry: UInt64 = 0

      for inner in 0..<size {
        let sum = UInt64(total[inner]) + UInt64(left[inner]) * UInt64(right[outer]) + carry
        total[inner] = UInt32(truncatingIfNeeded: sum)
        carry = sum >> 32
      }

      var sum = UInt64(total[size]) + carry
      total[size] = UInt32(truncatingIfNeeded: sum)
      total[size + 1] = UInt32(sum >> 32)
      let quotient = total[0] &* factor
      carry = (UInt64(total[0]) + UInt64(quotient) * UInt64(modulusLimbs[0])) >> 32

      for inner in 1..<size {
        sum = UInt64(total[inner]) + UInt64(quotient) * UInt64(modulusLimbs[inner]) + carry
        total[inner - 1] = UInt32(truncatingIfNeeded: sum)
        carry = sum >> 32
      }

      sum = UInt64(total[size]) + carry
      total[size - 1] = UInt32(truncatingIfNeeded: sum)
      total[size] = total[size + 1] + UInt32(sum >> 32)
    }

    var result = Array(total[0...size])
    reduce(&result)
    return Array(result[0..<size])
  }

  // R^2 mod m by doubling 1 2*32*size times, to move values into Montgomery form.
  var square = [UInt32](repeating: 0, count: size + 1)
  square[0] = 1

  for _ in 0..<(64 * size) {
    var carry: UInt32 = 0

    for index in 0...size {
      let next = square[index] >> 31
      square[index] = square[index] << 1 | carry
      carry = next
    }

    reduce(&square)
  }

  let rSquared = Array(square[0..<size])
  var one = [UInt32](repeating: 0, count: size)
  one[0] = 1
  let baseForm = multiply(limbs(base, size), rSquared)
  var result = multiply(one, rSquared)

  for byte in exponent {
    for bit in stride(from: 7, through: 0, by: -1) {
      result = multiply(result, result)
      if byte >> bit & 1 == 1 { result = multiply(result, baseForm) }
    }
  }

  result = multiply(result, one)
  return (0..<modulus.count).map { index in
    let position = modulus.count - 1 - index
    return UInt8(truncatingIfNeeded: result[position / 4] >> (8 * UInt32(position % 4)))
  }
}
