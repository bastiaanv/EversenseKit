@testable import EversenseKit
import CryptoKit
import Foundation
import Testing

/// Bounds-check suite for the Eversense365 packet parsers (issue #82).
///
/// For every parser: every payload shorter than the smallest well-formed layout
/// must return the parser's failure response instead of trapping, and the
/// well-formed payload must parse correctly. Well-formed payloads are synthetic
/// unless noted; real captured payloads live in `PackageTests`.
struct PacketParserBoundsTests {
    private static let epoch2000 = Date(timeIntervalSince1970: UNIX_2000)

    // MARK: - Auth

    private var authWhoAmIPayload: Data {
        Data([0x0B, 0x01]) + Data(repeating: 0x36, count: 32) + Data(repeating: 0x9A, count: 8) + Data([0x00, 0x00])
    }

    @Test(arguments: 0 ..< 44) func authWhoAmIRejectsTruncatedPayload(length: Int) {
        let data = authWhoAmIPayload.prefix(length)
        let result = Eversense365.AuthWhoAmIPacket(secret: Data()).parseResponse(data: data)
        #expect(result.nonce.isEmpty)
        #expect(result.serialNumber.isEmpty)
        #expect(!result.flags)
    }

    @Test func authWhoAmIParsesWellFormedPayload() {
        let result = Eversense365.AuthWhoAmIPacket(secret: Data()).parseResponse(data: authWhoAmIPayload)
        #expect(result.serialNumber == Data(repeating: 0x36, count: 32))
        #expect(result.nonce == Data(repeating: 0x9A, count: 8))
        #expect(result.flags)
    }

    @Test func authWhoAmIIgnoresOversizedPayload() {
        let result = Eversense365.AuthWhoAmIPacket(secret: Data()).parseResponse(data: authWhoAmIPayload + Data([0xFF]))
        #expect(result.serialNumber == Data(repeating: 0x36, count: 32))
    }

    private var authStartKey: Data {
        Data([0x0B, 0x03]) + Data(repeating: 0xAB, count: 64)
    }

    @Test(arguments: 0 ..< 66) func authStartRejectsTruncatedPayload(length: Int) {
        let data = authStartKey.prefix(length)
        let result = Eversense365.AuthStartPacket(
            clientId: Data(),
            ephemPublicKey: Data(repeating: 0, count: 91),
            salt: Data(),
            digitalSignature: Data()
        ).parseResponse(data: data)
        // Failure path: the raw (too short) payload is returned, never a slice.
        #expect(result.sessionPublicKey == data)
    }

    @Test(arguments: [66, 80]) func authStartParsesWellFormedPayload(length: Int) {
        let data = authStartKey + Data(repeating: 0, count: length - 66)
        let result = Eversense365.AuthStartPacket(
            clientId: Data(),
            ephemPublicKey: Data(repeating: 0, count: 91),
            salt: Data(),
            digitalSignature: Data()
        ).parseResponse(data: data)
        #expect(result.sessionPublicKey == Data(repeating: 0xAB, count: 64))
    }

    // MARK: - Alarms & keep-alive pushes

    private var activeAlarmsPayload: Data {
        Data([0x42, 0x22, 0x01, 0x06, 0x07, 0x0B])
    }

    @Test(arguments: 0 ..< 3) func activeAlarmsRejectsTruncatedPayload(length: Int) {
        let data = activeAlarmsPayload.prefix(length)
        let result = Eversense365.GetActiveAlarmsPacket(currentGlucose: 180).parseResponse(data: data)
        #expect(result.count == 0)
        #expect(result.alarms.isEmpty)
    }

    @Test func activeAlarmsStopsAtTruncatedAlarmRecord() {
        // Count byte claims one alarm but only two of its three bytes are present;
        // this previously trapped on data[offsetStart + 2].
        let result = Eversense365.GetActiveAlarmsPacket(currentGlucose: 180)
            .parseResponse(data: Data([0x42, 0x22, 0x01, 0x06, 0x07]))
        #expect(result.alarms.isEmpty)

        // Count byte over-promises: the partial alarm list is returned.
        let partial = Eversense365.GetActiveAlarmsPacket(currentGlucose: 180)
            .parseResponse(data: Data([0x42, 0x22, 0x02, 0x06, 0x07, 0x0B]))
        #expect(partial.count == 2)
        #expect(partial.alarms.count == 1)
    }

