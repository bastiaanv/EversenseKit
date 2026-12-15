import HealthKit
import LoopKit
import UIKit

protocol StateObserver: AnyObject {
    func stateDidUpdate(_ state: EversenseCGMState)
}

public class EversenseCGMManager: CGMManager {
    // Pluggable conformance: must be an instance property.
    public let pluginIdentifier: String = "EversenseKit"

    // DeviceManager conformance.
    public var inSignalLoss: Bool {
        guard let lastSynced = state.lastSynced else { return true }
        return Date().timeIntervalSince(lastSynced) > .minutes(15)
    }

    public var isInoperable: Bool {
        // EversenseKit reports connection/sensor state via state.connectionStatus;
        // we treat anything other than .connected as not-inoperable but stale.
        false
    }

    let logger = EversenseLogger(category: "CGMManager")
    internal let bluetoothManager: BluetoothManager
    internal let keychain = KeychainManager()

    private var _state: EversenseCGMState
    // Innermost lock: taken after dmsQueue, BluetoothManager.stateLock and DMSApi.tokenRefreshLock, never held while calling out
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
        body(&_state)
        stateLock.unlock()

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

    let delegate = WeakSynchronizedDelegate<CGMManagerDelegate>()
    private let stateObservers = WeakSynchronizedSet<StateObserver>()
    let dmsQueue = DispatchQueue(label: "com.bastiaanv.eversensekit.dmsQueue")
    /// Serializes all CGM BLE operations so two heartbeats can never run at the same time.
    private let operationQueue = DispatchQueue(label: "com.bastiaanv.eversensekit.operationQueue")
    var isUploadingDMS = false
    /// The in-flight DMS upload, so teardown (or a superseding read) can
    /// cancel it. Guarded by `dmsQueue`.
    private var dmsUploadTask: Task<Void, Never>?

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
            do {
                try keychain.setEversenseCredentials(credentials: Credentials(username: username, password: password))
                updateState {
                    $0.username = nil
                    $0.password = nil
                }
            } catch {
                let nsError = error as NSError
                logger.error("Failed to migrate credentials to keychain - domain: \(nsError.domain), code: \(nsError.code)")
            }
        }
    }

    func cleanup() {
        logger.info("Cleaning up CGMManager")
        updateState {
            $0.bleNameString = nil
            $0.peripheralIdentifier = nil
        }

        // Cancel the in-flight DMS upload; queued data stays queued and is
        // retried once the manager is paired again.
        dmsQueue.sync {
            dmsUploadTask?.cancel()
            dmsUploadTask = nil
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

    public func acknowledgeAlert(alertIdentifier _: LoopKit.Alert.AlertIdentifier) async throws {
        // No-op: EversenseKit doesn't surface its own LoopKit alerts.
    }

    public func getSoundBaseURL() -> URL? {
        nil
    }

    public func getSounds() -> [LoopKit.Alert.Sound] {
        []
    }

    public func delete() async {
        cleanup()
        // The keychain item outlives the manager: remove it so credentials do
        // not linger after the user deletes the CGM.
        do {
            try keychain.setEversenseCredentials(credentials: nil)
        } catch {
            let nsError = error as NSError
            logger.error("Failed to remove keychain credentials - domain: \(nsError.domain), code: \(nsError.code)")
        }
        await cgmManagerDelegate?.cgmManagerWantsDeletion(self)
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

        // Queue before the read cursor advances below: a crash or suspension
        // in between can never strand read-but-unqueued data, and dedup keeps
        // a re-read from duplicating the queue.
        if self.state.shouldUploadToEversenseDMS {
            self.enqueueForDMS(samples)

            let task = Task { [weak self] in
                guard let self else { return }
                await self.uploadToDMS(currentGlucose: currentGlucose)
            }
            self.dmsQueue.sync {
                // A superseding read cancels the previous upload; its data
                // stays queued and is retried.
                self.dmsUploadTask?.cancel()
                self.dmsUploadTask = task
            }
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

            // The newest sample is the current reading unless it is stale; earlier ones are caught up from the transmitter's log
            let newData = samples.enumerated().map { index, sample in
                NewGlucoseSample(
                    cgmManager: self,
                    value: sample.glucoseInMgDl,
                    trend: sample.trend,
                    dateTime: sample.datetime,
                    isBackfill: index < samples.count - 1 || Date.now.timeIntervalSince(sample.datetime) > .minutes(10)
                )
            }

            await delegate.cgmManager(self, hasNew: .newData(newData))

            // One snapshot: the guard, the event and the bookkeeping must
            // agree on the sensor being reported.
            let state = self.state
            let sensorID = state.sensorId.hexString()
            if !state.sensorId.isEmpty, state.sensorStartReportedFor != sensorID {
                let insertionEvent = PersistedCgmEvent(
                    date: state.activatedAt,
                    type: .sensorStart,
                    deviceIdentifier: sensorID,
                    expectedLifetime: state.is365 ? .days(365) : .days(180),
                    warmupPeriod: .hours(24)
                )
                await delegate.cgmManager(self, hasNew: [insertionEvent])

                self.updateState { $0.sensorStartReportedFor = sensorID }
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

                for alarm in newAlarms {
                    await delegate.issueAlert(alarm.code.alarm)
                }
            }
        }

        let sensorID = state.sensorId.isEmpty ? nil : state.sensorId.hexString()
        let events = Self.cgmEvents(
            for: newAlarms,
            sensorID: sensorID,
            transmitterID: state.transmitterId,
            sensorEndRecordedFor: state.sensorEndRecordedFor
        )
        if !events.isEmpty {
            delegate.notify { delegate in
                await delegate?.cgmManager(self, hasNew: events)
            }
        }

        updateState {
            $0.activeAlarms = alarms.filter { $0.code != .unknown }
            if events.contains(where: { $0.type == .sensorEnd }) {
                $0.sensorEndRecordedFor = sensorID
            }
        }
    }

    /// A `sensorIssue` for each newly raised alarm that stops sensor glucose, and a `sensorEnd`
    /// once per sensor when it retires.
    static func cgmEvents(
        for newAlarms: [ActiveAlarm],
        sensorID: String?,
        transmitterID: String?,
        sensorEndRecordedFor: String?
    ) -> [PersistedCgmEvent] {
        var events: [PersistedCgmEvent] = []
        for alarm in newAlarms where alarm.code.interruptsGlucose {
            let device = alarm.code.isAboutTransmitter ? transmitterID ?? sensorID : sensorID ?? transmitterID
            guard let device else { continue }
            events.append(PersistedCgmEvent(
                date: alarm.datetime,
                type: .sensorIssue,
                deviceIdentifier: device,
                error: CgmEventError(code: String(describing: alarm.code)),
                metadata: ["alarmCode": String(alarm.code.rawValue)]
            ))
            if alarm.code.endsSensorSession, let sensorID, sensorID != sensorEndRecordedFor,
               !events.contains(where: { $0.type == .sensorEnd })
            {
                events.append(PersistedCgmEvent(date: alarm.datetime, type: .sensorEnd, deviceIdentifier: sensorID))
            }
        }
        return events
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
        // `lastReadTimestamp` is the single BLE read cursor; the migration
        // fallbacks are resolved when the state is decoded.
        let readFrom = state.lastReadTimestamp ?? lastGlucoseTimestamp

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

            await cgmManagerDelegate.cgmManagerDidUpdateState(self)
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

    func setEversenseCredentials(credentials: Credentials?, service: String = Self.ServiceKey) throws {
        guard let credentials else {
            // LoopKit's delete tolerates "item not found"
            try deleteGenericPassword(forService: service)
            return
        }

        let sessionData = try JSONEncoder().encode(credentials)
        try writeReplacingPrevious(service: service, data: sessionData)
    }

    func writeReplacingPrevious(service: String, data: Data) throws {
        try writeReplacingPrevious(
            data: data,
            read: { [self] in try? getGenericPasswordForServiceAsData(service) },
            write: { [self] in try replaceGenericPassword($0, forService: service) },
            restore: { [self] in try? replaceGenericPassword($0, forService: service) }
        )
    }

    // LoopKit's `replaceGenericPassword` deletes before adding, so a failed add would lose the previous item
    func writeReplacingPrevious(
        data: Data,
        read: () -> Data?,
        write: (Data) throws -> Void,
        restore: (Data) -> Void
    ) throws {
        let previous = read()

        do {
            try write(data)
        } catch {
            if let previous {
                restore(previous)
            }
            throw error
        }
    }
}
