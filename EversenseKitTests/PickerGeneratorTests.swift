@testable import EversenseKit
import LoopKit
import Testing

struct PickerGeneratorTests {
    @Test func invalidSettingsReturnNoValues() {
        // step <= 0 used to loop forever; max < min must stay empty.
        #expect(PickerGenerator.generatePickerValues(
            setting: PickerSettings(min: 0, max: 1, step: 0),
            units: .milligramsPerDeciliter
        ).isEmpty)
        #expect(PickerGenerator.generatePickerValues(
            setting: PickerSettings(min: 0, max: 1, step: -0.1),
            units: .milligramsPerDeciliter
        ).isEmpty)
        #expect(PickerGenerator.generatePickerValues(
            setting: PickerSettings(min: 5, max: 1, step: 0.1),
            units: .milligramsPerDeciliter
        ).isEmpty)
    }

    @Test func valuesSpanInclusiveRangeWithoutDrift() {
        // 0 ... 1 in 0.1 steps: accumulated addition drifted and dropped the
        // final value; index-based generation keeps all 11.
        let values = PickerGenerator.generatePickerValues(
            setting: PickerSettings(min: 0, max: 1, step: 0.1),
            units: .milligramsPerDeciliter
        )
        #expect(values.count == 11)
        #expect(values.first == 0)
        #expect(values.last == 1)
    }

    @Test func fractionalEndpointsAreExact() {
        let values = PickerGenerator.generatePickerValues(
            setting: PickerSettings(min: 1.5, max: 5, step: 0.1),
            units: .milligramsPerDeciliter
        )
        #expect(values.count == 36)
        #expect(values.first == 1.5)
        #expect(values.last == 5)
    }

    @Test func singleValueRange() {
        #expect(PickerGenerator.generatePickerValues(
            setting: PickerSettings(min: 100, max: 100, step: 1),
            units: .milligramsPerDeciliter
        ) == [100])
    }

    @Test func mgdlValuesAreReturnedUnchanged() {
        #expect(PickerGenerator.generatePickerValues(
            setting: PickerSettings(min: 60, max: 62, step: 1),
            units: .milligramsPerDeciliter
        ) == [60, 61, 62])
    }

    @Test func mmolValuesDeduplicateByRoundedFormat() {
        // 60 -> 3.3, 61 -> 3.4, 62 -> 3.4 mmol/L at "%.1f": the duplicate
        // key is dropped and the original values are kept.
        let values = PickerGenerator.generatePickerValues(
            setting: PickerSettings(min: 60, max: 62, step: 1),
            units: .millimolesPerLiter
        )
        #expect(values == [60, 61])
    }
}