import CoreBluetooth
import Foundation
import KawaNavCore

/// A Kawasaki found while looking for bikes to pair.
struct FoundBike: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rssi: Int
}

protocol BikeLinkDelegate: AnyObject {
    func link(_ link: BikeLink, changed state: BikeLink.State)
    func link(_ link: BikeLink, received frame: [UInt8])
    func link(_ link: BikeLink, found bikes: [FoundBike])
    func link(_ link: BikeLink, log line: String)
}

/// GATT client for the Kawasaki BLE5 meter, the iOS side of the Android app's `KawaBle.java`:
/// connect, discover, enable the three notify characteristics, ready. Frames for the dash (arrow,
/// status icons) go in an urgent lane that is served first; a newer frame of the same type replaces
/// one still waiting there. Like Rideology, the next frame goes out only once the meter has
/// confirmed the last one (or after `ackTimeout`): the meter drops a frame that arrives before.
///
/// iOS does the pairing itself: the first write to the meter brings up the system's pairing
/// request. A connect to a known bike has no timeout, so it waits until the ignition is switched on,
/// also in the background (`bluetooth-central` and state restoration). Main thread only.
final class BikeLink: NSObject {

    enum State: Equatable {
        /// Bluetooth is off, or the app may not use it.
        case bluetoothOff, notAllowed
        /// No bike chosen yet.
        case noBike
        /// Looking for bikes to pair.
        case scanning
        /// Waiting for the chosen bike to come in range (ignition on).
        case waiting
        /// Connected, services being read.
        case connecting
        case ready
        /// A dash before BLE5: not supported, not tried again.
        case olderDash
    }

    static let opTimeout: TimeInterval = 3
    static let ackTimeout: TimeInterval = 0.5
    private static let restoreId = "kawanav.central"
    private static let bikeKey = "bikeId"
    private static let bikeNameKey = "bikeName"

    weak var delegate: BikeLinkDelegate?
    private(set) var state: State = .noBike
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var pendingNotifies = 0
    private var found: [UUID: (peripheral: CBPeripheral, bike: FoundBike)] = [:]
    private var discoveries = 0
    /// The rider asked for a scan before Bluetooth was up: it starts then.
    private var scanWanted = false

    /// Normal lane, and the urgent one: at most one frame waiting per frame type (first byte).
    private var queue: [(frame: [UInt8], label: String)] = []
    private var urgent: [(frame: [UInt8], label: String)] = []
    private var busy = false
    private var ackType = -1
    private var written = false
    private var acked = false
    private var timeout: DispatchWorkItem?
    private var lastTx: [Int: [UInt8]] = [:]

