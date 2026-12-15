import Foundation

enum FeatureFlags {
    private static let allowCalibrationsKey = "EVERSENSE_ALLOW_CALIBRATIONS"

    /// Check the main bundle first: a host app may set or override the flag in its own Info.plist.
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