    @Test func activeAlarmsParsesWellFormedPayload() {
        let result = Eversense365.GetActiveAlarmsPacket(currentGlucose: 180).parseResponse(data: activeAlarmsPayload)
        #expect(result.count == 1)
        #expect(result.alarms.count == 1)
        #expect(result.alarms.first?.priority == 0x0B)
    }

    private var pushAlarmPayload: Data {
        Data(hexString: "44034700006d23c600000068006a000100e8086a000300000000c0") ?? Data()
    }

    @Test(arguments: 0 ..< 12) func pushAlarmRejectsTruncatedPayload(length: Int) {
        let data = pushAlarmPayload.prefix(length)
        let result = Eversense365.PushAlarmWithDataPacket(currentGlucose: 180).parseResponse(data: data)
        // Existing failure path: unknown alarm, which callers drop.
        #expect(result.alarm.code == .unknown)
        #expect(result.alarmRaw == 0)
    }

    @Test func pushAlarmParsesWellFormedPayload() {
        let result = Eversense365.PushAlarmWithDataPacket(currentGlucose: 180).parseResponse(data: pushAlarmPayload)
        #expect(result.alarmRaw == 0x47)
    }

    private var keepAlivePayload: Data {
        // 10 filler bytes, battery level, then a unix2000 datetime of 60s (raw 61440).
        Data(repeating: 0, count: 10) + Data([0x58]) + Data([0x00, 0xF0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
    }

    @Test(arguments: 0 ..< 19) func keepAliveRejectsTruncatedPayload(length: Int) {
        let data = keepAlivePayload.prefix(length)
        let result = Eversense365.PushKeepAlivePacket().parseResponse(data: data)
        #expect(result.batteryLevel == 0)
        #expect(result.mostRecenteGlucoseDatetime == .distantPast)
    }

    @Test func keepAliveParsesWellFormedPayload() {
        let result = Eversense365.PushKeepAlivePacket().parseResponse(data: keepAlivePayload)
        #expect(result.batteryLevel == 0x58)
        #expect(result.mostRecenteGlucoseDatetime == Self.epoch2000.addingTimeInterval(60))
    }

    // MARK: - Log value parsers

    private var glucoseLogHeader: Data {
        Data([0x62, 0x3A, 0x00, 0x00, 0x00, 0x00, Eversense365.LogTypes.Glucose.rawValue])
    }

    private var glucoseLogRecord: Data {
        // 193-byte record: glucose (100 mg/dl) at offset sensorIdLength + 12, trend at + 18.
        var record = Data(repeating: 0, count: 193)
        record[22] = 0x64
        record[23] = 0x00
        record[28] = 0x04
        return record
    }

    @Test(arguments: 0 ..< 200) func glucoseLogRejectsTruncatedPayload(length: Int) {
        Eversense365.sensorIdLength = 0x0A
        let data = (glucoseLogHeader + glucoseLogRecord).prefix(length)
        let result = Eversense365.GetGlucoseLogValuesPacket(from: 0, to: 1).parseResponse(data: data)
        #expect(result.count == 0)
        #expect(result.glucoseHistory.isEmpty)
    }

    @Test func glucoseLogParsesWellFormedPayload() {
        Eversense365.sensorIdLength = 0x0A
        let result = Eversense365.GetGlucoseLogValuesPacket(from: 0, to: 1)
            .parseResponse(data: glucoseLogHeader + glucoseLogRecord)
        #expect(result.count == 1)
        #expect(result.glucoseHistory.first?.valueInMgDl == 100)
        #expect(result.glucoseHistory.first?.trend == .flat)
        #expect(result.glucoseHistory.first?.datetime == Self.epoch2000)
    }

    private var alertsLogPayload: Data {
        // Header + two 60-byte records (the parser uses a strict `<` loop, so two
        // records are needed to yield one alert).
        var payload = Data([0x62, 0x3A, 0x00, 0x00, 0x00, 0x00, Eversense365.LogTypes.Alerts.rawValue])
        payload.append(Data(repeating: 0, count: 60))
        payload[7 + 12] = 0x06
        payload.append(Data(repeating: 0, count: 60))
        return payload
    }

    @Test(arguments: 0 ..< 127) func alertsLogRejectsTruncatedPayload(length: Int) {
        let data = alertsLogPayload.prefix(length)
        let result = Eversense365.GetAlertLogPacket(from: 0, to: 1).parseResponse(data: data)
        if length < 7 {
            #expect(result.count == 0)
            #expect(result.alertHistory.isEmpty)
        } else {
            #expect(result.count <= 1)
        }
    }

    @Test func alertsLogParsesWellFormedPayload() {
        let result = Eversense365.GetAlertLogPacket(from: 0, to: 1).parseResponse(data: alertsLogPayload)
        #expect(result.count == 1)
        #expect(result.alertHistory.first?.datetime == Self.epoch2000)
    }

    private var calibrationLogPayload: Data {
        // Header + two 56-byte records; glucose (100 mg/dl) at offset 46, flag at 48.
        var payload = Data([0x62, 0x3A, 0x00, 0x00, 0x00, 0x00, Eversense365.LogTypes.Calibrations.rawValue])
        var record = Data(repeating: 0, count: 56)
        record[46] = 0x64
        record[47] = 0x00
        record[48] = 0x01
        payload.append(record)
        payload.append(Data(repeating: 0, count: 56))
        return payload
    }

    @Test(arguments: 0 ..< 119) func calibrationLogRejectsTruncatedPayload(length: Int) {
        let data = calibrationLogPayload.prefix(length)
        let result = Eversense365.GetCalibrationLogPacket(from: 0, to: 1).parseResponse(data: data)
        if length < 7 {
            #expect(result.count == 0)
            #expect(result.calibrationHistory.isEmpty)
        } else {
            #expect(result.count <= 1)
        }
    }

    @Test func calibrationLogParsesWellFormedPayload() {
        let result = Eversense365.GetCalibrationLogPacket(from: 0, to: 1).parseResponse(data: calibrationLogPayload)
        #expect(result.count == 1)
        #expect(result.calibrationHistory.first?.glucoseInMgDl == 100)
        #expect(result.calibrationHistory.first?.flag == .ACTUALLY_USED_FOR_CALIBRATION)
    }

    // MARK: - Read responses

    private var calibrationInfoPayload: Data {
        Data(hexString: "421d03005eb38e50c30000000104000000000000ac4bb32bc30000006d0118009b265db3a42bc3000000")
            ?? Data()
    }

    @Test(arguments: 0 ..< 42) func calibrationInfoRejectsTruncatedPayload(length: Int) {
        let data = calibrationInfoPayload.prefix(length)
        let result = Eversense365.GetCalibrationInfoPacket().parseResponse(data: data)
        #expect(result.currentPhase == .UNKNOWN)
        #expect(result.countCalibrations == 0)
    }

    @Test func calibrationInfoParsesWellFormedPayload() {
        let result = Eversense365.GetCalibrationInfoPacket().parseResponse(data: calibrationInfoPayload)
        #expect(result.currentPhase == .DAILY_CALIBRATION)
    }

    private var sensorInformationPayload: Data {
        // 175 bytes is the smallest layout for a sensor ID length of 10
        // (155 + 2 * 10); the length byte lives at offset 103.
        var payload = Data(repeating: 0, count: 175)
        payload[103] = 0x0A
        return payload
    }

    @Test(arguments: 0 ..< 175) func sensorInformationRejectsTruncatedPayload(length: Int) {
        let data = sensorInformationPayload.prefix(length)
        let result = Eversense365.GetSensorInformationPacket().parseResponse(data: data)
        #expect(result.sensorIdLength == 0)
        #expect(result.serialNumber.isEmpty)
        #expect(result.communicationProtocolVersion == 0)
    }

    @Test func sensorInformationParsesWellFormedPayload() {
        let result = Eversense365.GetSensorInformationPacket().parseResponse(data: sensorInformationPayload)
        #expect(result.sensorIdLength == 0x0A)

        // A device-reported sensor ID length that the payload cannot cover must
        // fail instead of indexing out of bounds.
        var oversizedIdLen = Data(repeating: 0, count: 175)
        oversizedIdLen[103] = 0xFF
        let failed = Eversense365.GetSensorInformationPacket().parseResponse(data: oversizedIdLen)
        #expect(failed.sensorIdLength == 0)
    }

    private var glucoseDataPayload: Data {
        // 193 bytes: sensor ID length 10, glucose (100 mg/dl) at offset 30, trend at 174.
        var payload = Data(repeating: 0, count: 193)
        payload[11] = 0x0A
        payload[30] = 0x64
        payload[31] = 0x00
        payload[174] = 0x04
        return payload
    }

    @Test(arguments: 0 ..< 193) func glucoseDataRejectsTruncatedPayload(length: Int) {
        let data = glucoseDataPayload.prefix(length)
        let result = Eversense365.GetGlucoseDataPacket().parseResponse(data: data)
        // 0xFFFF is rejected by the caller's sanity check, never read as glucose.
        #expect(result.glucoseInMgDl == 0xFFFF)
        #expect(result.raw.isEmpty)
        #expect(result.sensorId.isEmpty)
    }

    @Test(arguments: [193, 210]) func glucoseDataParsesWellFormedPayload(length: Int) {
        let data = glucoseDataPayload + Data(repeating: 0, count: length - 193)
        let result = Eversense365.GetGlucoseDataPacket().parseResponse(data: data)
        #expect(result.glucoseInMgDl == 100)
        #expect(result.trend == .flat)
        #expect(result.sensorId.count == 10)
    }

    private var logRangePayload: Data {
        Data([0x42, 0x38, 0x06, 0x01, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00])
    }

    @Test(arguments: 0 ..< 11) func logRangeRejectsTruncatedPayload(length: Int) {
        let data = logRangePayload.prefix(length)
        let result = Eversense365.GetLogRangePacket(communicationVersion: 1.06, logType: .Glucose)
            .parseResponse(data: data)
        #expect(result.rangeFrom == 0)
        #expect(result.rangeTo == 0)
    }

    @Test(arguments: [11, 13]) func logRangeParsesWellFormedPayload(length: Int) {
        let data = logRangePayload + Data(repeating: 0, count: length - 11)
        let result = Eversense365.GetLogRangePacket(communicationVersion: 1.06, logType: .Glucose)
            .parseResponse(data: data)
        #expect(result.rangeFrom == 1)
        #expect(result.rangeTo == 2)
    }

    private var patientSettingsPayload: Data {
        var payload = Data(repeating: 0, count: 66)
        payload[45] = 0x2C // disconnect timeout: 300 s
        payload[46] = 0x01
        payload[59] = 0x01 // high glucose alarm enabled
        payload[60] = 0xFA // high threshold: 250 mg/dl
        payload[61] = 0x00
        payload[63] = 0x41 // low threshold: 65 mg/dl
        payload[64] = 0x00
        payload[65] = 0x0F // repeat low interval: 15 min
        return payload
    }

    @Test(arguments: 0 ..< 66) func patientSettingsRejectsTruncatedPayload(length: Int) {
        let data = patientSettingsPayload.prefix(length)
        let result = Eversense365.GetPatientSettingsPacket().parseResponse(data: data)
        #expect(!result.highGlucoseEnabled)
        #expect(result.disconnectTimeout == .seconds(0))
        #expect(result.highGlucoseAlarmInMgDl == 0)
    }

    @Test(arguments: [66, 70]) func patientSettingsParsesWellFormedPayload(length: Int) {
        let data = patientSettingsPayload + Data(repeating: 0, count: length - 66)
        let result = Eversense365.GetPatientSettingsPacket().parseResponse(data: data)
        #expect(result.disconnectTimeout == .seconds(300))
        #expect(result.highGlucoseEnabled)
        #expect(result.highGlucoseAlarmInMgDl == 250)
        #expect(result.lowGlucoseAlarmInMgDl == 65)
        #expect(result.repeatLowTimeout == .minutes(15))
    }

    private func signalStrengthPayload(couplingBits: UInt32 = 0x3F00_0000) -> Data {
        // 0x3F000000 is Float 0.5 -> strength 50.
        var payload = Data([0x42, 0x1B, 0x01, 0x0A])
        payload.append(Data(repeating: 0, count: 10)) // sensor ID
        payload.append(Data(repeating: 0, count: 8)) // timestamp
        payload.append(Data(repeating: 0, count: 2)) // signal strength
        payload.append(withUnsafeBytes(of: couplingBits.littleEndian) { Data($0) }) // signal coupling
        payload.append(0x03) // placement
        return payload
    }

    @Test(arguments: 0 ..< 28) func signalStrengthRejectsTruncatedPayload(length: Int) {
        let data = signalStrengthPayload().prefix(length)
        let result = Eversense365.GetSignalStrenghtPacket().parseResponse(data: data)
        #expect(result.rawValue == 0)
        #expect(result.signalStrength == .NoSignal)
    }

    @Test(arguments: [28, 29]) func signalStrengthParsesWellFormedPayload(length: Int) {
        let data = signalStrengthPayload()
        let result = Eversense365.GetSignalStrenghtPacket().parseResponse(data: data.prefix(length))
        #expect(result.rawValue == 50)
        #expect(result.signalStrength == .Good)
    }

    @Test func signalStrengthRejectsOversizedSensorIdLength() {
        var payload = Data([0x42, 0x1B, 0x01, 0xFF])
        payload.append(Data(repeating: 0, count: 24))
        let result = Eversense365.GetSignalStrenghtPacket().parseResponse(data: payload)
        #expect(result.rawValue == 0)
        #expect(result.signalStrength == .NoSignal)
    }

    @Test func signalStrengthClampsGarbageCouplingBitPatterns() {
        // Infinity, NaN and the largest finite float all previously risked trapping
        // in the Float -> Int -> UInt16 conversions.
        let inf = Eversense365.GetSignalStrenghtPacket()
            .parseResponse(data: signalStrengthPayload(couplingBits: 0x7F80_0000))
        #expect(inf.rawValue == 0)
        #expect(inf.signalStrength == .NoSignal)

        let nan = Eversense365.GetSignalStrenghtPacket()
            .parseResponse(data: signalStrengthPayload(couplingBits: 0x7FC0_0000))
        #expect(nan.rawValue == 0)
        #expect(nan.signalStrength == .NoSignal)

        let maxFloat = Eversense365.GetSignalStrenghtPacket()
            .parseResponse(data: signalStrengthPayload(couplingBits: 0x7F7F_FFFF))
        #expect(maxFloat.rawValue == 65535)
        #expect(maxFloat.signalStrength == .Excellent)
    }

    // MARK: - Set packet conversions (#83 items)

    @Test(arguments: [TimeInterval(300), TimeInterval(0), TimeInterval(-1), TimeInterval(70_000), .nan])
    func setBleDisconnectClampsInterval(interval: TimeInterval) {
        let data = Eversense365.SetBleDisconnectPacket(interval: interval).getRequestData()
        #expect(data.count == 4)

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

        let encoded = UInt16(data[2]) | (UInt16(data[3]) << 8)
        #expect(encoded == expected)
    }

    @Test(arguments: [TimeInterval(minutes: 20), TimeInterval(minutes: 300), TimeInterval(minutes: -5), .nan])
    func setPredictionIntervalsClampMinutes(time: TimeInterval) {
        let high = Eversense365.SetPredictionHighIntervalPacket(time: time)
        let low = Eversense365.SetPredictionLowIntervalPacket(time: time)

        let expected: UInt8
        let minutes = time.minutes
        if minutes.isFinite {
            expected = UInt8(min(max(minutes, 0), 255))
        } else {
            expected = 0
        }

        #expect(high.value == expected)
        #expect(low.value == expected)
    }

    @Test(arguments: [TimeInterval(minutes: 20), TimeInterval(minutes: 300), TimeInterval(minutes: -5), .nan])
    func setRepeatGlucoseIntervalsClampMinutes(interval: TimeInterval) {
        let minutes = interval.minutes
        let expected: UInt8 = minutes.isFinite ? UInt8(min(max(minutes, 0), 255)) : 0

        let high = Eversense365.SetRepeatHighGlucosePacket(interval: interval).getRequestData()
        let low = Eversense365.SetRepeatLowGlucosePacket(interval: interval).getRequestData()
        #expect(high.count == 3)
        #expect(low.count == 3)
        #expect(high[2] == expected)
        #expect(low[2] == expected)
    }

    @Test func setAppVersionTruncatesOverlongVersion() {
        let data = Eversense365.SetAppVersionPacket(appVersion: String(repeating: "A", count: 30)).getRequestData()
        #expect(data.count == 18)
        #expect(data[0] == Eversense365.PacketIds.WriteCommandId.rawValue)
        #expect(data[1] == Eversense365.WriteIds.AppVersion.rawValue)
        #expect(data.subdata(in: 2 ..< 18) == Data(repeating: UInt8(UnicodeScalar("A").value), count: 16))
    }

    @Test func setAppVersionPadsShortVersion() {
        let data = Eversense365.SetAppVersionPacket(appVersion: "1.2.3").getRequestData()
        #expect(data.count == 18)
        #expect(data.subdata(in: 2 ..< 7) == Data("1.2.3".utf8))
        #expect(data.subdata(in: 7 ..< 18) == Data(repeating: 0, count: 11))
    }

    // MARK: - BasePacket checksum

    @Test(arguments: [Data(), Data([129]), Data([129, 0xFF])]) func checksumRejectsTinyPackets(data: Data) {
        // A checksummed packet needs a payload byte beyond the trailing checksum;
        // two-byte packets must never verify.
        #expect(!EversenseE3.PingPacket().checkPacket(data: data, doChecksum: true))
    }

    @Test func checksumAcceptsMinimalChecksummedPacket() {
        var packet = Data([EversenseE3.PacketIds.pingResponseId.rawValue, 0x07])
        packet.append(BinaryOperations.dataFrom16Bits(value: BinaryOperations.generateChecksumCRC16(data: packet)))
        #expect(EversenseE3.PingPacket().checkPacket(data: packet, doChecksum: true))
    }

    @Test func checksumIsOptional() {
        // doChecksum: false keeps the historical two-byte minimum (365 path).
        #expect(EversenseE3.PingPacket().checkPacket(data: Data([129, 0x01]), doChecksum: false))
        #expect(Eversense365.GetActiveAlarmsPacket(currentGlucose: 0).checkPacket(data: Data([0x42, 0x22]), doChecksum: false))
    }

    // MARK: - CommandOperations short-data guards

    @Test func writeFlashRegisterRejectsShortPayloads() {
        #expect(CommandOperations.writeFourByteSerialFlashRegister(memoryAddress: .batteryPercentage, data: Data([1, 2, 3])).isEmpty)
        #expect(CommandOperations.writeTwoByteSerialFlashRegister(memoryAddress: .batteryPercentage, data: Data([1])).isEmpty)
        #expect(CommandOperations.writeSingleByteSerialFlashRegister(memoryAddress: .batteryPercentage, data: Data()).isEmpty)
    }

    @Test func writeFlashRegisterBuildsPacketsForFullPayloads() {
        let four = CommandOperations.writeFourByteSerialFlashRegister(
            memoryAddress: .batteryPercentage,
            data: Data([0x01, 0x02, 0x03, 0x04])
        )
        #expect(four.count == 10)
        #expect(four[0] == 0x2F)
        #expect(four.subdata(in: 4 ..< 8) == Data([0x01, 0x02, 0x03, 0x04]))

        let two = CommandOperations.writeTwoByteSerialFlashRegister(memoryAddress: .batteryPercentage, data: Data([0x01, 0x02]))
        #expect(two.count == 8)
        #expect(two[0] == 0x2D)

        let one = CommandOperations.writeSingleByteSerialFlashRegister(memoryAddress: .batteryPercentage, data: Data([0x01]))
        #expect(one.count == 7)
        #expect(one[0] == 0x2B)
    }

    // MARK: - CryptoUtil slice guard

    @Test func decryptPublicKeyRejectsShortDecryptedPayload() throws {
        // Encrypt 16 bytes with the fleet-key constants so decryption succeeds but
        // yields fewer bytes than a P256 public key requires.
        let key = SymmetricKey(data: Array("XdHC2ni9oKcd1D5f".utf8))
        let iv = Data(Array("9u4CzyxzQ4884yZL".utf8))
        let encrypted = try AES.CBC.encrypt(key: key, data: Data(repeating: 0x41, count: 16), iv: iv)

        #expect(CryptoUtil().decryptPublicKey(fleetKey: encrypted.base64EncodedString()) == nil)
        #expect(CryptoUtil().decryptPublicKey(fleetKey: "not-base64!!") == nil)
    }
}