    private let serviceId = CBUUID(string: KawaProtocol.service)
    private let writeId = CBUUID(string: KawaProtocol.writeCharacteristic)
    private let notifyIds = KawaProtocol.notifyCharacteristics.map { CBUUID(string: $0) }

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: BikeLink.restoreId])
    }

    /// The bike paired in the app: its name, nil when none is.
    var bikeName: String? {
        UserDefaults.standard.string(forKey: BikeLink.bikeNameKey)
    }

    private var bikeId: UUID? {
        UserDefaults.standard.string(forKey: BikeLink.bikeKey).flatMap { UUID(uuidString: $0) }
    }

    var isReady: Bool { state == .ready }

    /// iOS lets the bike read calls and messages itself ("Share System Notifications" in its Bluetooth settings).
    var sharesNotifications: Bool { peripheral?.ancsAuthorized ?? false }

    // MARK: pairing

    /// Looks for Kawasaki dashes nearby; the ignition has to be on. Results come through the delegate.
    func startScan() {
        scanWanted = true
        guard central.state == .poweredOn else { return }
        found.removeAll()
        delegate?.link(self, found: [])
        central.scanForPeripherals(withServices: nil, options: nil)
        set(.scanning)
    }

    func stopScan() {
        scanWanted = false
        if central.isScanning { central.stopScan() }
        if state == .scanning { set(bikeId == nil ? .noBike : .waiting) }
    }

    /// Makes this the app's bike and connects to it.
    func choose(_ bike: FoundBike) {
        guard let p = found[bike.id]?.peripheral else { return }
        stopScan()
        UserDefaults.standard.set(bike.id.uuidString, forKey: BikeLink.bikeKey)
        UserDefaults.standard.set(bike.name, forKey: BikeLink.bikeNameKey)
        connect(p)
    }

    /// Forgets the app's bike. The pairing itself stays in iOS's Bluetooth settings.
    func forget() {
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        peripheral = nil
        UserDefaults.standard.removeObject(forKey: BikeLink.bikeKey)
        UserDefaults.standard.removeObject(forKey: BikeLink.bikeNameKey)
        reset()
        set(.noBike)
    }

    // MARK: connecting

    /// Connects to the app's bike, waiting until it is in range.
    func connectToBike() {
        guard central.state == .poweredOn, state != .olderDash else { return }
        guard let id = bikeId else {
            set(.noBike)
            return
        }
        if let p = peripheral, p.identifier == id {
            // iOS kept the link, or the wait for it, while the app was not running: go on from there
            if p.state == .connected {
                log("Link restored, discovering services")
                discoveries = 0
                set(.connecting)
                p.discoverServices(nil)
                return
            }
            if p.state == .connecting {
                set(.waiting)
                return
            }
        }
        guard let p = central.retrievePeripherals(withIdentifiers: [id]).first else {
            log("The paired bike is not known to iOS any more: pair it again")
            set(.noBike)
            return
        }
        connect(p)
    }

    private func connect(_ p: CBPeripheral) {
        reset()
        peripheral = p
        p.delegate = self
        discoveries = 0
        log("Connecting to \(p.name ?? "bike"), waiting until it is in range")
        central.connect(p, options: nil)
        set(.waiting)
    }

    private func reset() {
        timeout?.cancel()
        timeout = nil
        queue.removeAll()
        urgent.removeAll()
        busy = false
        writeChar = nil
        pendingNotifies = 0
        lastTx.removeAll()
    }

    private func set(_ s: State) {
        if s == state { return }
        state = s
        delegate?.link(self, changed: s)
    }

    private func log(_ line: String) {
        delegate?.link(self, log: line)
    }

    // MARK: writing

    /// Queues a write (with response) to the meter.
    ///
    /// - Parameter urgent: dash frames (arrow, status icons): sent before requests; replaces a frame
    ///   of the same type that is still waiting.
    @discardableResult
    func write(_ frame: [UInt8], label: String, urgent isUrgent: Bool = false) -> Bool {
        guard state == .ready, writeChar != nil, !frame.isEmpty else { return false }
        if isUrgent {
            urgent.removeAll { $0.frame[0] == frame[0] }
            urgent.append((frame, label))
        } else {
            queue.append((frame, label))
        }
        if !busy { next() }
        return true
    }

    private func next() {
        guard let p = peripheral, let c = writeChar, state == .ready else {
            busy = false
            return
        }
        let item: (frame: [UInt8], label: String)
        if !urgent.isEmpty {
            item = urgent.removeFirst()
        } else if !queue.isEmpty {
            item = queue.removeFirst()
        } else {
            busy = false
            return
        }
        busy = true
        ackType = Int(item.frame[0])
        written = false
        acked = false
        // the app repeats the same frames; only log changes
        if lastTx[ackType] != item.frame {
            log("TX \(item.label): \(KawaProtocol.hex(item.frame))")
            lastTx[ackType] = item.frame
        }
        p.writeValue(Data(item.frame), for: c, type: .withResponse)
        arm(BikeLink.opTimeout)
    }

    private func arm(_ seconds: TimeInterval) {
        timeout?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.opDone() }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func opDone() {
        timeout?.cancel()
        timeout = nil
        busy = false
        next()
    }
}

