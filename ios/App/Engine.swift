import Foundation
import CoreLocation

/// Talks to the Rust core and keeps the app alive in the background while a location is set.
final class Engine: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var status = "Import your pairing file to start"
    @Published var hasPairing = false
    @Published var started = false
    @Published var active: CLLocationCoordinate2D?
    @Published var host: String = UserDefaults.standard.string(forKey: "host") ?? "10.7.0.1" {
        didSet { UserDefaults.standard.set(host, forKey: "host") }
    }

    private let keeper = CLLocationManager()
    private var timer: Timer?

    var pairingURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("pairing.plist")
    }

    override init() {
        super.init()
        keeper.delegate = self
        keeper.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        keeper.pausesLocationUpdatesAutomatically = false
        adoptLoosePairingFile()
        hasPairing = FileManager.default.fileExists(atPath: pairingURL.path)
        if hasPairing { start() }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.poll() }
    }

    /// A pairing file placed in Documents under any name (e.g. by a computer) is used automatically.
    private func adoptLoosePairingFile() {
        let docs = pairingURL.deletingLastPathComponent()
        guard !FileManager.default.fileExists(atPath: pairingURL.path),
              let items = try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil) else { return }
        if let f = items.first(where: { ["plist", "mobiledevicepairing"].contains($0.pathExtension.lowercased()) }) {
            try? FileManager.default.copyItem(at: f, to: pairingURL)
        }
    }

    func importPairing(from url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        try? FileManager.default.removeItem(at: pairingURL)
        do {
            try FileManager.default.copyItem(at: url, to: pairingURL)
            hasPairing = true
            start()
        } catch {
            status = "Couldn't read that file: \(error.localizedDescription)"
        }
    }

    func start() {
        guard !started else { return }
        status = "Looking for your iPhone's pairing service…"
        PortFinder.find { [weak self] port in self?.begin(port ?? 0) }
    }

    /// Looks the port up again (it can change after a restart) and hands it to the core.
    func refreshPort() {
        PortFinder.find { port in if let port { sm_set_port(port) } }
    }

    private func begin(_ port: UInt16) {
        guard !started else { return }
        let r = sm_start(pairingURL.path, host, port)
        switch r {
        case 0, 3: started = true; status = "Ready. Pick a place."
        case 1: status = "That pairing file isn't valid. Make a new one with SpoofMe on your computer."
        case 2: status = "The tunnel address isn't valid."
        default: status = "Couldn't start (\(r))."
        }
    }

    func set(_ c: CLLocationCoordinate2D) {
        guard started else { return }
        if status.hasPrefix("Can't connect") { refreshPort() }
        sm_set(c.latitude, c.longitude)
        active = c
        keepAlive(true)
    }

    func clear() {
        guard started else { return }
        sm_clear()
        active = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            if self?.active == nil { self?.keepAlive(false) }
        }
    }

    private func keepAlive(_ on: Bool) {
        if on {
            if keeper.authorizationStatus == .notDetermined { keeper.requestAlwaysAuthorization() }
            keeper.allowsBackgroundLocationUpdates = true
            keeper.showsBackgroundLocationIndicator = true
            keeper.startUpdatingLocation()
        } else {
            keeper.stopUpdatingLocation()
            keeper.allowsBackgroundLocationUpdates = false
        }
    }

    private func poll() {
        guard started, let p = sm_status() else { return }
        let s = String(cString: p)
        sm_free(p)
        if s != status { status = s }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
