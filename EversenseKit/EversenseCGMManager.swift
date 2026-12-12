import HealthKit
import LoopKit
import UIKit

protocol StateObserver: AnyObject {
    func stateDidUpdate(_ state: EversenseCGMState)
}

public class EversenseCGMManager: CGMManager {
    public static var pluginIdentifier: String = "EversenseKit"

    let logger = EversenseLogger(category: "CGMManager")
    internal let bluetoothManager: BluetoothManager
    internal let keychain = KeychainManager()

    private var _state: EversenseCGMState
    private let stateLock = NSRecursiveLock()

    public var state: EversenseCGMState {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _state
        }
        set {
            stateLock.lock()
            defer { stateLock.unlock() }
            _state = newValue
        }
    }

    public func updateState(_ body: (inout EversenseCGMState) -> Void) {
        stateLock.lock()
        defer { stateLock.unlock() }
        body(&_state)
        notifyStateDidChange()
    }

    /// Atomically reads a value derived from the manager state.
    public func withState<T>(_ body: (EversenseCGMState) -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body(_state)
    }

    public var rawState: RawStateValue {
        state.rawValue
    }

    public var managedDataInterval: TimeInterval? {
        .hours(3)
    }

    public var providesBLEHeartbeat: Bool {
        true
    }

    public var shouldSyncToRemoteService: Bool {
        true
    }

    public var glucoseDisplay: (any LoopKit.GlucoseDisplayable)? {
        GlucoseDisplay(state: state)
    }

    public var cgmManagerStatus: LoopKit.CGMManagerStatus {
        LoopKit.CGMManagerStatus(
            hasValidSensorSession: state.isOnboarded && state.recentGlucoseDateTime != nil,
            lastCommunicationDate: state.lastSynced,
            device: device
        )
    }

    internal var device: HKDevice {
        HKDevice(
            name: state.modelStr,
            manufacturer: "Senseonics",
            model: state.is365 ? "Eversense 365" : "Eversense E3",
            hardwareVersion: nil,
            firmwareVersion: state.version,
            softwareVersion: state.extVersion,
            localIdentifier: nil,
            udiDeviceIdentifier: nil
        )
    }

    public weak var cgmManagerDelegate: CGMManagerDelegate? {
        get {
            delegate.delegate
        }
        set {
            delegate.delegate = newValue
        }
    }

    public var delegateQueue: DispatchQueue! {
        get {
            delegate.queue
        }
        set {
            delegate.queue = newValue
        }
    }

    let delegate = WeakSynchronizedDelegate<CGMManagerDelegate>()
    private let stateObservers = WeakSynchronizedSet<StateObserver>()
    let dmsQueue = DispatchQueue(label: "com.bastiaanv.eversensekit.dmsQueue")
    /// Serializes all CGM BLE operations so two heartbeats can never run at the same time.
    private let operationQueue = DispatchQueue(label: "com.bastiaanv.eversensekit.operationQueue")
    var isUploadingDMS = false

    public let managerIdentifier: String = "EversenseCGMManager"

    public var localizedTitle: String {
        state.modelStr
    }

    public required init(rawState: RawStateValue) {
        _state = EversenseCGMState(rawValue: rawState)
        bluetoothManager = BluetoothManager()
        bluetoothManager.cgmManager = self
        EversenseLogger.cgmManager = self

        // Migrate username/password
        if let username = state.username, let password = state.password {
            keychain.setEversenseCredentials(credentials: Credentials(username: username, password: password))
            updateState {
                $0.username = nil
                $0.password = nil
            }
        }
    }

    func cleanup() {
        logger.info("Cleaning up CGMManager")
        updateState {
            $0.bleNameString = nil
            $0.peripheralIdentifier = nil
        }

        bluetoothManager.stopScan()
        bluetoothManager.disconnect()
    }

    public var isOnboarded: Bool {
        state.isOnboarded
    }

    public var debugDescription: String {
        state.debugDescription
    }

    func addStateObserver(state: StateObserver, queue: DispatchQueue) {
        stateObservers.insert(state, queue: queue)
    }

    func removeStateObserver(state: StateObserver) {
        stateObservers.removeElement(state)
    }

    public func acknowledgeAlert(alertIdentifier _: LoopKit.Alert.AlertIdentifier, completion: @escaping ((any Error)?) -> Void) {
        completion(nil)
    }

    public func getSoundBaseURL() -> URL? {
        nil
    }

    public func getSounds() -> [LoopKit.Alert.Sound] {
        []
    }

    public func delete(completion: @escaping () -> Void) {
        cleanup()
        notifyDelegateOfDeletion(completion: completion)
    }
}

