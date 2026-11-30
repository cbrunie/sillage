import CoreBluetooth
import Foundation

/// Recherche, appairage et reconnexion des appareils. Les appareils appairés sont retenus par leur identifiant iOS.
@Observable
final class Bluetooth: NSObject, CBCentralManagerDelegate {
    static let shared = Bluetooth()

    private(set) var isPoweredOn = false
    private(set) var discovered: [CBPeripheral] = []
    /// Marque reconnue à la recherche, d'après le nom annoncé (`peripheral.name` peut être vide à ce moment-là).
    private var discoveredTypes: [UUID: any BluetoothDevice.Type] = [:]
    private(set) var devices: [any BluetoothDevice] = []

    private var central: CBCentralManager!
    /// Appareils appairés : identifiant iOS → nom de la classe (`IGPSportDevice`…).
    private static let savedKey = "bluetooth.devices.v2"
    private var saved: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: Self.savedKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.savedKey) }
    }

    private static func type(named name: String) -> (any BluetoothDevice.Type)? {
        deviceTypes.first { String(describing: $0) == name }
    }

    private static func type(for name: String) -> (any BluetoothDevice.Type)? {
        deviceTypes.first { $0.supports(name: name) }
    }

    override private init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func startScan() {
        discovered = []
        guard isPoweredOn else { return }
        // Pas de filtre par service : les compteurs n'annoncent pas forcément leurs services. On filtre par nom.
        central.scanForPeripherals(withServices: nil)
    }

    func stopScan() { central.stopScan() }

    func add(_ peripheral: CBPeripheral) {
        stopScan()
        guard !devices.contains(where: { $0.peripheral == peripheral }),
              let type = discoveredTypes[peripheral.identifier] else { return }
        saved[peripheral.identifier.uuidString] = String(describing: type)
        devices.append(type.init(peripheral: peripheral))
        central.connect(peripheral)
    }

    func remove(_ device: any Device) {
        guard let device = device as? any BluetoothDevice else { return }
        central.cancelPeripheralConnection(device.peripheral)
        devices.removeAll { $0 === device }
        saved[device.peripheral.identifier.uuidString] = nil
    }

    /// Synchronise les appareils prêts et attend la fin (pour « tirer pour synchroniser »). Une minute au plus.
    func syncAll(_ targets: [any Device]? = nil) async {
        let ready = (targets ?? allDevices).filter(\.isReady)
        for device in ready { device.sync() }
        for _ in 0..<200 {
            try? await Task.sleep(for: .milliseconds(300))
            if ready.allSatisfy({ $0.progress == nil }) { return }
        }
    }

    /// Ce qu'affiche l'app : les vrais appareils, ou ceux de démonstration quand le mode démo est actif.
    var allDevices: [any Device] { Demo.shared.isOn ? Demo.shared.devices : devices }

    private func device(for peripheral: CBPeripheral) -> (any BluetoothDevice)? {
        devices.first { $0.peripheral == peripheral }
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        isPoweredOn = central.state == .poweredOn
        DebugLog.shared.add("Bluetooth", "État \(central.state.rawValue) (5 = allumé), \(saved.count) appareil(s) enregistré(s)")
        guard isPoweredOn else { return }
        let saved = saved
        for peripheral in central.retrievePeripherals(withIdentifiers: saved.keys.compactMap(UUID.init))
        where device(for: peripheral) == nil {
            guard let type = saved[peripheral.identifier.uuidString].flatMap(Self.type(named:)) else { continue }
            devices.append(type.init(peripheral: peripheral))
        }
        DebugLog.shared.add("Bluetooth", "Retrouvés par iOS : \(devices.map(\.name)) — connexion demandée")
        // Une demande de connexion iOS n'expire pas : le compteur se reconnecte dès qu'il est allumé à portée.
        for device in devices { central.connect(device.peripheral) }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? ""
        guard let type = Self.type(for: name), !discovered.contains(peripheral) else { return }
        discoveredTypes[peripheral.identifier] = type
        discovered.append(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        device(for: peripheral)?.didConnect()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard let device = device(for: peripheral) else { return }
        device.didDisconnect()
        central.connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard device(for: peripheral) != nil else { return }
        DebugLog.shared.add("Bluetooth", "Échec de connexion à \(peripheral.name ?? "?") : \(error?.localizedDescription ?? "?")")
        central.connect(peripheral)
    }
}
