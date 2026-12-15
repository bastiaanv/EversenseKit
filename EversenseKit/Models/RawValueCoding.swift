import Foundation

/// Reads an unsigned integer out of a persisted raw value.
///
/// Values that survived a property-list, JSON or keyed-archiving round-trip come
/// back as `NSNumber`/`Int` instead of the original Swift integer type, so plain
/// `as? UInt16` casts silently fail. This goes through `NSNumber` and applies an
/// explicit range check for the requested type instead.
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
