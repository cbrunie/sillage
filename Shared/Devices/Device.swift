import CoreBluetooth
import Foundation

/// Un appareil tel que l'affiche Sillage : une classe `@Observable` par marque, plus les appareils de démonstration.
protocol Device: AnyObject, Observable {
    /// Identité stable (sert aux listes et aux personnalisations).
    var identifier: UUID { get }
    var name: String { get }
    /// Texte court affiché tel quel : « Connecté », « Téléchargement… »
    var status: String { get }
    /// Connecté et prêt à synchroniser.
    var isReady: Bool { get }
    var batteryLevel: Int? { get }
    /// Firmware, numéro de série… affichés tels quels.
    var details: KeyValuePairs<String, String?> { get }
    /// `nil` hors synchronisation, sinon de 0 à 1.
    var progress: Double? { get }
    /// Fichiers récupérés (FIT, plongées…), du plus récent au plus ancien. Rangés dans Documents, visibles dans Fichiers.
    var files: [URL] { get }

    func sync()
    /// Retire un fichier supprimé par l'utilisateur de `files` (il n'est pas retéléchargé : l'appareil retient ce qu'il a déjà récupéré).
    func forget(file: URL)
}

/// Un vrai appareil Bluetooth. `Bluetooth` s'occupe de la recherche et de la (re)connexion, la classe de tout le reste
/// (elle est le `CBPeripheralDelegate` de son `CBPeripheral`).
protocol BluetoothDevice: Device {
    /// Reconnaît la marque d'après le nom Bluetooth annoncé.
    static func supports(name: String) -> Bool
    init(peripheral: CBPeripheral)
    var peripheral: CBPeripheral { get }
    func didConnect()
    func didDisconnect()
}

extension BluetoothDevice {
    var identifier: UUID { peripheral.identifier }
}

/// Un compteur dont on gère les réglages et les capteurs (protocole iGPSport ; la démo l'imite).
protocol BikeComputer: Device {
    var settings: [IGPSportPacket.Setting: [Protobuf.Value]] { get }
    func loadSettings()
    func save(_ setting: IGPSportPacket.Setting, _ values: [Protobuf.Value])

    var sensors: [Protobuf.Value] { get }
    var foundSensors: [Protobuf.Value] { get }
    var isSearchingSensors: Bool { get }
    var connectingSensors: Set<String> { get }
    var sensorError: String? { get }
    func loadSensors()
    func searchSensors(_ start: Bool)
    func connect(sensor: Protobuf.Value)
    func delete(sensor: Protobuf.Value)
    func setWheel(of sensor: Protobuf.Value, circumference: Int, automatic: Bool)
    func refreshSensorSummary()
    /// Faux pour les appareils de démo qui ne sont pas des compteurs (montre, ordinateur de plongée).
    var hasBikeFeatures: Bool { get }
}

/// Les marques reconnues, dans l'ordre où on teste leur nom.
let deviceTypes: [any BluetoothDevice.Type] = [IGPSportDevice.self, GarminDevice.self, ShearwaterDevice.self]

/// Dossier d'un appareil dans Documents : `<marque>/<nom de l'appareil>`.
nonisolated func deviceFolder(brand: String, name: String) -> URL {
    URL.documentsDirectory.appending(path: "\(brand)/\(name)", directoryHint: .isDirectory)
}

/// Fichiers d'un dossier, du plus récent au plus ancien (les noms commencent par la date).
func listFiles(in folder: URL, extension ext: String) -> [URL] {
    let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    return urls.filter { $0.pathExtension == ext }.sorted { $0.lastPathComponent > $1.lastPathComponent }
}
