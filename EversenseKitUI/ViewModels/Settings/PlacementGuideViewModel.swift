

class PlacementGuideViewModel: ObservableObject {
    @Published var strength: SignalStrength = .NoSignal
    @Published var strengthRaw: UInt16 = 0
    @Published var lastUpdate = ""

    /// Guards `running`: written by `stop()` on the main thread and read by the
    /// polling loop on a background queue. A queue cannot confine it because the
    /// loop blocks (Thread.sleep) for its whole lifetime, so a stop enqueued on
    /// the same queue would never be observed.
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
            guard let self = self else { return }

            if cgmManager.state.is365 {
                Eversense365.setDiagnosticMode(cgmManager: cgmManager, isEnabled: true)
            } else {
                EversenseE3.setDiagnosticMode(cgmManager: cgmManager, isEnabled: true)
            }

            Thread.sleep(forTimeInterval: .seconds(0.5))
            self.updateSignalStrength(cgmManager: cgmManager)
        }
    }

    public func stop() {
        runningLock.lock()
        defer { runningLock.unlock() }
        _running = false
    }

    deinit {
        stop()
    }

    private func updateSignalStrength(cgmManager: EversenseCGMManager) {
        while running {
            if cgmManager.state.is365 {
                if let response = Eversense365.updateSignalStrength(cgmManager: cgmManager) {
                    DispatchQueue.main.async {
                        self.lastUpdate = self.dateFormatter.string(from: Date.now)
                        self.strength = response.signalStrength
                        self.strengthRaw = min(response.rawValue, 100)
                    }
                }
            } else {
                if let response = EversenseE3.updateSignalStrength(cgmManager: cgmManager) {
                    DispatchQueue.main.async {
                        self.lastUpdate = self.dateFormatter.string(from: Date.now)
                        self.strength = response.signalStrength
                        self.strengthRaw = min(response.rawValue / 20, 100)
                    }
                }
            }

            Thread.sleep(forTimeInterval: .seconds(0.5))
        }

        if cgmManager.state.is365 {
            Eversense365.setDiagnosticMode(cgmManager: cgmManager, isEnabled: false)
        } else {
            EversenseE3.setDiagnosticMode(cgmManager: cgmManager, isEnabled: false)
        }
    }
}