extension EversenseCGMManager {
    public func fetchNewDataIfNeeded(_ completion: @escaping (CGMReadingResult) -> Void) {
        completion(.noData)
        heartbeathOperation {}
    }

    /// Responsible for handling fetching Glucose data when ready
    func heartbeathOperation(force: Bool = false, completion: (() -> Void)? = nil) {
        operationQueue.async { [weak self] in
            guard let self else {
                completion?()
                return
            }
            self.performHeartbeat(force: force, completion: completion)
        }
    }

    private var heartbeatLastGlucoseTimestamp: Date {
        max(
            state.recentGlucoseDateTime ?? Date.distantPast,
            Date.now.addingTimeInterval(.hours(-4))
        )
    }

    /// Called once a link is up, before the full sync, so a link that drops again
    /// within seconds still delivers the readings that are due.
    func readGlucoseAfterConnect(_ peripheralManager: PeripheralManager) {
        let lastGlucoseTimestamp = heartbeatLastGlucoseTimestamp
        guard isOnboarded,
              Date.now.timeIntervalSince(lastGlucoseTimestamp) >= .minutes(4.5),
              let samples = getGlucoseAndSync(peripheralManager, lastGlucoseTimestamp, fullSync: false)
        else {
            return
        }
        deliver(samples)
    }

    private func performHeartbeat(force: Bool, completion: (() -> Void)?) {
        let lastGlucoseTimestamp = heartbeatLastGlucoseTimestamp

        if !force, Date.now.timeIntervalSince(lastGlucoseTimestamp) < .minutes(4.5) {
            logger.warning("Skipping sync, glucose is still fresh - \(Date.now.timeIntervalSince(lastGlucoseTimestamp))s")
            completion?()
            return
        }

        bluetoothManager.ensureConnected { error in
            if let internalError = error {
                self.logger.error("Failed to connect to CGM: \(internalError.describe)")
                completion?()
                return
            }

            guard let peripheralManager = self.bluetoothManager.peripheralManager else {
                self.logger.error("No peripheralManager")
                completion?()
                return
            }

            if let samples = self.getGlucoseAndSync(peripheralManager, lastGlucoseTimestamp) {
                self.deliver(samples)
            }
            completion?()
        }
    }

    private func deliver(_ samples: [CGMReading]) {
        guard let currentGlucose = samples.last else {
            return
        }

        self.updateState { state in
            state.recentGlucoseInMgDl = currentGlucose.glucoseInMgDl
            state.recentGlucoseDateTime = currentGlucose.datetime
            state.recentGlucoseTrend = currentGlucose.trend ?? .flat
            state.lastReadTimestamp = max(
                currentGlucose.datetime,
                samples.map(\.datetime).max() ?? currentGlucose.datetime
            )
        }

        self.delegate.notify { delegate in
            guard let delegate else {
                return
            }

            let newData = samples.map {
                NewGlucoseSample(
                    cgmManager: self,
                    value: $0.glucoseInMgDl,
                    trend: $0.trend,
                    dateTime: $0.datetime
                )
            }

            delegate.cgmManager(self, hasNew: .newData(newData))

            let sensorID = self.state.sensorId.hexString()
            if !self.state.sensorId.isEmpty, self.state.sensorStartReportedFor != sensorID {
                let insertionEvent = PersistedCgmEvent(
                    date: self.state.activatedAt,
                    type: .sensorStart,
                    deviceIdentifier: sensorID,
                    expectedLifetime: self.state.is365 ? .days(365) : .days(180),
                    warmupPeriod: .hours(24)
                )
                delegate.cgmManager(self, hasNew: [insertionEvent])

                self.updateState { $0.sensorStartReportedFor = sensorID }
            }
        }

        if self.state.shouldUploadToEversenseDMS {
            // Queue the freshly-read history before any network work, so a failed or
            // suspended upload can never discard data that was successfully read.
            self.enqueueForDMS(samples)

            Task {
                await self.uploadToDMS(currentGlucose: currentGlucose)
            }
        }
    }

