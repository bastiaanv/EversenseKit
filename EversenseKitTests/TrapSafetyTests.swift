@testable import EversenseKit
import Foundation
import Testing

struct TrapSafetyTests {
    // MARK: - Data hex parsing

    // Inputs that previously trapped (empty input divided by zero bytes, invalid
    // nibbles were silently dropped) or produced truncated data.
    @Test(arguments: ["", "abc", "z", "zz", "zzzz", "4z01", "0x1f", " 1", "+5", "-1"])
    func hexStringRejectsInvalidInput(input: String) {
        #expect(Data(hexString: input) == nil)
    }

    @Test func hexStringRoundTrip() {
        let bytes = Data([0xDE, 0xAD, 0xBE, 0xEF])
        #expect(Data(hexString: "deadbeef") == bytes)
        #expect(Data(hexString: "DEADBEEF") == bytes)
        #expect(bytes.hexString() == "deadbeef")
    }

    // MARK: - Data integer conversions

    @Test func integerConversionsRoundTrip() {
        let data = Data([0x78, 0x56, 0x34, 0x12])
        #expect(data.toUInt64() == 0x12345678)
        #expect(data.toInt64() == 0x12345678)
    }

    @Test func integerConversionsHandleEmptyAndOversizedInput() {
        #expect(Data().toUInt64() == 0)
        #expect(Data().toInt64() == 0)

        // Previously trapped via preconditionFailure for > 8 bytes.
        let oversized = Data(repeating: 0xFF, count: 9)
        #expect(oversized.toUInt64() == nil)
        #expect(oversized.toInt64() == nil)
    }

    @Test func toDataRejectsInvalidLength() {
        // Negative counts trapped in Data(count:); lengths > 8 cannot be
        // represented and would trap on the shift. Both now yield empty data.
        for length in [-1, -100, 9, 100, Int.max] {
            #expect(UInt64(0x0102).toData(length: length).isEmpty)
            #expect(Int64(0x0102).toData(length: length).isEmpty)
        }
    }

    @Test(arguments: [0, 1, 2, 4, 8])
    func toDataAcceptsValidLengths(length: Int) {
        #expect(UInt64(0x0102).toData(length: length).count == length)
        #expect(Int64(0x0102).toData(length: length).count == length)
    }

    @Test func toDataProducesLittleEndianBytes() {
        #expect(UInt64(0x0102).toData(length: 2) == Data([0x02, 0x01]))
        #expect(Int64(-1).toData(length: 8) == Data(repeating: 0xFF, count: 8))
    }

    // MARK: - Date

    @Test func nowWithTimezoneReturnsCurrentDate() {
        let date = Date.nowWithTimezone()
        #expect(date != nil)

        if let date {
            #expect(abs(date.timeIntervalSince1970 - Date.now.timeIntervalSince1970) < 5)
        }
    }

    @Test func fromComponentsRejectsImpossibleComponents() {
        // Calendar.date(from:) returns nil for out-of-range components
        // (verified for year == Int.min); this must not force-unwrap.
        let date = Date.fromComponents(
            date: DateComponents(year: Int.min, month: 1, day: 1),
            time: DateComponents()
        )

        #expect(date == Date(timeIntervalSince1970: UNIX_2000))
    }

    @Test func fromComponentsNormalizesOutOfRangeDayComponents() {
        // Feb 30 is normalized by Calendar instead of trapping.
        let date = Date.fromComponents(
            date: DateComponents(year: 2026, month: 2, day: 30),
            time: DateComponents(hour: 12)
        )

        #expect(date != Date(timeIntervalSince1970: UNIX_2000))
    }

    @Test func fromUnix2000HandlesInvalidData() {
        // > 8 byte input previously trapped inside toInt64().
        #expect(Date.fromUnix2000(data: Data(repeating: 0, count: 9)) == Date(timeIntervalSince1970: UNIX_2000))
        #expect(Date.fromUnix2000(data: Data()) == Date(timeIntervalSince1970: UNIX_2000))
    }

    @Test func unix2000RoundTrip() {
        let now = Date.now
        let decoded = Date.fromUnix2000(data: now.toUnix2000())
        #expect(abs(decoded.timeIntervalSince1970 - now.timeIntervalSince1970) < 2)
    }

    // MARK: - TimeInterval

    @Test func toNanosecondsConvertsValidValues() {
        #expect(TimeInterval(1).toNanoseconds() == 1_000_000_000)
        #expect(TimeInterval(0).toNanoseconds() == 0)
        #expect(TimeInterval(-1).toNanoseconds() == -1_000_000_000)
        #expect(TimeInterval(0.5).toNanoseconds() == 500_000_000)
    }

    @Test func toNanosecondsRejectsNonFiniteAndExtremeValues() {
        // Int64(Double) traps on non-finite or out-of-range input.
        #expect(TimeInterval.nan.toNanoseconds() == nil)
        #expect(TimeInterval.infinity.toNanoseconds() == nil)
        #expect((-TimeInterval.infinity).toNanoseconds() == nil)
        #expect(TimeInterval(1e15).toNanoseconds() == nil) // 1e24 ns exceeds Int64.max
        #expect(TimeInterval(-1e15).toNanoseconds() == nil)
    }

