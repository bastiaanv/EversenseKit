import HealthKit
import LoopKit
import LoopKitUI
import SwiftUI

class CalibrationViewModel: ObservableObject {
    @Published var glucose: UInt16
    @Published var time = Date.now
    @Published var isLoading = false
    @Published var error = ""

    let allowedGlucoseValuesMgDl = Array(UInt16(60) ... UInt16(400))
    let allowedGlucoseValuesMmolL = Array(UInt16(33) ... UInt16(220))

    private let logger = EversenseLogger(category: "CalibrationViewModel")
    private let cgmManager: EversenseCGMManager
    private let done: () -> Void
    private let displayGlucosePreference: DisplayGlucosePreference
    public let allowCalibrations = FeatureFlags.ALLOW_CALIBRATION
    init(cgmManager: EversenseCGMManager, _ displayGlucosePreference: DisplayGlucosePreference, _ done: @escaping () -> Void) {
        self.cgmManager = cgmManager
        self.displayGlucosePreference = displayGlucosePreference
        self.done = done
        glucose = displayGlucosePreference.unit == .milligramsPerDeciliter ? 100 : 56
    }

    func calibrate() {
        error = ""
        isLoading = true

        let glucose = getGlucose()
        let time = self.time

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else {
                return
            }

            do {
                if cgmManager.state.is365 {
                    try Eversense365.calibrateSensors(cgmManager: cgmManager, glucoseInMgDl: glucose, timestamp: time)
                } else {
                    try EversenseE3.calibrateSensors(cgmManager: cgmManager, glucoseInMgDl: glucose, timestamp: time)
                }

                if cgmManager.state.shouldUploadToEversenseDMS {
                    self.startDMSUpload(cgmManager: cgmManager, glucose: glucose, time: time)
                }

                // Allow Transmitter to process calibration
                Thread.sleep(forTimeInterval: .seconds(2))

                cgmManager.heartbeathOperation(force: true) {
                    DispatchQueue.main.async {
                        self.isLoading = false
                        self.done()
                    }
                }
            } catch {
                self.logger.error("Error during calibration: \(error)")
                DispatchQueue.main.async {
                    self.error = error.localizedDescription
                    self.isLoading = false
                }
            }
        }
    }

    private func getGlucose() -> UInt16 {
        if displayGlucosePreference.unit == .millimolesPerLiter {
            let mgdl = LoopQuantity(unit: displayGlucosePreference.unit, doubleValue: Double(glucose) / 10).doubleValue(for: .milligramsPerDeciliter)
            return UInt16(clamping: Int(mgdl))
        } else {
            return glucose
        }
    }

    private func startDMSUpload(cgmManager: EversenseCGMManager, glucose: UInt16, time: Date) {
        Task { [weak self] in
            let result = await DMSApi.uploadDeviceEvents(
                cgmManager: cgmManager,
                readings: [],
                calibrations: [
                    CalibrationEvent(
                        glucoseInMgDl: glucose,
                        datetime: time
                    )
                ],
                alerts: []
            )

            guard let self, !result.isSuccess else {
                return
            }

            self.logger.warning("Failed to upload device events: \(String(describing: result))")
        }
    }
}
