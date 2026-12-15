import CoreBluetooth

/// Owns the CoreBluetooth central and the scan/connect lifecycle.
///
/// Queue discipline:
/// - All CoreBluetooth delegate callbacks are delivered on `managerQueue`.
/// - `ensureConnected`, `scan`, `stopScan`, `disconnect` and `write` may be called
///   from any thread (main, the CGM operation queue or `managerQueue` itself).
/// - Mutable state (`_peripheral`, `_peripheralManager`, `scanCompletion`,
///   `connectCompletions`, `isManualDisconnect`, `connectFailures`) is only touched
///   while holding `stateLock`; the `peripheral`/`peripheralManager` computed
///   accessors exist for callers outside this class.
/// - `stateLock` is never held while calling into other locks, callbacks or
///   `managerQueue`; snapshots are always taken under the lock and used after it
///   is released. `managerQueue.sync` is never used: a delegate callback running
///   on `managerQueue` takes `stateLock`, so syncing onto it would deadlock.
/// - Lock order: `BluetoothManager.stateLock` → `EversenseCGMManager.stateLock`.
/// - `cgmManager` is assigned exactly once right after `init` and is read-only
///   afterwards.
final class BluetoothManager: NSObject {
    private let logger = EversenseLogger(category: "BluetoothManager")
    private let managerQueue = DispatchQueue(label: "com.bastiaanv.eversensekit.bluetoothManagerQueue", qos: .unspecified)
    public var cgmManager: EversenseCGMManager?

    /// Set once in `init` (after `super.init`, since it takes `self` as its
    /// delegate); CoreBluetooth delivers callbacks asynchronously, so it is
    /// always assigned before any use.
    private var centralManager: CBCentralManager!

    private let stateLock = NSLock()
    private var _peripheral: CBPeripheral?
    private var _peripheralManager: PeripheralManager?
    private var scanCompletion: ((ScanItem?, ScanError?) -> Void)?

    /// Pending connect completions. Each registered completion is called exactly
    /// once: by `finishConnect` (success/failure), by `disconnect` or when the
    /// central resets. Overlapping `ensureConnected` calls share the list instead
    /// of overwriting each other.
    private var connectCompletions: [(ConnectFailure?) -> Void] = []

    /// Suppresses the auto-reconnect that would otherwise follow an explicit disconnect.
    private var isManualDisconnect = false

    /// Consecutive failed connect attempts, used to back off retries.
    private var connectFailures = 0

