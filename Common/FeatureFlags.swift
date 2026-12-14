import Foundation

enum FeatureFlags {
    private static let allowCalibrationsKey = "EVERSENSE_ALLOW_CALIBRATIONS"

    /// The flag ships in the framework's Info.plist, but a host app may set (or
    /// override) it in its own; check the main bundle first, then the framework.
    static var bundles: [Bundle] {
        [Bundle.main, Bundle(for: EversenseCGMManager.self)]
    }

    public static let ALLOW_CALIBRATION = resolveAllowCalibrations(in: bundles)

    static func resolveAllowCalibrations(in bundles: [Bundle]) -> Bool {
        for bundle in bundles {
            if let value = bundle.object(forInfoDictionaryKey: allowCalibrationsKey) as? Bool {
                return value
            }
        }

        return false
    }
}
