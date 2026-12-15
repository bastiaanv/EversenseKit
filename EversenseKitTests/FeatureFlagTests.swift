@testable import EversenseKit
import Foundation
import Testing

struct FeatureFlagTests {
    @Test func resolvesFromFirstBundleContainingTheKey() throws {
        let withKey = try makeFakeBundle(allowCalibrations: true)
        let withoutKey = try makeFakeBundle(allowCalibrations: nil)

        // Found in the bundle that carries the key.
        #expect(FeatureFlags.resolveAllowCalibrations(in: [withKey]))
        #expect(!FeatureFlags.resolveAllowCalibrations(in: [withoutKey]))

        // Falls through to a later bundle (e.g. the framework) when an earlier
        // one (e.g. the host app) does not set the flag.
        #expect(FeatureFlags.resolveAllowCalibrations(in: [withoutKey, withKey]))
        #expect(!FeatureFlags.resolveAllowCalibrations(in: []))
    }

    @Test func checksBothMainAndFrameworkBundles() {
        let paths = Set(FeatureFlags.bundles.map(\.bundlePath))

        #expect(paths.contains(Bundle.main.bundlePath))
        #expect(paths.contains(Bundle(for: EversenseCGMManager.self).bundlePath))
    }

    private func makeFakeBundle(allowCalibrations: Bool?) throws -> Bundle {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var info: [String: Any] = ["CFBundleIdentifier": "com.test.\(UUID().uuidString)"]

        if let allowCalibrations {
            info["EVERSENSE_ALLOW_CALIBRATIONS"] = allowCalibrations
        }

        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: directory.appendingPathComponent("Info.plist"))

        return try #require(Bundle(path: directory.path))
    }
}
