@testable import EversenseKit
import LoopKit
import Testing

struct PickerGeneratorTests {
    @Test func invalidSettingsReturnNoValues() {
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
        // At "%.1f" 61 and 62 both round to 3.4: the duplicate key is dropped and the original values are kept.
        let values = PickerGenerator.generatePickerValues(
            setting: PickerSettings(min: 60, max: 62, step: 1),
            units: .millimolesPerLiter
        )
        #expect(values == [60, 61])
    }
}