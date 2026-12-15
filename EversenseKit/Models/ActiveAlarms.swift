public struct ActiveAlarm: RawRepresentable, Equatable {
    let code: Alarm
    let datetime: Date
    let glucoseInMgDl: UInt16
    let flag: UInt8
    let priority: UInt8

    init(code: Alarm, datetime: Date, glucoseInMgDl: UInt16, flag: UInt8, priority: UInt8) {
        self.code = code
        self.datetime = datetime
        self.glucoseInMgDl = glucoseInMgDl
        self.flag = flag
        self.priority = priority
    }

    public typealias RawValue = [String: Any]
    public init?(rawValue: RawValue) {
        guard let codeRaw = rawUnsignedInteger(rawValue["code"], as: Alarm.RawValue.self),
              let code = Alarm(rawValue: codeRaw),
              let datetime = rawValue["datetime"] as? Date,
              let glucoseInMgDl = rawUnsignedInteger(rawValue["glucoseInMgDl"], as: UInt16.self),
              let flag = rawUnsignedInteger(rawValue["flag"], as: UInt8.self),
              let priority = rawUnsignedInteger(rawValue["priority"], as: UInt8.self)
        else {
            return nil
        }

        self.code = code
        self.datetime = datetime
        self.glucoseInMgDl = glucoseInMgDl
        self.flag = flag
        self.priority = priority
    }

    public var rawValue: RawValue {
        var encoded: RawValue = [:]
        // Store as Int: native UInt8/UInt16 are not property-list objects and do
        // not survive every persistence round-trip.
        encoded["code"] = Int(code.rawValue)
        encoded["datetime"] = datetime
        encoded["glucoseInMgDl"] = Int(glucoseInMgDl)
        encoded["flag"] = Int(flag)
        encoded["priority"] = Int(priority)

        return encoded
    }
}
