public struct BatteryReadings: RawRepresentable, Equatable {
    let value: Data
    let datetime: Date
    let recordId: UInt32

    init(value: Data, datetime: Date, recordId: UInt32) {
        self.value = value
        self.datetime = datetime
        self.recordId = recordId
    }

    public typealias RawValue = [String: Any]
    public init?(rawValue: RawValue) {
        guard let value = rawValue["value"] as? Data,
              let datetime = rawValue["datetime"] as? Date,
              let recordId = rawUnsignedInteger(rawValue["recordId"], as: UInt32.self)
        else {
            return nil
        }

        self.value = value
        self.datetime = datetime
        self.recordId = recordId
    }

    public var rawValue: RawValue {
        var encoded: RawValue = [:]
        // `self.value` explicitly: a local named `value` would shadow the stored data.
        encoded["value"] = self.value
        encoded["datetime"] = datetime
        encoded["recordId"] = Int(recordId)

        return encoded
    }
}
