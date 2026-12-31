import LoopKit

public struct CGMReading: RawRepresentable, Equatable {
    let glucoseInMgDl: UInt16
    let datetime: Date
    let trend: GlucoseTrend?
    let raw: String
    /// Set when glucose is outside the transmitter's range; glucoseInMgDl is then the edge of the range
    let condition: GlucoseCondition?

    init(glucoseInMgDl: UInt16, datetime: Date, trend: GlucoseTrend?, raw: String, condition: GlucoseCondition? = nil) {
        self.glucoseInMgDl = glucoseInMgDl
        self.datetime = datetime
        self.trend = trend
        self.raw = raw
        self.condition = condition
    }

    public typealias RawValue = [String: Any]
    public init?(rawValue: RawValue) {
        guard let glucoseInMgDl = rawUnsignedInteger(rawValue["glucoseInMgDl"], as: UInt16.self),
              let datetime = rawValue["datetime"] as? Date,
              let raw = rawValue["raw"] as? String
        else {
            return nil
        }

        self.glucoseInMgDl = glucoseInMgDl
        self.datetime = datetime
        self.raw = raw
        condition = (rawValue["condition"] as? GlucoseCondition.RawValue).flatMap(GlucoseCondition.init(rawValue:))

        if let trendRaw = rawValue["trend"] as? GlucoseTrend.RawValue,
           let trend = GlucoseTrend(rawValue: trendRaw)
        {
            self.trend = trend
        } else {
            trend = nil
        }
    }

    public var rawValue: RawValue {
        var encoded: RawValue = [:]
        encoded["glucoseInMgDl"] = Int(glucoseInMgDl)
        encoded["datetime"] = datetime
        encoded["trend"] = trend?.rawValue
        encoded["raw"] = raw
        encoded["condition"] = condition?.rawValue

        return encoded
    }

    var logDescription: String {
        "\(datetime) \(glucoseInMgDl) mg/dl \(trend.map { "\($0)" } ?? "no trend")"
    }
}

public struct CalibrationEvent {
    let glucoseInMgDl: UInt16
    let datetime: Date
}
