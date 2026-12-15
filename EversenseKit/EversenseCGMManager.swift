import HealthKit
import LoopKit
import Security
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
    /// Used by the static credential helpers so they can log without a live
    /// instance.
    private static let staticLogger = EversenseLogger(category: "CGMManager")
    internal let bluetoothManager: BluetoothManager
    /// The credential store of record. Typed as the protocol so tests can
    /// inject an in-memory store: the simulator keychain returns -34018 for
    /// the test runner (probed in #99).
    internal let keychain: any EversenseCredentialStoring

    private var _state: EversenseCGMState
    /// Project-wide lock order (everything nests into `stateLock`, never
    /// reversed): `dmsQueue` → `stateLock`, `BluetoothManager.stateLock` →
    /// `stateLock`, `DMSApi.tokenRefreshLock` → `stateLock`. `stateLock` itself
    /// is never held while calling observers, delegates, BLE or the DMS queue:
    /// snapshots are taken under the lock and used after it is released.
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

        // Observers and delegates are notified outside the lock: they may call
        // back into this manager or wait on other queues, and holding `stateLock`
        // across their callbacks would deadlock.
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
    /// DMS work queue. Lock order: `dmsQueue` → `stateLock` (blocks on this
    /// queue may take the state lock; never the reverse).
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

    public required convenience init(rawState: RawStateValue) {
        self.init(rawState: rawState, keychain: KeychainManager())
    }

    /// The `keychain` parameter exists so tests can inject a credential store:
    /// the simulator keychain is unavailable to the test runner (-34018).
    init(rawState: RawStateValue, keychain: any EversenseCredentialStoring) {
        _state = EversenseCGMState(rawValue: rawState)
        self.keychain = keychain
        _state = Self.migratePlaintextCredentials(from: _state, keychain: keychain)
        bluetoothManager = BluetoothManager()
        bluetoothManager.cgmManager = self
        EversenseLogger.cgmManager = self
    }

    /// The credentials of record: the keychain item wins per field, and any
    /// plaintext values still held in state fill the gaps while a failed
    /// keychain migration has not been retried successfully.
    var storedCredentials: Credentials? {
        Self.storedCredentials(state: state, keychain: keychain)
    }

    /// Moves credentials that are still persisted as plaintext state (written
    /// by versions from before the keychain store of record, or retained by an
    /// earlier migration that failed) into the keychain, and returns the state
    /// to persist: credentials cleared on a successful write, retained for
    /// retry on failure. The keychain item wins per field; the plaintext
    /// values only fill gaps, so a newer stored value is never overwritten.
    ///
    /// On failure the plaintext stays in state — and therefore in the
    /// persisted state — so the next launch retries; clearing it after a
    /// failed keychain write would destroy the credentials. Errors are logged
    /// as domain/code only, never as the credential payload.
    ///
    /// Static so tests can verify it without a live manager: the test runner
    /// cannot construct one (`BluetoothManager` creates a `CBCentralManager`,
    /// which asserts outside an app process).
    static func migratePlaintextCredentials(
        from state: EversenseCGMState,
        keychain: any EversenseCredentialStoring
    ) -> EversenseCGMState {
        guard let plaintext = state.plaintextCredentials else {
            return state
        }

        do {
            try keychain.updateEversenseCredentials { stored in
                stored = stored.mergingFallback(plaintext)
            }
            var migrated = state
            migrated.clearPlaintextCredentials()
            return migrated
        } catch {
            let nsError = error as NSError
            staticLogger.error("Failed to migrate credentials to keychain - domain: \(nsError.domain), code: \(nsError.code)")
            return state
        }
    }

    /// Static form of `storedCredentials`, for the same reason as
    /// `migratePlaintextCredentials(from:keychain:)`.
    static func storedCredentials(
        state: EversenseCGMState,
        keychain: any EversenseCredentialStoring
    ) -> Credentials? {
        let fallback = state.plaintextCredentials ?? Credentials()
        guard let stored = keychain.getEversenseCredentials() else {
            return fallback.hasSecrets ? fallback : nil
        }

        let merged = stored.mergingFallback(fallback)
        return merged.hasSecrets ? merged : nil
    }

    /// Removes the keychain credential item so credentials do not outlive the
    /// manager. Static for the same reason as `migratePlaintextCredentials`:
    /// tests cannot construct a live manager.
    static func removeStoredCredentials(keychain: any EversenseCredentialStoring) {
        do {
            try keychain.setEversenseCredentials(credentials: nil)
        } catch {
            let nsError = error as NSError
            staticLogger.error("Failed to remove keychain credentials - domain: \(nsError.domain), code: \(nsError.code)")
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
        Self.removeStoredCredentials(keychain: keychain)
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

            delegate.cgmManager(self, hasNew: .newData(newData))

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
                delegate.cgmManager(self, hasNew: [insertionEvent])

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

                // issueAlert is async in LoopKit's current API; issue in order.
                Task {
                    for alarm in newAlarms {
                        await delegate.issueAlert(alarm.code.alarm)
                    }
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
                delegate?.cgmManager(self, hasNew: events)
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
                    self.updateState { $0.essentialLogsToUpload.append(contentsOf: samples) }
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

/// All secret material of record, stored as a single keychain item. Every
/// field is optional: an item can hold just the account credentials, just the
/// device key pair, or any combination, and older items (username/password
/// only) decode into the extended shape.
struct Credentials: Codable, Equatable {
    var username: String?
    var password: String?
    var accessToken: String?
    var accessTokenExpiration: Date?
    var publicKeyV2: Data?
    var privateKeyV2: Data?
    var clientIdV2: Data?
    var certificateV2: String?

    /// True when at least one secret is present.
    var hasSecrets: Bool {
        username != nil || password != nil || accessToken != nil || accessTokenExpiration != nil
            || publicKeyV2 != nil || privateKeyV2 != nil || clientIdV2 != nil || certificateV2 != nil
    }

    /// `self` (the keychain copy) wins per field; `fallback` (plaintext state
    /// held during a failed keychain migration) fills the gaps.
    func mergingFallback(_ fallback: Credentials) -> Credentials {
        Credentials(
            username: username ?? fallback.username,
            password: password ?? fallback.password,
            accessToken: accessToken ?? fallback.accessToken,
            accessTokenExpiration: accessTokenExpiration ?? fallback.accessTokenExpiration,
            publicKeyV2: publicKeyV2 ?? fallback.publicKeyV2,
            privateKeyV2: privateKeyV2 ?? fallback.privateKeyV2,
            clientIdV2: clientIdV2 ?? fallback.clientIdV2,
            certificateV2: certificateV2 ?? fallback.certificateV2
        )
    }
}

/// The credential store of record. Production uses the keychain; tests inject
/// an in-memory store because the simulator keychain returns -34018 for the
/// test runner (probed in #99).
protocol EversenseCredentialStoring {
    func getEversenseCredentials() -> Credentials?
    func setEversenseCredentials(credentials: Credentials?) throws
    func updateEversenseCredentials(_ body: (inout Credentials) -> Void) throws
}

extension KeychainManager: EversenseCredentialStoring {}

extension KeychainManager {
    private static let ServiceKey = "com.bastiaanv.Eversensekit"
    private static let logger = EversenseLogger(category: "KeychainManager")

    func getEversenseCredentials() -> Credentials? {
        do {
            guard let data = try readStoredCredentialData() else {
                // No stored item yet: not an error.
                return nil
            }
            return try JSONDecoder().decode(Credentials.self, from: data)
        } catch {
            // Route through the logger (os_log `.private`) instead of `print`, and
            // log only the error domain/code — never the credential payload.
            let nsError = error as NSError
            Self.logger.error("Failed to fetch credentials - domain: \(nsError.domain), code: \(nsError.code)")
            return nil
        }
    }

    /// Reads the raw stored item. `nil` means "no item stored"; any other read
    /// error throws so callers cannot mistake a broken keychain for an empty
    /// store and overwrite the stored item.
    func readStoredCredentialData() throws -> Data? {
        do {
            return try getGenericPasswordForServiceAsData(Self.ServiceKey)
        } catch let error as KeychainManagerError {
            if case .copy(let status) = error, status == errSecItemNotFound {
                return nil
            }
            throw error
        }
    }

    /// Stores (or, for `nil`, removes) the credentials. Throws on failure
    /// so callers can observe success; ordering is write-safe: the new item is
    /// encoded before the keychain is touched, and a failed replace restores
    /// the previous item instead of leaving the keychain empty.
    func setEversenseCredentials(credentials: Credentials?) throws {
        try setEversenseCredentials(credentials: credentials, service: Self.ServiceKey)
    }

    /// `service` exists for tests, which use a unique service per case.
    func setEversenseCredentials(credentials: Credentials?, service: String) throws {
        guard let credentials else {
            // LoopKit's delete tolerates "item not found".
            try deleteGenericPassword(forService: service)
            return
        }

        let sessionData = try JSONEncoder().encode(credentials)
        try writeReplacingPrevious(service: service, data: sessionData)
    }

    /// Reads the stored credentials, applies `body` to the copy and writes the
    /// result back: fields `body` does not touch keep their stored values.
    /// An absent or unreadable item starts from empty credentials so a
    /// migration can always replace a corrupted item; a read error other than
    /// "not found" throws instead, so a broken keychain can never clobber the
    /// stored item with a partial one.
    func updateEversenseCredentials(_ body: (inout Credentials) -> Void) throws {
        try updateEversenseCredentials(
            body,
            read: { [self] in try readStoredCredentialData() },
            write: { [self] in try writeReplacingPrevious(service: Self.ServiceKey, data: $0) }
        )
    }

    /// Binds `updateEversenseCredentials` to the keychain's real operations;
    /// tests inject in-memory read/write closures instead.
    func updateEversenseCredentials(
        _ body: (inout Credentials) -> Void,
        read: () throws -> Data?,
        write: (Data) throws -> Void
    ) throws {
        var updated = try read().flatMap { try? JSONDecoder().decode(Credentials.self, from: $0) } ?? Credentials()
        body(&updated)
        try write(JSONEncoder().encode(updated))
    }

    /// Binds `writeReplacingPrevious` to this keychain's real operations.
    func writeReplacingPrevious(service: String, data: Data) throws {
        try writeReplacingPrevious(
            data: data,
            read: { [self] in try? getGenericPasswordForServiceAsData(service) },
            write: { [self] in try replaceGenericPassword($0, forService: service) },
            restore: { [self] in try? replaceGenericPassword($0, forService: service) }
        )
    }

    /// Writes `data` while keeping the previous item restorable: LoopKit's
    /// `replaceGenericPassword` deletes before adding, so the old bytes are
    /// read first and restored if `write` fails. The keychain operations are
    /// parameters so tests can verify the ordering without a working keychain.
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