    internal var peripheral: CBPeripheral? {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _peripheral
        }
        set {
            stateLock.lock()
            defer { stateLock.unlock() }
            _peripheral = newValue
        }
    }

    internal var peripheralManager: PeripheralManager? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _peripheralManager
    }

    override init() {
        super.init()

        // Created after `super.init` because it takes `self` as its delegate;
        // CoreBluetooth delivers callbacks asynchronously on `managerQueue`.
        centralManager = CBCentralManager(
            delegate: self,
            queue: managerQueue,
            options: [CBCentralManagerOptionRestoreIdentifierKey: "com.bastiaanv.eversensekit"]
        )
    }

    func ensureConnected(completionAsync: @escaping (ConnectFailure?) -> Void) {
        let completion: (ConnectFailure?) -> Void = { [weak self] result in
            guard let self else {
                completionAsync(result)
                return
            }

            if let cgmManager = self.cgmManager {
                cgmManager.updateState { $0.connectionStatus = result == nil ? .connected : .idle }
            }

            self.stopScan()
            self.clearScanCompletion()
            completionAsync(result)
        }

        guard let cgmManager = self.cgmManager else {
            completion(.preconditionFailed(reason: "No cgm manager..."))
            return
        }

        guard centralManager.state == .poweredOn else {
            completion(.preconditionFailed(reason: "Bluetooth is not powered on"))
            return
        }

        stateLock.lock()
        let currentPeripheral = _peripheral
        let currentManager = _peripheralManager
        stateLock.unlock()

        // Link is up and usable
        if let currentPeripheral, currentPeripheral.state == .connected,
           let currentManager, currentManager.isConfigured, !currentManager.needsHandshake
        {
            cgmManager.updateState { $0.connectionStatus = .connected }
            logger.debug("Already connected!")
            completion(nil)
            return
        }

        // Connected but not (fully) configured: (re)configure the link. The
        // PeripheralManager drains the pending completions when its handshake ends.
        if let currentPeripheral, currentPeripheral.state == .connected {
            cgmManager.updateState { $0.connectionStatus = .connecting }
            logger.debug("Connected but not configured -> configuring")
            registerConnectCompletion(completion)
            configure(currentPeripheral)
            return
        }

        cgmManager.updateState { $0.connectionStatus = .connecting }

        // Clear any flag left over by a previous explicit disconnect so an
        // unexpected drop below will auto-reconnect.
        stateLock.lock()
        isManualDisconnect = false
        stateLock.unlock()

        var target = currentPeripheral
        if target == nil, let identifier = cgmManager.state.peripheralIdentifier {
            target = centralManager.retrievePeripherals(withIdentifiers: [identifier]).first
        }

        stateLock.lock()
        _peripheral = target
        stateLock.unlock()

        if let target {
            logger.debug("Reconnecting to device...")
            stopScan()
            clearScanCompletion()
            registerConnectCompletion(completion)
            centralManager.connect(target)
            return
        }

        guard let bleName = cgmManager.state.bleNameString else {
            completion(.preconditionFailed(reason: "No ble uuid available"))
            return
        }

        logger.debug("Scanning for device...")
        registerConnectCompletion(completion)
        scan(completion: { [weak self] result, error in
            guard let self else {
                return
            }

            guard error == nil else {
                // Surface the scan failure instead of silently dropping the waiter.
                self.finishConnect(.unknown(reason: "Scan failed: \(error!.describe)"))
                return
            }

            guard let result, result.peripheral.name == bleName else {
                return
            }

            // Single-shot: stop listening for further discoveries before connecting.
            self.stateLock.lock()
            self.scanCompletion = nil
            self._peripheral = result.peripheral
            self.stateLock.unlock()
            self.stopScan()

            logger.debug("Found device, connecting...")
            self.centralManager.connect(result.peripheral)
        })
    }

    func write<T>(_ packet: any BasePacket, timeout: TimeInterval = .seconds(5)) throws -> T {
        stateLock.lock()
        let manager = _peripheralManager
        stateLock.unlock()

        guard let manager else {
            throw NSError(domain: "Not connected", code: -1)
        }

        return try manager.write(packet, timeout: timeout)
    }

    func scan(completion: @escaping (ScanItem?, ScanError?) -> Void) {
        stopScan()

        stateLock.lock()
        scanCompletion = completion
        stateLock.unlock()

        centralManager.scanForPeripherals(withServices: [CBUUID.serviceUUID])

        logger.info("Started scanning!")
    }

    internal func stopScan() {
        guard centralManager.isScanning else {
            return
        }

        logger.info("Stop scanning...")
        centralManager.stopScan()
    }

    func disconnect() {
        stateLock.lock()
        isManualDisconnect = true
        let pending = connectCompletions
        connectCompletions.removeAll()
        let target = _peripheral
        let manager = _peripheralManager
        _peripheral = nil
        _peripheralManager = nil
        stateLock.unlock()

        clearScanCompletion()

        // Nobody is waiting for this link anymore; fail pending connect waiters
        // instead of leaving them dangling.
        pending.forEach { $0(.preconditionFailed(reason: "Disconnected")) }

        manager?.cleanup()

        guard let target else {
            return
        }

        centralManager.cancelPeripheralConnection(target)
    }

    /// Registers a completion that will be drained by the next `finishConnect`,
    /// `disconnect` or central reset.
    private func registerConnectCompletion(_ completion: @escaping (ConnectFailure?) -> Void) {
        stateLock.lock()
        connectCompletions.append(completion)
        stateLock.unlock()
    }

    /// Delivers `result` to every pending connect completion, exactly once each.
    private func finishConnect(_ result: ConnectFailure?) {
        stateLock.lock()
        let completions = connectCompletions
        connectCompletions.removeAll()
        if result == nil {
            connectFailures = 0
        }
        stateLock.unlock()

        completions.forEach { $0(result) }
    }

    private func clearScanCompletion() {
        stateLock.lock()
        scanCompletion = nil
        stateLock.unlock()
    }

    /// Retries the connection with a growing delay after failed connect attempts.
    private func scheduleReconnect() {
        stateLock.lock()
        connectFailures += 1
        let failures = connectFailures
        let delay = min(Double(failures) * 5, 60)
        stateLock.unlock()

        logger.info("Scheduling reconnect in \(Int(delay))s (failed attempts: \(failures))")
        managerQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else {
                return
            }

            self.ensureConnected { error in
                if let error {
                    self.logger.error("Failed to reconnect: \(error.describe)")
                } else {
                    self.logger.info("Reconnect succesfull!")
                }
            }
        }
    }

    /// Set up a connected peripheral. The link may have been connected by a pending connect with no
    /// completion waiting (a system reconnect, or state restoration); it still needs services and
    /// notifications before the transmitter's keep-alives reach us.
    private func configure(_ peripheral: CBPeripheral) {
        stateLock.lock()
        _peripheral = peripheral
        let existing = _peripheralManager
        stateLock.unlock()

        guard let cgmManager = self.cgmManager else {
            logger.error("No cgmManager available")
            finishConnect(.unknown(reason: "No cgmManager available"))
            return
        }

        // A manager for this link may already exist (overlapping ensureConnected
        // calls, or a system reconnect). Reuse it instead of restarting discovery
        // underneath a handshake that is already running.
        if let existing, existing.peripheral.identifier == peripheral.identifier {
            logger.debug("PeripheralManager already active for this peripheral")
            if existing.isConfigured, !existing.needsHandshake {
                // The link is already usable; nothing is left to wait for.
                finishConnect(nil)
            } else {
                existing.retryHandshakeIfNeeded()
            }
            return
        }

        cgmManager.updateState {
            $0.bleNameString = peripheral.name
            $0.peripheralIdentifier = peripheral.identifier
        }

        stateLock.lock()
        _peripheralManager = PeripheralManager(
            peripheral: peripheral,
            cgmManager: cgmManager,
            connectCompletion: { [weak self] result in
                self?.finishConnect(result)
            }
        )
        stateLock.unlock()

        logger.debug("Connected to transmitter -> Start discovering services...")
        peripheral.discoverServices([CBUUID.serviceUUID])
    }
}

