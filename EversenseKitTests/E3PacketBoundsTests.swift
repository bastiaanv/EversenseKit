@testable import EversenseKit
import Foundation
import Testing

/// Bounds-check suite for the EversenseE3 packet parsers and the shared
/// `BasePacket.start` clamp / `BinaryOperations` timezone helpers
/// (issue #82 part 2, issue #83 leftovers).
///
/// Same conventions as `PacketParserBoundsTests`: every fixed-layout parser is
/// swept over truncations 0…minimum−1, plus a well-formed and an oversized
/// payload. Truncated responses must return the parser's failure response
/// (empty/zero/unknown values), never trap. Value semantics tracked in #88
/// (2-byte index widths, `<< 7` glucose composition, STALE→.flat, sign
/// discarding) are deliberately left untouched.
struct E3PacketBoundsTests {
    /// Three filler bytes stand in for the flash-register response header that
    /// precedes the payload at `start` == 3.
    private var flashHeader: Data {
        Data([0xAC, 0x00, 0x00])
    }

    // MARK: - Two-byte flash-register reads (start == 3, need 5 bytes)

    @Test(arguments: 0 ..< 5) func signalStrengthRawRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0xD0, 0x07]) // 2000 -> Excellent
        let result = EversenseE3.GetSignalStrengthRawPacket().parseResponse(data: payload.prefix(length))
        #expect(result.signalStrength == .NoSignal)
        #expect(result.rawValue == 0)
    }

    @Test(arguments: [5, 7]) func signalStrengthRawParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0xD0, 0x07]) + Data(repeating: 0xFF, count: length - 5)
        let result = EversenseE3.GetSignalStrengthRawPacket().parseResponse(data: payload)
        #expect(result.rawValue == 2000)
        #expect(result.signalStrength == .Excellent)
    }

    @Test(arguments: 0 ..< 5) func completedCalibrationsCountRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x2A, 0x01]) // 298
        let result = EversenseE3.GetCompletedCalibrationsCountPacket().parseResponse(data: payload.prefix(length))
        #expect(result.value == 0)
    }

    @Test(arguments: [5, 7]) func completedCalibrationsCountParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x2A, 0x01]) + Data(repeating: 0xFF, count: length - 5)
        let result = EversenseE3.GetCompletedCalibrationsCountPacket().parseResponse(data: payload)
        #expect(result.value == 298)
    }

    @Test(arguments: 0 ..< 5) func bleDisconnectRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x2C, 0x01]) // 300
        let result = EversenseE3.GetBleDisconnectPacket().parseResponse(data: payload.prefix(length))
        #expect(result.interval == 0)
    }

    @Test(arguments: [5, 7]) func bleDisconnectParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x2C, 0x01]) + Data(repeating: 0xFF, count: length - 5)
        let result = EversenseE3.GetBleDisconnectPacket().parseResponse(data: payload)
        #expect(result.interval == 300)
    }

    @Test(arguments: 0 ..< 5) func insertionTimeRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x00, 0x48]) // 09:00:00
        let result = EversenseE3.GetInsertionTimePacket().parseResponse(data: payload.prefix(length))
        #expect(result.insertionTime.hour == nil)
        #expect(result.insertionTime.minute == nil)
        #expect(result.insertionTime.second == nil)
    }

    @Test(arguments: [5, 7]) func insertionTimeParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x00, 0x48]) + Data(repeating: 0xFF, count: length - 5)
        let result = EversenseE3.GetInsertionTimePacket().parseResponse(data: payload)
        // hour = 0x48 >> 3 = 9; minute/second are decoded from both bytes.
        #expect(result.insertionTime.hour == 9)
        #expect(result.insertionTime.minute == 0)
        #expect(result.insertionTime.second == 0)
    }

    @Test(arguments: 0 ..< 5) func lastCalibrationDateRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x21, 0x00]) // 2000-01-01
        let result = EversenseE3.GetLastCalibrationDatePacket().parseResponse(data: payload.prefix(length))
        #expect(result.date.year == nil)
        #expect(result.date.month == nil)
        #expect(result.date.day == nil)
    }

    @Test(arguments: [5, 7]) func lastCalibrationDateParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x21, 0x00]) + Data(repeating: 0xFF, count: length - 5)
        let result = EversenseE3.GetLastCalibrationDatePacket().parseResponse(data: payload)
        #expect(result.date.year == 2000)
        #expect(result.date.month == 1)
        #expect(result.date.day == 1)
    }

    // MARK: - Single-byte flash-register reads (start == 3, need 4 bytes)

    @Test(arguments: 0 ..< 4) func calibrationReadinessRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x01])
        let result = EversenseE3.GetCalibrationReadinessPacket().parseResponse(data: payload.prefix(length))
        #expect(result.calibrationReadiness == .Unknown)
    }

    @Test(arguments: [4, 6]) func calibrationReadinessParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x01]) + Data(repeating: 0xFF, count: length - 4)
        let result = EversenseE3.GetCalibrationReadinessPacket().parseResponse(data: payload)
        #expect(result.calibrationReadiness == .NotEnoughData)
    }

    @Test(arguments: 0 ..< 4) func rateFallingThresholdRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x32]) // 50 / 10 = 5.0
        let result = EversenseE3.GetRateFallingThresholdPacket().parseResponse(data: payload.prefix(length))
        #expect(result.value == 0)
    }

    @Test(arguments: [4, 6]) func rateFallingThresholdParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x32]) + Data(repeating: 0xFF, count: length - 4)
        let result = EversenseE3.GetRateFallingThresholdPacket().parseResponse(data: payload)
        #expect(result.value == 5.0)
    }

    @Test(arguments: 0 ..< 4) func batteryPercentageRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x0B])
        let result = EversenseE3.GetBatteryPercentagePacket().parseResponse(data: payload.prefix(length))
        #expect(result.value == .unknown)
    }

    @Test(arguments: [4, 6]) func batteryPercentageParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x0B]) + Data(repeating: 0xFF, count: length - 4)
        let result = EversenseE3.GetBatteryPercentagePacket().parseResponse(data: payload)
        #expect(result.value == .Percentage100)
    }

    @Test(arguments: 0 ..< 4) func highGlucoseAlarmEnabledRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x55])
        let result = EversenseE3.GetHighGlucoseAlarmEnabledPacket().parseResponse(data: payload.prefix(length))
        #expect(!result.value)
    }

    @Test(arguments: [UInt8(0x55), UInt8(0x00)]) func highGlucoseAlarmEnabledParsesWellFormedPayload(value: UInt8) {
        let payload = flashHeader + Data([value])
        let result = EversenseE3.GetHighGlucoseAlarmEnabledPacket().parseResponse(data: payload)
        #expect(result.value == (value == 0x55))

        let oversized = EversenseE3.GetHighGlucoseAlarmEnabledPacket().parseResponse(data: payload + Data([0xFF]))
        #expect(oversized.value == (value == 0x55))
    }

    @Test(arguments: 0 ..< 4) func currentCalibrationPhaseRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x01])
        let result = EversenseE3.GetCurrentCalibrationPhasePacket().parseResponse(data: payload.prefix(length))
        #expect(result.phase == .UNKNOWN)
    }

    @Test(arguments: [4, 6]) func currentCalibrationPhaseParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x01]) + Data(repeating: 0xFF, count: length - 4)
        let result = EversenseE3.GetCurrentCalibrationPhasePacket().parseResponse(data: payload)
        #expect(result.phase == .WARM_UP)
    }

    // MARK: - Four-byte flash-register reads (start == 3, need 7 bytes)

    @Test(arguments: 0 ..< 7) func versionRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x31, 0x32, 0x33, 0x34]) // "1234"
        let result = EversenseE3.GetVersionPacket().parseResponse(data: payload.prefix(length))
        #expect(result.version.isEmpty)
    }

    @Test(arguments: [7, 9]) func versionParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x31, 0x32, 0x33, 0x34]) + Data(repeating: 0xFF, count: length - 7)
        let result = EversenseE3.GetVersionPacket().parseResponse(data: payload)
        #expect(result.version == "1234")
    }

    @Test(arguments: 0 ..< 7) func sensorIdRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x31, 0x32, 0x33, 0x34])
        let result = EversenseE3.GetSensorIdPacket().parseResponse(data: payload.prefix(length))
        #expect(result.sensorId.isEmpty)
    }

    @Test(arguments: [7, 9]) func sensorIdParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x31, 0x32, 0x33, 0x34]) + Data(repeating: 0xFF, count: length - 7)
        let result = EversenseE3.GetSensorIdPacket().parseResponse(data: payload)
        #expect(result.sensorId == Data([0x31, 0x32, 0x33, 0x34]))
    }

    // MARK: - Log-range reads (start == 0)

    @Test(arguments: 0 ..< 6) func glucoseLogRangeRejectsTruncatedPayload(length: Int) {
        let payload = Data([0x01, 0x00, 0x00, 0x23, 0x00, 0x00]) // from 1, to 35
        let result = EversenseE3.GetLogRangePacket(type: .bloodGlucose).parseResponse(data: payload.prefix(length))
        #expect(result.rangeFrom == 0)
        #expect(result.rangeTo == 0)
    }

    @Test(arguments: [6, 8]) func glucoseLogRangeParsesWellFormedPayload(length: Int) {
        let payload = Data([0x01, 0x00, 0x00, 0x23, 0x00, 0x00]) + Data(repeating: 0xFF, count: length - 6)
        let result = EversenseE3.GetLogRangePacket(type: .bloodGlucose).parseResponse(data: payload)
        #expect(result.rangeFrom == 1)
        #expect(result.rangeTo == 35)
    }

    @Test(arguments: 0 ..< 4) func calibrationLogRangeRejectsTruncatedPayload(length: Int) {
        let payload = Data([0x01, 0x00, 0x02, 0x00]) // from 1, to 2 (2-byte indices)
        let result = EversenseE3.GetLogRangePacket(type: .calibration).parseResponse(data: payload.prefix(length))
        #expect(result.rangeFrom == 0)
        #expect(result.rangeTo == 0)
    }

    @Test(arguments: [4, 5, 6]) func calibrationLogRangeParsesWellFormedPayload(length: Int) {
        // The calibration layout needs only 4 bytes; 5-6 byte payloads must
        // still parse instead of being rejected by the wider glucose guard.
        let payload = Data([0x01, 0x00, 0x02, 0x00]) + Data(repeating: 0xFF, count: length - 4)
        let result = EversenseE3.GetLogRangePacket(type: .calibration).parseResponse(data: payload)
        #expect(result.rangeFrom == 1)
        #expect(result.rangeTo == 2)
    }

    // MARK: - Ping (needs 4 bytes)

    @Test(arguments: 0 ..< 4) func pingRejectsTruncatedPayload(length: Int) {
        let payload = Data([0x01, 0x02, 0x03, 0x04])
        let result = EversenseE3.PingPacket().parseResponse(data: payload.prefix(length))
        #expect(result.transmitterId == "0")
    }

    @Test(arguments: [4, 6]) func pingParsesWellFormedPayload(length: Int) {
        let payload = Data([0x01, 0x02, 0x03, 0x04]) + Data(repeating: 0xFF, count: length - 4)
        let result = EversenseE3.PingPacket().parseResponse(data: payload)
        // Little-endian 0x04030201.
        #expect(result.transmitterId == "67305985")
    }

    // MARK: - Current datetime (start == 0, needs 7 bytes)

    private var currentDateTimePayload: Data {
        // date, time, timezone offset and the (always-positive) sign byte.
        Data([0x21, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
    }

    @Test(arguments: 0 ..< 7) func currentDateTimeRejectsTruncatedPayload(length: Int) {
        let result = EversenseE3.GetCurrentDateTimePacket().parseResponse(data: currentDateTimePayload.prefix(length))
        #expect(result.datetime == .distantPast)
    }

    @Test(arguments: [7, 9]) func currentDateTimeParsesWellFormedPayload(length: Int) {
        let payload = currentDateTimePayload + Data(repeating: 0xFF, count: length - 7)
        let result = EversenseE3.GetCurrentDateTimePacket().parseResponse(data: payload)
        #expect(result.datetime != .distantPast)
    }

    // MARK: - Current glucose (start == 0, needs 13 bytes)

    private var currentGlucosePayload: Data {
        // Real captured payload with response type and checksum stripped
        // (as PeripheralManager does before parsing): 186 mg/dl, trend 0x10.
        Data(hexString: "114d003434f3a000ba0000001000004a") ?? Data()
    }

    @Test(arguments: 0 ..< 13) func currentGlucoseRejectsTruncatedPayload(length: Int) {
        let result = EversenseE3.GetCurrentGlucosePacket().parseResponse(data: currentGlucosePayload.prefix(length))
        // 0xFFFF is rejected by the caller's sanity check, never read as glucose.
        #expect(result.glucoseInMgDl == 0xFFFF)
        #expect(result.datetime == .distantPast)
        #expect(result.trend == .flat)
    }

    @Test(arguments: [13, 15]) func currentGlucoseParsesWellFormedPayload(length: Int) {
        let payload = currentGlucosePayload + Data(repeating: 0xFF, count: length - 13)
        let result = EversenseE3.GetCurrentGlucosePacket().parseResponse(data: payload)
        #expect(result.glucoseInMgDl == 186)
        #expect(result.trend == .upUp)
        #expect(result.datetime != .distantPast)
    }

    // MARK: - Log records (start == 0)

    private var alertLogPayload: Data {
        // index (2 bytes), date, time, unused byte, alarm flag (0x0F -> 15).
        Data([0x05, 0x00, 0x21, 0x00, 0x00, 0x00, 0x00, 0x0F])
    }

    @Test(arguments: 0 ..< 8) func alertLogRejectsTruncatedPayload(length: Int) {
        let result = EversenseE3.GetAlertLogPacket(index: 0).parseResponse(data: alertLogPayload.prefix(length))
        #expect(result.index == 0)
        #expect(result.datetime == .distantPast)
        #expect(result.alarm == .unknown)
    }

    @Test(arguments: [8, 10]) func alertLogParsesWellFormedPayload(length: Int) {
        let payload = alertLogPayload + Data(repeating: 0xFF, count: length - 8)
        let result = EversenseE3.GetAlertLogPacket(index: 0).parseResponse(data: payload)
        #expect(result.index == 5)
        #expect(result.alarm == .HighGlucoseAlarm)
        #expect(result.datetime != .distantPast)
    }

    private var calibrationLogPayload: Data {
        // index (2 bytes), date, time, glucose low, unused byte,
        // glucose high (<< 7, kept as-is per #88), flag.
        Data([0x02, 0x00, 0x21, 0x00, 0x00, 0x00, 0x64, 0x00, 0x00, 0x01])
    }

    @Test(arguments: 0 ..< 10) func calibrationLogRejectsTruncatedPayload(length: Int) {
        let result = EversenseE3.GetCalibrationLogPacket(index: 0).parseResponse(data: calibrationLogPayload.prefix(length))
        #expect(result.index == 0)
        #expect(result.datetime == .distantPast)
        #expect(result.glucoseInMgDl == 0)
        #expect(result.flag == .UNKNOWN_FAILURE)
    }

    @Test(arguments: [10, 12]) func calibrationLogParsesWellFormedPayload(length: Int) {
        let payload = calibrationLogPayload + Data(repeating: 0xFF, count: length - 10)
        let result = EversenseE3.GetCalibrationLogPacket(index: 0).parseResponse(data: payload)
        #expect(result.index == 2)
        #expect(result.glucoseInMgDl == 100)
        #expect(result.flag == .ACTUALLY_USED_FOR_CALIBRATION)
        #expect(result.datetime != .distantPast)
    }

    private var glucoseLogPayload: Data {
        // index (3 bytes), date, time, glucose (2 bytes).
        Data([0x01, 0x00, 0x00, 0x21, 0x00, 0x00, 0x00, 0x64, 0x00])
    }

    @Test(arguments: 0 ..< 9) func glucoseLogRejectsTruncatedPayload(length: Int) {
        let result = EversenseE3.GetGlucoseLogPacket(index: 0).parseResponse(data: glucoseLogPayload.prefix(length))
        #expect(result.index == 0)
        #expect(result.datetime == .distantPast)
        #expect(result.glucoseInMgDl == 0xFFFF)
    }

    @Test(arguments: [9, 11]) func glucoseLogParsesWellFormedPayload(length: Int) {
        let payload = glucoseLogPayload + Data(repeating: 0xFF, count: length - 9)
        let result = EversenseE3.GetGlucoseLogPacket(index: 0).parseResponse(data: payload)
        #expect(result.index == 1)
        #expect(result.glucoseInMgDl == 100)
        #expect(result.datetime != .distantPast)
    }

    // MARK: - Glucose alerts & status (flags are zero-padded to 13 bytes)

    @Test func glucoseAlertsAndStatusAcceptsEmptyPayload() {
        let result = EversenseE3.GetGlucoseAlertsAndStatusPacket(currentGlucose: 180).parseResponse(data: Data())
        #expect(result.alarms.isEmpty)
    }

    @Test func glucoseAlertsAndStatusAcceptsAllZeroPayload() {
        let result = EversenseE3.GetGlucoseAlertsAndStatusPacket(currentGlucose: 180)
            .parseResponse(data: Data(repeating: 0, count: 13))
        #expect(result.alarms.isEmpty)
    }

    @Test(arguments: [1, 5, 13]) func glucoseAlertsAndStatusPadsShortPayload(length: Int) {
        // A single flag byte survives truncation: the padding keeps the flag
        // reads in bounds and the alarm is still reported.
        let payload = Data([0x02]) + Data(repeating: 0, count: length - 1)
        let result = EversenseE3.GetGlucoseAlertsAndStatusPacket(currentGlucose: 180).parseResponse(data: payload)
        #expect(result.alarms.count == 1)
        #expect(result.alarms.first?.code == .HighGlucoseAlarm)
        #expect(result.alarms.first?.glucoseInMgDl == 180)
    }

    @Test func glucoseAlertsAndStatusIgnoresOversizedPayload() {
        let payload = Data([0x02]) + Data(repeating: 0, count: 20)
        let result = EversenseE3.GetGlucoseAlertsAndStatusPacket(currentGlucose: 180).parseResponse(data: payload)
        #expect(result.alarms.count == 1)
        #expect(result.alarms.first?.code == .HighGlucoseAlarm)
    }

    // MARK: - Set packet conversions (#83 leftovers)

    @Test func appVersionParsesValidVersion() {
        #expect(EversenseE3.SetAppVersionPacket.parseAppVersion(version: "8.0.1") == Data([0x01, 0x00, 0x00, 0x08]))
        #expect(EversenseE3.SetAppVersionPacket.parseAppVersion(version: "255.255.255") == Data([0xFF, 0x00, 0xFF, 0xFF]))
        // Extra components are ignored; the asymmetric byte layout is kept (#88).
        #expect(EversenseE3.SetAppVersionPacket.parseAppVersion(version: "1.2.3.4") == Data([0x03, 0x00, 0x02, 0x01]))
    }

    @Test(arguments: ["", "1", "1.2", "1.2.", "a.b.c", "1.2.300", "256.0.0", "-1.0.0", "1.-2.3"])
    func appVersionRejectsInvalidVersions(version: String) {
        // Missing components, non-numeric components and components outside
        // 0...255 (which would trap in the UInt8 narrowing below) are rejected.
        #expect(EversenseE3.SetAppVersionPacket.parseAppVersion(version: version) == nil)
    }

    @Test(arguments: [TimeInterval(300), TimeInterval(0), TimeInterval(-1), TimeInterval(70_000), .nan])
    func setBleDisconnectClampsInterval(interval: TimeInterval) {
        let data = EversenseE3.SetBleDisconnectPacket(interval: interval).getRequestData()
        #expect(data.count == 8)

        let expected: UInt16
        switch interval {
        case let value where value.isFinite && value < 0:
            expected = 0
        case let value where value.isFinite && value > Double(UInt16.max):
            expected = UInt16.max
        case let value where value.isFinite:
            expected = UInt16(value)
        default:
            expected = 0
        }

        // The two-byte payload sits before the trailing checksum.
        let encoded = UInt16(data[4]) | (UInt16(data[5]) << 8)
        #expect(encoded == expected)
    }

    @Test(arguments: [TimeInterval(minutes: 20), TimeInterval(minutes: 300), TimeInterval(minutes: -5), .nan])
    func setPredictionLowTimeClampsMinutes(time: TimeInterval) {
        let minutes = time.minutes
        let expected: UInt8 = minutes.isFinite ? UInt8(min(max(minutes, 0), 255)) : 0
        #expect(EversenseE3.SetPredictionLowTimePacket(time: time).value == expected)
    }

    @Test(arguments: [TimeInterval(minutes: 20), TimeInterval(minutes: 300), TimeInterval(minutes: -5), .nan])
    func setHighGlucoseRepeatIntervalDayClampsMinutes(interval: TimeInterval) {
        let data = EversenseE3.SetHighGlucoseRepeatIntervalDayPacket(interval: interval).getRequestData()
        #expect(data.count == 7)

        let minutes = interval.minutes
        let expected: UInt8 = minutes.isFinite ? UInt8(min(max(minutes, 0), 255)) : 0
        #expect(data[4] == expected)
    }

    @Test func alreadySafeSetPacketsBuildFixedWidthPayloads() {
        // These packets pass pre-sized values (UInt8/UInt16) through to
        // CommandOperations, which guards the payload length; no trapping
        // conversion exists to fix. SetRateRisingEnabledPacket maps a Bool to
        // a fixed byte (its ignored response belongs to #86).
        #expect(EversenseE3.SetRateFallingThresholdPacket(value: UInt8.max).getRequestData().count == 7)
        #expect(EversenseE3.SetLowGlucoseAlarmPacket(value: 0).getRequestData().count == 8)
        #expect(EversenseE3.SetLowGlucoseAlarmPacket(value: UInt16.max).getRequestData().count == 8)
        #expect(EversenseE3.SetHighGlucoseAlarmPacket(value: UInt16.max).getRequestData().count == 8)
        #expect(EversenseE3.SetRateRisingEnabledPacket(enabled: true).getRequestData().count == 7)
        #expect(EversenseE3.SetRateRisingEnabledPacket(enabled: false).getRequestData().count == 7)
    }

    @Test(arguments: [TimeInterval(minutes: 20), TimeInterval(minutes: 300), TimeInterval(minutes: -5), .nan])
    func setPredictionHighTimeClampsMinutes(time: TimeInterval) {
        let minutes = time.minutes
        let expected: UInt8 = minutes.isFinite ? UInt8(min(max(minutes, 0), 255)) : 0
        #expect(EversenseE3.SetPredictionHighTimePacket(time: time).value == expected)
    }

    @Test(arguments: [TimeInterval(minutes: 20), TimeInterval(minutes: 300), TimeInterval(minutes: -5), .nan])
    func setRepeatIntervalSiblingsClampMinutes(interval: TimeInterval) {
        let minutes = interval.minutes
        let expected: UInt8 = minutes.isFinite ? UInt8(min(max(minutes, 0), 255)) : 0

        // The Night variants and the low/day packet share the day packet's
        // single-byte write layout: payload byte before the trailing checksum.
        let highNight = EversenseE3.SetHighGlucoseRepeatIntervalNightPacket(interval: interval).getRequestData()
        let lowDay = EversenseE3.SetLowGlucoseRepeatIntervalDayPacket(interval: interval).getRequestData()
        let lowNight = EversenseE3.SetLowGlucoseRepeatIntervalNightPacket(interval: interval).getRequestData()
        #expect(highNight.count == 7)
        #expect(lowDay.count == 7)
        #expect(lowNight.count == 7)
        #expect(highNight[4] == expected)
        #expect(lowDay[4] == expected)
        #expect(lowNight[4] == expected)
    }

    // MARK: - Additional flash-register reads (issue #82 follow-up)
    //
    // Same start == 3 flash-register layout as the parsers above; every one of
    // them indexed the payload without a length check before this guard pass.

    @Test(arguments: 0 ..< 4) func mmaFeaturesRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x2A])
        let result = EversenseE3.GetMmaFeaturesPacket().parseResponse(data: payload.prefix(length))
        #expect(result.value == 0)
    }

    @Test(arguments: [4, 6]) func mmaFeaturesParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x2A]) + Data(repeating: 0xFF, count: length - 4)
        let result = EversenseE3.GetMmaFeaturesPacket().parseResponse(data: payload)
        #expect(result.value == 42)
    }

    @Test(arguments: 0 ..< 4) func vibrateModeRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x55])
        let result = EversenseE3.GetVibrateModePacket().parseResponse(data: payload.prefix(length))
        #expect(result.value == nil)
    }

    @Test(arguments: [UInt8(0x55), UInt8(0x00)]) func vibrateModeParsesWellFormedPayload(value: UInt8) {
        let payload = flashHeader + Data([value])
        let result = EversenseE3.GetVibrateModePacket().parseResponse(data: payload)
        #expect(result.value == (value == 0x55))

        let oversized = EversenseE3.GetVibrateModePacket().parseResponse(data: payload + Data([0xFF]))
        #expect(oversized.value == (value == 0x55))
    }

    @Test(arguments: 0 ..< 4) func isOneCalPhaseRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x55])
        let result = EversenseE3.GetIsOneCalPhasePacket().parseResponse(data: payload.prefix(length))
        #expect(!result.value)
    }

    @Test(arguments: [UInt8(0x55), UInt8(0x00)]) func isOneCalPhaseParsesWellFormedPayload(value: UInt8) {
        let payload = flashHeader + Data([value])
        let result = EversenseE3.GetIsOneCalPhasePacket().parseResponse(data: payload)
        #expect(result.value == (value == 0x55))

        let oversized = EversenseE3.GetIsOneCalPhasePacket().parseResponse(data: payload + Data([0xFF]))
        #expect(oversized.value == (value == 0x55))
    }

    @Test(arguments: 0 ..< 4) func highGlucoseRepeatIntervalRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x0F])
        let result = EversenseE3.GetHighGlucoseRepeatIntervalPacket().parseResponse(data: payload.prefix(length))
        #expect(result.interval == .minutes(0))
    }

    @Test(arguments: [4, 6]) func highGlucoseRepeatIntervalParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x0F]) + Data(repeating: 0xFF, count: length - 4)
        let result = EversenseE3.GetHighGlucoseRepeatIntervalPacket().parseResponse(data: payload)
        #expect(result.interval == .minutes(15))
    }

    @Test(arguments: 0 ..< 4) func lowGlucoseRepeatIntervalRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x0F])
        let result = EversenseE3.GetLowGlucoseRepeatIntervalPacket().parseResponse(data: payload.prefix(length))
        #expect(result.interval == .minutes(0))
    }

    @Test(arguments: [4, 6]) func lowGlucoseRepeatIntervalParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x0F]) + Data(repeating: 0xFF, count: length - 4)
        let result = EversenseE3.GetLowGlucoseRepeatIntervalPacket().parseResponse(data: payload)
        #expect(result.interval == .minutes(15))
    }

    @Test(arguments: 0 ..< 4) func predictiveHighAlertsRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x55])
        let result = EversenseE3.GetPredictiveHighAlertsPacket().parseResponse(data: payload.prefix(length))
        #expect(!result.value)
    }

    @Test(arguments: [UInt8(0x55), UInt8(0x00)]) func predictiveHighAlertsParsesWellFormedPayload(value: UInt8) {
        let payload = flashHeader + Data([value])
        let result = EversenseE3.GetPredictiveHighAlertsPacket().parseResponse(data: payload)
        #expect(result.value == (value == 0x55))

        let oversized = EversenseE3.GetPredictiveHighAlertsPacket().parseResponse(data: payload + Data([0xFF]))
        #expect(oversized.value == (value == 0x55))
    }

    @Test(arguments: 0 ..< 4) func predictiveLowAlertsRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x55])
        let result = EversenseE3.GetPredictiveLowAlertsPacket().parseResponse(data: payload.prefix(length))
        #expect(!result.value)
    }

    @Test(arguments: [UInt8(0x55), UInt8(0x00)]) func predictiveLowAlertsParsesWellFormedPayload(value: UInt8) {
        let payload = flashHeader + Data([value])
        let result = EversenseE3.GetPredictiveLowAlertsPacket().parseResponse(data: payload)
        #expect(result.value == (value == 0x55))

        let oversized = EversenseE3.GetPredictiveLowAlertsPacket().parseResponse(data: payload + Data([0xFF]))
        #expect(oversized.value == (value == 0x55))
    }

    @Test(arguments: 0 ..< 4) func predictiveFallingTimeIntervalRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x1E])
        let result = EversenseE3.GetPredictiveFallingTimeIntervalPacket().parseResponse(data: payload.prefix(length))
        #expect(result.value == .minutes(0))
    }

    @Test(arguments: [4, 6]) func predictiveFallingTimeIntervalParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x1E]) + Data(repeating: 0xFF, count: length - 4)
        let result = EversenseE3.GetPredictiveFallingTimeIntervalPacket().parseResponse(data: payload)
        #expect(result.value == .minutes(30))
    }

    @Test(arguments: 0 ..< 4) func predictiveRisingTimeIntervalRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x1E])
        let result = EversenseE3.GetPredictiveRisingTimeIntervalPacket().parseResponse(data: payload.prefix(length))
        #expect(result.value == .minutes(0))
    }

    @Test(arguments: [4, 6]) func predictiveRisingTimeIntervalParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x1E]) + Data(repeating: 0xFF, count: length - 4)
        let result = EversenseE3.GetPredictiveRisingTimeIntervalPacket().parseResponse(data: payload)
        #expect(result.value == .minutes(30))
    }

    @Test(arguments: 0 ..< 4) func rateFallingAlertRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x55])
        let result = EversenseE3.GetRateFallingAlertPacket().parseResponse(data: payload.prefix(length))
        #expect(!result.value)
    }

    @Test(arguments: [UInt8(0x55), UInt8(0x00)]) func rateFallingAlertParsesWellFormedPayload(value: UInt8) {
        let payload = flashHeader + Data([value])
        let result = EversenseE3.GetRateFallingAlertPacket().parseResponse(data: payload)
        #expect(result.value == (value == 0x55))

        let oversized = EversenseE3.GetRateFallingAlertPacket().parseResponse(data: payload + Data([0xFF]))
        #expect(oversized.value == (value == 0x55))
    }

    @Test(arguments: 0 ..< 4) func rateRisingAlertRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x55])
        let result = EversenseE3.GetRateRisingAlertPacket().parseResponse(data: payload.prefix(length))
        #expect(!result.value)
    }

    @Test(arguments: [UInt8(0x55), UInt8(0x00)]) func rateRisingAlertParsesWellFormedPayload(value: UInt8) {
        let payload = flashHeader + Data([value])
        let result = EversenseE3.GetRateRisingAlertPacket().parseResponse(data: payload)
        #expect(result.value == (value == 0x55))

        let oversized = EversenseE3.GetRateRisingAlertPacket().parseResponse(data: payload + Data([0xFF]))
        #expect(oversized.value == (value == 0x55))
    }

    @Test(arguments: 0 ..< 4) func rateRisingThresholdRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x32]) // 50 / 10 = 5.0
        let result = EversenseE3.GetRateRisingThresholdPacket().parseResponse(data: payload.prefix(length))
        #expect(result.value == 0)
    }

    @Test(arguments: [4, 6]) func rateRisingThresholdParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x32]) + Data(repeating: 0xFF, count: length - 4)
        let result = EversenseE3.GetRateRisingThresholdPacket().parseResponse(data: payload)
        #expect(result.value == 5.0)
    }

    @Test(arguments: 0 ..< 5) func insertionDateRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x21, 0x00]) // 2000-01-01
        let result = EversenseE3.GetInsertionDatePacket().parseResponse(data: payload.prefix(length))
        #expect(result.insertionDate.year == nil)
        #expect(result.insertionDate.month == nil)
        #expect(result.insertionDate.day == nil)
    }

    @Test(arguments: [5, 7]) func insertionDateParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x21, 0x00]) + Data(repeating: 0xFF, count: length - 5)
        let result = EversenseE3.GetInsertionDatePacket().parseResponse(data: payload)
        #expect(result.insertionDate.year == 2000)
        #expect(result.insertionDate.month == 1)
        #expect(result.insertionDate.day == 1)
    }

    @Test(arguments: 0 ..< 5) func nextCalibrationDateRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x21, 0x00])
        let result = EversenseE3.GetNextCalibrationDatePacket().parseResponse(data: payload.prefix(length))
        #expect(result.date.year == nil)
        #expect(result.date.month == nil)
        #expect(result.date.day == nil)
    }

    @Test(arguments: [5, 7]) func nextCalibrationDateParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x21, 0x00]) + Data(repeating: 0xFF, count: length - 5)
        let result = EversenseE3.GetNextCalibrationDatePacket().parseResponse(data: payload)
        #expect(result.date.year == 2000)
        #expect(result.date.month == 1)
        #expect(result.date.day == 1)
    }

    @Test(arguments: 0 ..< 5) func lastCalibrationTimeRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x00, 0x48]) // 09:00:00
        let result = EversenseE3.GetLastCalibrationTimePacket().parseResponse(data: payload.prefix(length))
        #expect(result.time.hour == nil)
        #expect(result.time.minute == nil)
        #expect(result.time.second == nil)
    }

    @Test(arguments: [5, 7]) func lastCalibrationTimeParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x00, 0x48]) + Data(repeating: 0xFF, count: length - 5)
        let result = EversenseE3.GetLastCalibrationTimePacket().parseResponse(data: payload)
        #expect(result.time.hour == 9)
        #expect(result.time.minute == 0)
        #expect(result.time.second == 0)
    }

    @Test(arguments: 0 ..< 5) func nextCalibrationTimeRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x00, 0x48])
        let result = EversenseE3.GetNextCalibrationTimePacket().parseResponse(data: payload.prefix(length))
        #expect(result.time.hour == nil)
        #expect(result.time.minute == nil)
        #expect(result.time.second == nil)
    }

    @Test(arguments: [5, 7]) func nextCalibrationTimeParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x00, 0x48]) + Data(repeating: 0xFF, count: length - 5)
        let result = EversenseE3.GetNextCalibrationTimePacket().parseResponse(data: payload)
        #expect(result.time.hour == 9)
        #expect(result.time.minute == 0)
        #expect(result.time.second == 0)
    }

    @Test(arguments: 0 ..< 5) func highGlucoseAlarmRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x64, 0x00]) // 100
        let result = EversenseE3.GetHighGlucoseAlarmPacket().parseResponse(data: payload.prefix(length))
        #expect(result.valueInMgDl == 0)
    }

    @Test(arguments: [5, 7]) func highGlucoseAlarmParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x64, 0x00]) + Data(repeating: 0xFF, count: length - 5)
        let result = EversenseE3.GetHighGlucoseAlarmPacket().parseResponse(data: payload)
        #expect(result.valueInMgDl == 100)
    }

    @Test(arguments: 0 ..< 5) func lowGlucoseAlarmRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x64, 0x00])
        let result = EversenseE3.GetLowGlucoseAlarmPacket().parseResponse(data: payload.prefix(length))
        #expect(result.valueInMgDl == 0)
    }

    @Test(arguments: [5, 7]) func lowGlucoseAlarmParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x64, 0x00]) + Data(repeating: 0xFF, count: length - 5)
        let result = EversenseE3.GetLowGlucoseAlarmPacket().parseResponse(data: payload)
        #expect(result.valueInMgDl == 100)
    }

    @Test(arguments: 0 ..< 5) func predictiveFallingThresholdRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x64, 0x00])
        let result = EversenseE3.GetPredictiveFallingThresholdPacket().parseResponse(data: payload.prefix(length))
        #expect(result.value == 0)
    }

    @Test(arguments: [5, 7]) func predictiveFallingThresholdParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x64, 0x00]) + Data(repeating: 0xFF, count: length - 5)
        let result = EversenseE3.GetPredictiveFallingThresholdPacket().parseResponse(data: payload)
        #expect(result.value == 100)
    }

    @Test(arguments: 0 ..< 5) func predictiveRisingThresholdRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x64, 0x00])
        let result = EversenseE3.GetPredictiveRisingThresholdPacket().parseResponse(data: payload.prefix(length))
        #expect(result.value == 0)
    }

    @Test(arguments: [5, 7]) func predictiveRisingThresholdParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x64, 0x00]) + Data(repeating: 0xFF, count: length - 5)
        let result = EversenseE3.GetPredictiveRisingThresholdPacket().parseResponse(data: payload)
        #expect(result.value == 100)
    }

    @Test(arguments: 0 ..< 7) func versionExtendedRejectsTruncatedPayload(length: Int) {
        let payload = flashHeader + Data([0x31, 0x32, 0x33, 0x34]) // "1234"
        let result = EversenseE3.GetVersionExtendedPacket().parseResponse(data: payload.prefix(length))
        #expect(result.extVersion.isEmpty)
    }

    @Test(arguments: [7, 9]) func versionExtendedParsesWellFormedPayload(length: Int) {
        let payload = flashHeader + Data([0x31, 0x32, 0x33, 0x34]) + Data(repeating: 0xFF, count: length - 7)
        let result = EversenseE3.GetVersionExtendedPacket().parseResponse(data: payload)
        #expect(result.extVersion == "1234")
    }

    // MARK: - BasePacket start clamp

    @Test func payloadClampsStartToReceivedLength() {
        // GetSensorIdPacket has start == 3 (flash-register response).
        let sensorId = EversenseE3.GetSensorIdPacket()
        #expect(sensorId.payload(of: Data()).isEmpty)
        #expect(sensorId.payload(of: Data([0x01, 0x02])).isEmpty) // start clamped to count
        #expect(sensorId.payload(of: Data([0x01, 0x02, 0x03, 0x04, 0x05])) == Data([0x04, 0x05]))

        // PingPacket and GetCurrentGlucosePacket have start == 0.
        #expect(EversenseE3.PingPacket().payload(of: Data([0x07, 0x08])) == Data([0x07, 0x08]))
        #expect(EversenseE3.GetCurrentGlucosePacket().payload(of: Data()).isEmpty)
    }

    // MARK: - BinaryOperations timezone encoding

    @Test func timeZoneArrayPacksOffset() {
        #expect(BinaryOperations.timeZoneArray(offsetSeconds: 0) == Data([0x00, 0x00]))
        // +5:30 -> hour 5, minute 30: byte1 = (30 & 7) << 5 = 0xC0,
        // byte2 = (5 << 3) | ((30 & 56) >> 3) = 0x2B.
        #expect(BinaryOperations.timeZoneArray(offsetSeconds: 19_800) == Data([0xC0, 0x2B]))
        // The helper clamps negative components to zero; the sign discarding
        // (existing semantics, #88) happens via abs() in toTimeZoneArray().
        #expect(BinaryOperations.timeZoneArray(offsetSeconds: -19_800) == Data([0x00, 0x00]))
        // +14:00, the largest offset TimeZone(secondsFromGMT:) accepts.
        #expect(BinaryOperations.timeZoneArray(offsetSeconds: 50_400) == Data([0x00, 0x70]))
    }

    @Test func timeZoneArrayClampsOutOfRangeOffsets() {
        // 999,999 s is ~277.8 h; the 5-bit hour field clamps to 31 instead of
        // trapping in the UInt8 narrowing. Minute component: 46.
        let clamped = BinaryOperations.timeZoneArray(offsetSeconds: 999_999)
        // byte1 = (46 & 7) << 5 = 0xC0, byte2 = (31 << 3) | ((46 & 56) >> 3) = 0xFD.
        #expect(clamped == Data([0xC0, 0xFD]))

        // toTimeZoneArray() applies abs() before calling the helper; negative
        // components that reach it directly clamp to zero instead of trapping.
        #expect(BinaryOperations.timeZoneArray(offsetSeconds: -999_999) == Data([0x00, 0x00]))
    }

    @Test func timeZoneArrayUsesCurrentTimezone() {
        let data = BinaryOperations.toTimeZoneArray()
        #expect(data.count == 2)
        #expect(data == BinaryOperations.timeZoneArray(offsetSeconds: abs(TimeZone.current.secondsFromGMT())))
    }

    // MARK: - BinaryOperations date encoding

    private static func date(year: Int, month: Int, day: Int) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        return Calendar.current.date(from: components) ?? Date(timeIntervalSince1970: UNIX_2000)
    }

    @Test func toDateArrayEncodesValidDates() {
        // 2026-03-15: byte1 = (3 << 5) | 15, byte2 = (26 << 1) | 0. Valid
        // dates must encode byte-identically to the pre-clamp implementation.
        #expect(BinaryOperations.toDateArray(date: Self.date(year: 2026, month: 3, day: 15)) == Data([0x6F, 0x34]))
        // Year 2000 is the base of the wire field.
        #expect(BinaryOperations.toDateArray(date: Self.date(year: 2000, month: 1, day: 1)) == Data([0x21, 0x00]))
    }

    @Test func toDateArraySaturatesOutOfRangeYears() {
        // UInt8(year - 2000) trapped for pre-2000 dates; they saturate to 0.
        // 1999-06-15: byte1 = (6 << 5) | 15, byte2 = (0 << 1) | 0.
        #expect(BinaryOperations.toDateArray(date: Self.date(year: 1999, month: 6, day: 15)) == Data([0xCF, 0x00]))

        let distantPast = BinaryOperations.toDateArray(date: .distantPast)
        #expect(distantPast.count == 2)
        #expect((distantPast[1] & 0xFE) == 0) // year bits saturated to 0

        // Far-future dates saturate to year 255 (2255); the 7-bit year field
        // wraps as it always did: (255 << 1) & 0xFF == 254. (NaN does not
        // apply: Calendar components are Int, not Double.)
        let distantFuture = BinaryOperations.toDateArray(date: .distantFuture)
        #expect(distantFuture.count == 2)
        #expect((distantFuture[1] & 0xFE) == 0xFE)

        // Year 2255 is the top of the wire field.
        #expect(BinaryOperations.toDateArray(date: Self.date(year: 2255, month: 1, day: 1)) == Data([0x21, 0xFE]))
    }
}