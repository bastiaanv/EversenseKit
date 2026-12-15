@testable import EversenseKit
import Foundation
import LoopKit
import Testing

struct StatePersistenceTests {
    private let date = Date(timeIntervalSinceReferenceDate: 800_000_000)

    // MARK: - BatteryReadings

    @Test(arguments: [UInt32(0), UInt32(65_535), UInt32.max])
    func batteryReadingsRoundTrip(recordId: UInt32) throws {
        let readings = BatteryReadings(value: Data([0xDE, 0xAD, 0xBE, 0xEF]), datetime: date, recordId: recordId)

        // Direct encode/decode.
        #expect(BatteryReadings(rawValue: readings.rawValue) == readings)

        // The stored data must survive a property-list round-trip. This is what
        // regressed before: `rawValue` shadowed `value` and stored the dictionary
        // in itself, so the battery data was lost on restore.
        let restored = try Self.plistRoundTrip(readings.rawValue)
        #expect(BatteryReadings(rawValue: restored) == readings)
    }

    // MARK: - CGMReading

    @Test(arguments: [UInt16(0), UInt16(120), UInt16.max])
    func cgmReadingRoundTrip(glucoseInMgDl: UInt16) throws {
        let reading = CGMReading(glucoseInMgDl: glucoseInMgDl, datetime: date, trend: .up, raw: "raw-data")

        #expect(CGMReading(rawValue: reading.rawValue) == reading)

        let restored = try Self.plistRoundTrip(reading.rawValue)
        #expect(CGMReading(rawValue: restored) == reading)

        // The Int/NSNumber forms a persistence layer hands back must decode too;
        // `as? UInt16` on those used to fail and silently drop the reading.
        let intForm: [String: Any] = [
            "glucoseInMgDl": Int(glucoseInMgDl),
            "datetime": date,
            "trend": GlucoseTrend.up.rawValue,
            "raw": "raw-data",
        ]
        #expect(CGMReading(rawValue: intForm) == reading)

        let numberForm: [String: Any] = [
            "glucoseInMgDl": NSNumber(value: glucoseInMgDl),
            "datetime": date,
            "trend": GlucoseTrend.up.rawValue,
            "raw": "raw-data",
        ]
        #expect(CGMReading(rawValue: numberForm) == reading)
    }

    @Test func cgmReadingWithoutTrendRoundTrips() throws {
        let reading = CGMReading(glucoseInMgDl: 100, datetime: date, trend: nil, raw: "raw")

        #expect(CGMReading(rawValue: reading.rawValue) == reading)

        let restored = try Self.plistRoundTrip(reading.rawValue)
        #expect(CGMReading(rawValue: restored) == reading)
    }

    @Test func cgmReadingRejectsOutOfRangeGlucose() {
        let tooLarge: [String: Any] = ["glucoseInMgDl": Int(UInt16.max) + 1, "datetime": date, "raw": "x"]
        #expect(CGMReading(rawValue: tooLarge) == nil)

        let negative: [String: Any] = ["glucoseInMgDl": -1, "datetime": date, "raw": "x"]
        #expect(CGMReading(rawValue: negative) == nil)
    }

    // MARK: - ActiveAlarm

    @Test func activeAlarmRoundTrips() throws {
        let alarm = ActiveAlarm(code: .LowGlucoseAlarm, datetime: date, glucoseInMgDl: UInt16.max, flag: 255, priority: 100)

        #expect(ActiveAlarm(rawValue: alarm.rawValue) == alarm)

        let restored = try Self.plistRoundTrip(alarm.rawValue)
        #expect(ActiveAlarm(rawValue: restored) == alarm)

        // Int/NSNumber forms must decode; `as? UInt16/UInt8` used to drop these.
        let raw: [String: Any] = [
            "code": Int(Alarm.LowGlucoseAlarm.rawValue),
            "datetime": date,
            "glucoseInMgDl": Int(UInt16.max),
            "flag": 255,
            "priority": 100,
        ]
        #expect(ActiveAlarm(rawValue: raw) == alarm)
    }

    @Test func activeAlarmZeroValuesRoundTrip() throws {
        let alarm = ActiveAlarm(code: .CriticalFaultAlarm, datetime: date, glucoseInMgDl: 0, flag: 0, priority: 0)

        #expect(ActiveAlarm(rawValue: alarm.rawValue) == alarm)

        let restored = try Self.plistRoundTrip(alarm.rawValue)
        #expect(ActiveAlarm(rawValue: restored) == alarm)
    }