extension BluetoothManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        logger.debug("State update: \(central.state)")

        switch central.state {
        case .resetting:
            stateLock.lock()
            _peripheral = nil
            _peripheralManager = nil
            let pending = connectCompletions
            connectCompletions.removeAll()
            stateLock.unlock()

            pending.forEach { $0(.unknown(reason: "Bluetooth was resetting")) }

        case .poweredOn:
            ensureConnected { error in
                if let error {
                    self.logger.error("Failed to auto reconnect: \(error.describe)")
                }
            }

        default:
            break
        }
    }

    func centralManager(
        _: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi: NSNumber
    ) {
        stateLock.lock()
        let scanCompletion = self.scanCompletion
        stateLock.unlock()

        guard let name = peripheral.name, let scanCompletion else {
            return
        }

        logger.info("Device found! \(name), \(advertisementData)")
        scanCompletion(ScanItem(name: name, rssi: rssi.intValue, peripheral: peripheral), nil)
    }

    func centralManager(_: CBCentralManager, didConnect peripheral: CBPeripheral) {
        configure(peripheral)
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
              let peripheral = restored.first
        else {
            return
        }

        // The central is not powered on yet; centralManagerDidUpdateState drives
        // ensureConnected, which configures or (re)connects the restored peripheral.
        logger.info("Restored peripheral \(peripheral.name ?? "unknown") state=\(peripheral.state.rawValue)")
        stateLock.lock()
        _peripheral = peripheral
        stateLock.unlock()
    }

    func centralManager(_: CBCentralManager, didDisconnectPeripheral _: CBPeripheral, error: Error?) {
        if let error = error {
            logger.error("Failure during disconnect: \(error.localizedDescription)")
        }

        stateLock.lock()
        let manual = isManualDisconnect
        isManualDisconnect = false
        let manager = _peripheralManager
        _peripheralManager = nil
        stateLock.unlock()

        manager?.cleanup()

        guard let cgmManager = cgmManager else {
            return
        }

        cgmManager.updateState { $0.connectionStatus = .idle }

        // An explicit disconnect must not bounce straight back into a reconnect.
        guard cgmManager.isOnboarded, !manual else {
            return
        }

        // Link dropped unexpectedly: reconnect right away.
        ensureConnected { error in
            if let error = error {
                self.logger.error("Failed to reconnect: \(error.describe)")
                return
            }

            self.logger.info("Reconnect succesfull!")
        }
    }

    func centralManager(_: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        logger.error("Failed to connect to \(peripheral.name ?? "unknown") - error \(error?.localizedDescription ?? "unknown")")

        stateLock.lock()
        let manager = _peripheralManager
        _peripheralManager = nil
        stateLock.unlock()

        manager?.cleanup()

        // Propagate the failure to everyone waiting, then retry with backoff.
        finishConnect(.unknown(reason: "Failed to connect: \(error?.localizedDescription ?? "unknown")"))
        scheduleReconnect()
    }
}