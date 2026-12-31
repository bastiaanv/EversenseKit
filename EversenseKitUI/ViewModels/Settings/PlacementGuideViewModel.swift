

class PlacementGuideViewModel: ObservableObject {
    @Published var strength: SignalStrength = .NoSignal
    @Published var strengthRaw: UInt16 = 0
    @Published var lastUpdate = ""

    private let runningLock = NSLock()
    private var _running = true

    private var running: Bool {
        runningLock.lock()
        defer { runningLock.unlock() }
        return _running
    }

    private let dateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .medium
        return formatter
    }()

    private let cgmManager: EversenseCGMManager
    init(cgmManager: EversenseCGMManager) {
        self.cgmManager = cgmManager

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            Self.setDiagnosticMode(cgmManager: cgmManager, isEnabled: true)

            repeat {
                Thread.sleep(forTimeInterval: .seconds(0.5))
            } while self?.updateSignalStrength() == true

            Self.setDiagnosticMode(cgmManager: cgmManager, isEnabled: false)
        }
    }

    public func stop() {
        runningLock.lock()
        defer { runningLock.unlock() }
        _running = false
    }

    private static func setDiagnosticMode(cgmManager: EversenseCGMManager, isEnabled: Bool) {
        if cgmManager.state.is365 {
            Eversense365.setDiagnosticMode(cgmManager: cgmManager, isEnabled: isEnabled)
        } else {
            EversenseE3.setDiagnosticMode(cgmManager: cgmManager, isEnabled: isEnabled)
        }
    }

    private func updateSignalStrength() -> Bool {
        guard running else {
            return false
        }

        if cgmManager.state.is365 {
            if let response = Eversense365.updateSignalStrength(cgmManager: cgmManager) {
                publish(strength: response.signalStrength, raw: response.rawValue)
            }
        } else {
            if let response = EversenseE3.updateSignalStrength(cgmManager: cgmManager) {
                publish(strength: response.signalStrength, raw: response.rawValue / 20)
            }
        }

        return true
    }

    private func publish(strength: SignalStrength, raw: UInt16) {
        DispatchQueue.main.async {
            self.lastUpdate = self.dateFormatter.string(from: Date.now)
            self.strength = strength
            self.strengthRaw = min(raw, 100)
        }
    }
}
