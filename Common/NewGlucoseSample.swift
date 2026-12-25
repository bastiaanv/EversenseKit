import HealthKit
import LoopKit

extension NewGlucoseSample {
    init(
        cgmManager: EversenseCGMManager,
        value: UInt16,
        trend: GlucoseTrend?,
        dateTime: Date,
        condition: GlucoseCondition? = nil,
        isBackfill: Bool = false
    ) {
        self.init(
            date: dateTime,
            quantity: LoopQuantity(unit: .milligramsPerDeciliter, doubleValue: Double(value)),
            condition: condition,
            trend: trend,
            trendRate: nil,
            isDisplayOnly: false,
            wasUserEntered: false,
            syncIdentifier: "\(dateTime.timeIntervalSince1970)\(value)",
            device: cgmManager.device,
            isBackfill: isBackfill
        )
    }
}