    func handleAlarm(alarms: [ActiveAlarm]) {
        let newAlarms = Self.findNewAlarms(current: state.activeAlarms, updated: alarms)
        if !newAlarms.isEmpty {
            delegate.notify { delegate in
                guard let delegate else {
                    return
                }

                newAlarms.forEach {
                    delegate.issueAlert($0.code.alarm)
                }
            }
        }

        updateState { $0.activeAlarms = alarms.filter { $0.code != .unknown } }
    }

    static func alarms(afterPush pushed: ActiveAlarm, current: [ActiveAlarm]) -> [ActiveAlarm] {
        current.filter { $0.code != pushed.code } + [pushed]
    }

    static func findNewAlarms(current: [ActiveAlarm], updated: [ActiveAlarm]) -> [ActiveAlarm] {
        let currentCodes = Set(current.filter { $0.code != .unknown }.map(\.code.rawValue))
        return updated.filter { !currentCodes.contains($0.code.rawValue) && $0.code != .unknown }
    }

    private func getGlucoseAndSync(
        _ peripheralManager: PeripheralManager,
        _ lastGlucoseTimestamp: Date,
        fullSync: Bool = true
    ) -> [CGMReading]? {
        // `lastReadTimestamp` is the BLE read cursor and advances on every successful read.
        // Fall back to the old single cursor / delegate timestamp for migration.
        let readFrom = state.lastReadTimestamp
            ?? state.lastUploadedTimestamp
            ?? state.lastOnlineSync
            ?? lastGlucoseTimestamp

        if !state.is365 {
            guard let samples = EversenseE3.readGlucoseData(
                peripheralManager: peripheralManager,
                cgmManager: self,
                lastGlucoseTimestamp: readFrom
            ) else {
                return nil
            }

            if fullSync {
                EversenseE3.fullSync(peripheralManager: peripheralManager, cgmManager: self)
            }
            return samples
        } else {
            guard let samples = Eversense365.readGlucoseData(
                cgmManager: self,
                peripheralManager: peripheralManager,
                lastGlucoseTimestamp: readFrom
            ) else {
                return nil
            }

            if state.shouldUploadToEversenseDMS {
                dmsQueue.sync {
                    self.updateState { $0.essentailLogsToUpload.append(contentsOf: samples) }
                }
            }

            if fullSync {
                Eversense365.fullSync(peripheralManager: peripheralManager, cgmManager: self)
            }
            return samples
        }
    }

    func notifyStateDidChange() {
        // Take one consistent snapshot so every observer sees the same state.
        let snapshot = state
        stateObservers.forEach { observer in
            observer.stateDidUpdate(snapshot)
        }

        delegate.notify { cgmManagerDelegate in
            guard let cgmManagerDelegate = cgmManagerDelegate else {
                self.logger.debug("Skip notifying delegate as no delegate set...")
                return
            }

            cgmManagerDelegate.cgmManagerDidUpdateState(self)
            cgmManagerDelegate.cgmManager(self, didUpdate: self.cgmManagerStatus)
        }
    }
}

struct Credentials: Codable {
    let username: String
    let password: String
}

extension KeychainManager {
    private static let ServiceKey = "com.bastiaanv.Eversensekit"

    func getEversenseCredentials() -> Credentials? {
        do {
            let credentials = try getGenericPasswordForServiceAsData(Self.ServiceKey)
            return try JSONDecoder().decode(Credentials.self, from: credentials)
        } catch {
            print("Failed to fetch credentials: \(error)")
            return nil
        }
    }

    func setEversenseCredentials(credentials: Credentials?) {
        do {
            try deleteGenericPassword(forService: Self.ServiceKey)
            guard let session = credentials else {
                return
            }

            let sessionData = try JSONEncoder().encode(session)
            try replaceGenericPassword(sessionData, forService: Self.ServiceKey)
        } catch {
            return
        }
    }
}