extension BikeLink: CBCentralManagerDelegate {

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if state == .olderDash { return }
            state = .noBike
            connectToBike()
            if state == .noBike { delegate?.link(self, changed: .noBike) }
            if scanWanted { startScan() }
        case .unauthorized:
            reset()
            set(.notAllowed)
        default:
            reset()
            set(.bluetoothOff)
        }
    }

    /// iOS started the app again for the bike (it came in range while the app was not running).
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let list = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
              let p = list.first(where: { $0.identifier == bikeId }) else { return }
        peripheral = p
        p.delegate = self
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? ""
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map { $0.uuidString }
        let known = KawaProtocol.advertisedServices + [KawaProtocol.service]
        guard name.lowercased().contains("kawasaki") || services.contains(where: { known.contains($0.uppercased()) }) else { return }
        found[peripheral.identifier] = (peripheral, FoundBike(id: peripheral.identifier,
                                                              name: name.isEmpty ? "Kawasaki" : name, rssi: RSSI.intValue))
        delegate?.link(self, found: found.values.map { $0.bike }.sorted { $0.rssi > $1.rssi })
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral == self.peripheral else { return }
        log("Connected, discovering services")
        set(.connecting)
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral == self.peripheral else { return }
        log("Connecting failed: \(error?.localizedDescription ?? "unknown")")
        retry()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral == self.peripheral else { return }
        log("Link lost" + (error.map { ": \($0.localizedDescription)" } ?? ""))
        retry()
    }

    func centralManager(_ central: CBCentralManager, didUpdateANCSAuthorizationFor peripheral: CBPeripheral) {
        guard peripheral == self.peripheral else { return }
        log("iOS shares notifications with the bike: \(sharesNotifications ? "yes" : "no")")
    }

    /// Waits for the bike again: the connect stays pending until it is back in range.
    private func retry() {
        reset()
        guard state != .olderDash, state != .noBike, let p = peripheral, central.state == .poweredOn else { return }
        central.connect(p, options: nil)
        set(.waiting)
    }
}

extension BikeLink: CBPeripheralDelegate {

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        guard let service = services.first(where: { $0.uuid == serviceId }) else {
            // the bike's stack sometimes reports an incomplete list: look again, then decide
            if discoveries < 2 {
                discoveries += 1
                log("Kawasaki BLE5 service not found, discovering again")
                peripheral.discoverServices(nil)
            } else if KawaProtocol.olderDash(services: services.map { $0.uuid.uuidString }) {
                log("Older Kawasaki meter (not BLE5): KawaNav cannot talk to it, not reconnecting")
                set(.olderDash)
                central.cancelPeripheralConnection(peripheral)
            } else {
                log("Kawasaki service still missing: reconnecting")
                central.cancelPeripheralConnection(peripheral)
            }
            return
        }
        peripheral.discoverCharacteristics([writeId] + notifyIds, for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let all = service.characteristics ?? []
        writeChar = all.first { $0.uuid == writeId }
        guard writeChar != nil else {
            log("Write characteristic not found")
            central.cancelPeripheralConnection(peripheral)
            return
        }
        let notifies = all.filter { notifyIds.contains($0.uuid) }
        pendingNotifies = notifies.count
        for c in notifies { peripheral.setNotifyValue(true, for: c) }
        if notifies.isEmpty { becomeReady() }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error { log("Notify on \(characteristic.uuid.uuidString.prefix(8)) failed: \(error.localizedDescription)") }
        guard state == .connecting else { return }
        pendingNotifies -= 1
        if pendingNotifies <= 0 { becomeReady() }
    }

    private func becomeReady() {
        log("Ready, iOS shares notifications with the bike: \(sharesNotifications ? "yes" : "no")")
        set(.ready)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard busy, !written else { return }
        if let error {
            log("Write failed: \(error.localizedDescription)")
            opDone()
        } else if acked {
            opDone()
        } else {
            // iOS delivered the frame; the next one waits for the meter's ACK
            written = true
            arm(BikeLink.ackTimeout)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value, !data.isEmpty else { return }
        let frame = [UInt8](data)
        if busy, BikeFrames.Ack.confirms(frame, type: ackType) {
            if written {
                opDone()
            } else {
                acked = true
            }
        }
        delegate?.link(self, received: frame)
    }
}
