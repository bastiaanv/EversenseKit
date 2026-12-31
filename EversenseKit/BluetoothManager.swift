import CoreBluetooth

/// Owns the CoreBluetooth central and the scan/connect lifecycle. Delegate callbacks
/// arrive on `managerQueue`; mutable state is only touched under `stateLock`, never held
/// across callbacks or `managerQueue.sync` — a callback running on `managerQueue` takes
/// `stateLock`, so syncing onto it would deadlock. Lock order: `stateLock` → `EversenseCGMManager.stateLock`.
final class BluetoothManager: NSObject {
    private let logger = EversenseLogger(category: "BluetoothManager")
    private let managerQueue = DispatchQueue(label: "com.bastiaanv.eversensekit.bluetoothManagerQueue", qos: .unspecified)
    public var cgmManager: EversenseCGMManager?

    /// Assigned in `init` after `super.init` because it takes `self` as its delegate.
    private var centralManager: CBCentralManager!

    private let stateLock = NSLock()
    private var _peripheral: CBPeripheral?
    private var _peripheralManager: PeripheralManager?
    private var scanCompletion: ((ScanItem?, ScanError?) -> Void)?

    /// Pending connect completions, each called exactly once; overlapping `ensureConnected` calls share the list.
    private var connectCompletions: [(ConnectFailure?) -> Void] = []

    /// Suppresses the auto-reconnect that would otherwise follow an explicit disconnect.
    private var isManualDisconnect = false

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

        if let currentPeripheral, currentPeripheral.state == .connected,
           let currentManager, currentManager.isConfigured, !currentManager.needsHandshake
        {
            cgmManager.updateState { $0.connectionStatus = .connected }
            logger.debug("Already connected!")
            completion(nil)
            return
        }

        // Connected but not configured: the pending completions are drained when the PeripheralManager handshake ends.
        if let currentPeripheral, currentPeripheral.state == .connected {
            cgmManager.updateState { $0.connectionStatus = .connecting }
            logger.debug("Connected but not configured -> configuring")
            registerConnectCompletion(completion)
            configure(currentPeripheral)
            return
        }

        cgmManager.updateState { $0.connectionStatus = .connecting }

        // Clear a leftover manual-disconnect flag so an unexpected drop below will auto-reconnect.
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

        // Fail pending connect waiters instead of leaving them dangling.
        pending.forEach { $0(.preconditionFailed(reason: "Disconnected")) }

        manager?.cleanup()

        guard let target else {
            return
        }

        centralManager.cancelPeripheralConnection(target)
    }

    private func registerConnectCompletion(_ completion: @escaping (ConnectFailure?) -> Void) {
        stateLock.lock()
        connectCompletions.append(completion)
        stateLock.unlock()
    }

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

        // Reuse an existing manager for this link instead of restarting discovery under a running handshake.
        if let existing, existing.peripheral.identifier == peripheral.identifier {
            logger.debug("PeripheralManager already active for this peripheral")
            if existing.isConfigured, !existing.needsHandshake {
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

        logger.debug("Device found! \(name), \(advertisementData)")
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

        // The central is not powered on yet; centralManagerDidUpdateState configures or connects it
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

        // Reconnect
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

        finishConnect(.unknown(reason: "Failed to connect: \(error?.localizedDescription ?? "unknown")"))
        scheduleReconnect()
    }
}