    // MARK: - RangeCalculator

    @Test func glucoseRangeClampsClockSkew() {
        // Transmitter clock one hour in the future: negative timeDiff must
        // clamp to zero pages instead of trapping.
        let future = Date.now.addingTimeInterval(3600)
        let result = RangeCalculator.calculateGlucoseRange(rangeFrom: 0, rangeTo: 100, lastGlucoseTimestamp: future)

        #expect(result.from == 100)
        #expect(result.to == 100)
    }

    @Test func glucoseRangeHandlesNonFiniteTimestamp() {
        // Date can hold NaN; the old UInt32(NaN) conversion trapped.
        let invalid = Date(timeIntervalSince1970: .nan)
        let result = RangeCalculator.calculateGlucoseRange(rangeFrom: 0, rangeTo: 100, lastGlucoseTimestamp: invalid)

        #expect(result.from == 80) // clamped to the 20-page maximum
        #expect(result.to == 100)
    }

    @Test func glucoseRangeNormalCase() {
        // ~27 hours in the past exceeds the 20-page maximum fetch.
        let past = Date.now.addingTimeInterval(-100_000)
        let result = RangeCalculator.calculateGlucoseRange(rangeFrom: 0, rangeTo: 100, lastGlucoseTimestamp: past)

        #expect(result.from == 80)
        #expect(result.to == 100)
    }

    @Test func calculateRangeGuardsInvertedRange() {
        // rangeTo < rangeFrom previously underflowed.
        let result = RangeCalculator.calculateRange(rangeFrom: 10, rangeTo: 5)

        #expect(result.from == 10)
        #expect(result.to == 5)
    }

    @Test func calculateRangeNormalCase() {
        let result = RangeCalculator.calculateRange(rangeFrom: 0, rangeTo: 100)

        #expect(result.from == 80)
        #expect(result.to == 100)
    }

    @Test func calculateRangeWithLastRecordGuardsInvertedRange() {
        let result = RangeCalculator.calculateRange(lastRecord: 50, rangeFrom: 10, rangeTo: 5)

        #expect(result?.from == 50)
        #expect(result?.to == 5)
    }

    @Test func calculateRangeWithLastRecordUpToDate() {
        #expect(RangeCalculator.calculateRange(lastRecord: 100, rangeFrom: 0, rangeTo: 100) == nil)
    }

    // MARK: - EncodingOperations

    @Test func encodeRejectsInvalidChunkSize() throws {
        // chunkSize <= 2 leaves zero or a negative payload size, which used to
        // divide by zero.
        let data = Data(repeating: 0xA5, count: 10)

        for chunkSize in [2, 1, 0, -5] {
            do {
                _ = try EncodingOperations.encode(data: data, chunkSize: chunkSize)
                Issue.record("encode(chunkSize: \(chunkSize)) should throw")
            } catch let error as EncodingOperationsError {
                #expect(error == .invalidChunkSize(chunkSize))
            }
        }
    }

    @Test func encodeChunksValidData() throws {
        let data = Data((0 ..< 10).map { UInt8($0) })
        let encoded = try EncodingOperations.encode(data: data, chunkSize: 20)

        // Single chunk: 3-byte header [1, totalChunks, 1] + payload
        #expect(encoded.count == 13)
        #expect(encoded.prefix(3) == Data([1, 1, 1]))
        #expect(encoded.suffix(10) == data)
    }

    @Test func splitRejectsInvalidChunkSize() {
        let data = Data((0 ..< 10).map { UInt8($0) })

        #expect(EncodingOperations.split(data: data, chunkSize: 0).isEmpty)
        #expect(EncodingOperations.split(data: data, chunkSize: -3).isEmpty)
        #expect(EncodingOperations.split(data: Data(), chunkSize: 20).isEmpty)
    }

    @Test func splitProducesChunks() {
        let data = Data((0 ..< 10).map { UInt8($0) })
        let chunks = EncodingOperations.split(data: data, chunkSize: 4)

        #expect(chunks.count == 3)
        #expect(chunks[0].count == 4)
        #expect(chunks[1].count == 4)
        #expect(chunks[2].count == 2)
    }

    // MARK: - Secure random

    @Test func randomSecureProducesRequestedLength() throws {
        let first = try Data.randomSecure(length: 8)
        let second = try Data.randomSecure(length: 8)

        #expect(first.count == 8)
        #expect(second.count == 8)
        #expect(first != second)
    }

    @Test func randomSecureHandlesEdgeLengths() throws {
        // Previously trapped: SecRandomCopyBytes failure hit fatalError() and
        // the empty-Data case force-unwrapped baseAddress.
        let zero = try Data.randomSecure(length: 0)
        let negative = try Data.randomSecure(length: -1)

        #expect(zero.isEmpty)
        #expect(negative.isEmpty)

        let bytes = try SecRandomNumberGenerator.randomBytes(count: 32)
        #expect(bytes.count == 32)
    }
}