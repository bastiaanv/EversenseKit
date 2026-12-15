import Foundation

/// Values that survive a property-list round-trip come back as NSNumber/Int, so plain `as? UInt` casts silently fail.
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
