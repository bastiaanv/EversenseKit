import Foundation

/// Range-checked decode: `as? UInt16` returns nil for a Swift Int that hasn't been through a property list.
func rawUnsignedInteger<T: FixedWidthInteger & UnsignedInteger>(
    _ value: Any?,
    as type: T.Type
) -> T? {
    guard let number = value as? NSNumber else {
        return nil
    }

    let signed = number.int64Value
    guard signed >= 0, let upperBound = Int64(exactly: T.max), signed <= upperBound else {
        return nil
    }

    return T(signed)
}
