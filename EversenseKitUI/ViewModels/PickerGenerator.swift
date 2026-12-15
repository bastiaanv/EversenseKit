import LoopKit

struct PickerSettings {
    let min: Double
    let max: Double
    let step: Double
}

enum PickerGenerator {
    static func generatePickerValues(setting: PickerSettings, units: LoopUnit, roundedFormat: String = "%.1f") -> [Double] {
        // Index-based: repeated += accumulates float drift; step <= 0 never terminates.
        guard setting.step > 0, setting.max >= setting.min else {
            return []
        }

        let count = Int(((setting.max - setting.min) / setting.step).rounded()) + 1
        var values: [Double] = []

        for index in 0..<count {
            values.append(setting.min + Double(index) * setting.step)
        }

        // Glucose values are stored as mg/dl values, so Integers.
        // Filter out duplicate values when rounded to 1 decimal place.
        if units == .millimolesPerLiter {
            // Use a Set to track unique values rounded to 1 decimal
            var uniqueRoundedValues = Set<String>()
            values = values.filter { value in
                let mmollValue = LoopQuantity(unit: .milligramsPerDeciliter, doubleValue: value)
                let roundedValue = String(format: roundedFormat, mmollValue.doubleValue(for: .millimolesPerLiter))
                return uniqueRoundedValues.insert(roundedValue).inserted
            }
        }

        return values
    }
}