    @Test func activeAlarmRejectsOutOfRangeFields() {
        let glucoseTooLarge: [String: Any] = [
            "code": Int(Alarm.LowGlucoseAlarm.rawValue),
            "datetime": date,
            "glucoseInMgDl": Int(UInt16.max) + 1,
            "flag": 0,
            "priority": 0,
        ]
        #expect(ActiveAlarm(rawValue: glucoseTooLarge) == nil)

        let flagTooLarge: [String: Any] = [
            "code": Int(Alarm.LowGlucoseAlarm.rawValue),
            "datetime": date,
            "glucoseInMgDl": 100,
            "flag": 256,
            "priority": 0,
        ]
        #expect(ActiveAlarm(rawValue: flagTooLarge) == nil)
    }

    // MARK: - EversenseCGMState upload queues

    @Test func stateRoundTripPreservesUploadQueues() throws {
        let reading = CGMReading(glucoseInMgDl: 120, datetime: date, trend: .flat, raw: "r")
        let battery = BatteryReadings(value: Data([0x01, 0x02]), datetime: date, recordId: 42)
        let alarm = ActiveAlarm(code: .HighGlucoseAlarm, datetime: date, glucoseInMgDl: 130, flag: 1, priority: 2)

        let raw: [String: Any] = [
            "readingsToUpload": [reading.rawValue],
            "batteryReadingsToUpload": [battery.rawValue],
            "activeAlarms": [alarm.rawValue],
        ]

        let state = EversenseCGMState(rawValue: try Self.plistRoundTrip(raw))

        #expect(state.readingsToUpload == [reading])
        #expect(state.batteryReadingsToUpload == [battery])
        #expect(state.activeAlarms == [alarm])
    }

    @Test func uploadQueueKeepsValidEntriesWhenOneRecordIsMalformed() {
        let valid = CGMReading(glucoseInMgDl: 120, datetime: date, trend: nil, raw: "r").rawValue
        let malformed: [String: Any] = ["datetime": date]  // missing required fields

        let state = EversenseCGMState(rawValue: ["readingsToUpload": [valid, malformed]])

        // A malformed record must not take the rest of the queue down with it.
        #expect(state.readingsToUpload.count == 1)
        #expect(state.readingsToUpload.first?.glucoseInMgDl == 120)
    }

    @Test func uploadQueuePreservesReadingsHandedBackAsInt() {
        // Persisted readings can come back with plain Int glucose values; the
        // queue must keep them instead of silently dropping them.
        let raw: [String: Any] = ["glucoseInMgDl": Int(120), "datetime": date, "raw": "r"]
        let state = EversenseCGMState(rawValue: ["readingsToUpload": [raw]])

        #expect(state.readingsToUpload.count == 1)
        #expect(state.readingsToUpload.first?.glucoseInMgDl == 120)
    }

    // MARK: - isFallingRateEnabled key

    @Test func fallingRateEnabledDecodesFromCorrectKey() {
        #expect(EversenseCGMState(rawValue: ["isFallingRateEnabled": true]).isFallingRateEnabled)
    }

    @Test func fallingRateEnabledFallsBackToLegacyKey() {
        #expect(EversenseCGMState(rawValue: ["isRateEnabled": true]).isFallingRateEnabled)
    }

    @Test func fallingRateEnabledPrefersCorrectKeyAndDefaultsFalse() {
        // The correct key wins over the legacy key even when it is false.
        #expect(!EversenseCGMState(rawValue: ["isFallingRateEnabled": false, "isRateEnabled": true]).isFallingRateEnabled)
        // Absent everywhere -> false.
        #expect(!EversenseCGMState(rawValue: [:]).isFallingRateEnabled)
    }

    @Test func fallingRateEnabledIsReSavedUnderCorrectKey() {
        let state = EversenseCGMState(rawValue: ["isRateEnabled": true])

        #expect(state.rawValue["isFallingRateEnabled"] as? Bool == true)
    }

    // MARK: - Helpers

    private static func plistRoundTrip(_ rawValue: [String: Any]) throws -> [String: Any] {
        let data = try PropertyListSerialization.data(fromPropertyList: rawValue, format: .binary, options: 0)
        let restored = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)

        return try #require(restored as? [String: Any])
    }
}
