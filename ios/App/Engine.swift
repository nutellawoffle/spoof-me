import Foundation
import CoreLocation
import MapKit
import Combine
import UIKit

/// Connection to this iPhone's developer services, plus teleport and travel.
final class Engine: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum Conn: Int {
        case notStarted = 0, connecting, connected, spoofing, error, needsDeveloperMode, needsImage, badPairing, awaitingTrust

        var ok: Bool { self == .connected || self == .spoofing }
    }

    @Published var conn: Conn = .notStarted
    @Published var status = "Pair SpoofMe with this iPhone to start"
    @Published var hasPairing = false
    @Published var active: CLLocationCoordinate2D?
    @Published var trip: Trip?
    /// Which app makes the on-device tunnel: "localdevvpn" or "wireguard".
    @Published var tunnelApp: String = UserDefaults.standard.string(forKey: "tunnelApp") ?? "localdevvpn" {
        didSet { UserDefaults.standard.set(tunnelApp, forKey: "tunnelApp") }
    }
    var tunnelName: String { tunnelApp == "wireguard" ? "WireGuard" : "LocalDevVPN" }

    static let wireGuardConfig = """
    [Interface]
    PrivateKey = WCK7xj+wOkk2cpIw4BVh1CZG78hcxVM1+BPL7g4vTmM=
    Address = 10.7.0.0/32

    [Peer]
    PublicKey = +r7t7r7wJvd3Rg/oRXeSNcKOuARMBGTGwKZgqatIsVo=
    AllowedIPs = 10.7.0.1/32
    Endpoint = 127.0.0.1:51820
    """

    /// SpoofMe.conf in SpoofMe's Documents folder, ready to share to the WireGuard app.
    var wireGuardFile: URL {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("SpoofMe.conf")
        if !FileManager.default.fileExists(atPath: u.path) { try? Engine.wireGuardConfig.write(to: u, atomically: true, encoding: .utf8) }
        return u
    }

    @Published var host: String = UserDefaults.standard.string(forKey: "host") ?? "10.7.0.1" {
        didSet { UserDefaults.standard.set(host, forKey: "host") }
    }

    private let keeper = CLLocationManager()
    private var poller: Timer?
    private var mover: Timer?
    private var started = false
    private var lastPortLookup = Date.distantPast
    let ddi = DeveloperImage()
    private var ddiWatch: AnyCancellable?

    var pairingURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("pairing.plist")
    }

    override init() {
        super.init()
        sm_wg_start()   // loopback peer for the WireGuard option; harmless otherwise
        keeper.delegate = self
        keeper.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        keeper.pausesLocationUpdatesAutomatically = false
        if let lat = UserDefaults.standard.object(forKey: "activeLat") as? Double,
           let lon = UserDefaults.standard.object(forKey: "activeLon") as? Double {
            active = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        adoptLoosePairingFile()
        hasPairing = FileManager.default.fileExists(atPath: pairingURL.path)
        ddiWatch = ddi.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        ddi.onReady = { [weak self] in self?.poke() }
        ddi.fetchIfNeeded()
        if hasPairing { start() }
        poller = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.poll() }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.pairing else { return }
            self.pairer.enterBackground()
        }
    }

    // MARK: Pairing file

    /// A pairing file placed in Documents under any name (e.g. through Finder) is used automatically.
    private func adoptLoosePairingFile() {
        let docs = pairingURL.deletingLastPathComponent()
        guard !FileManager.default.fileExists(atPath: pairingURL.path),
              let items = try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil) else { return }
        if let f = items.first(where: { ["plist", "mobiledevicepairing", "pairing"].contains($0.pathExtension.lowercased()) }) {
            try? FileManager.default.copyItem(at: f, to: pairingURL)
        }
    }

    func importPairing(from url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), data.count > 20 else {
            status = "Couldn't read that file. Pick the pairing file you exported from iloader."
            return
        }
        try? FileManager.default.removeItem(at: pairingURL)
        do {
            try data.write(to: pairingURL)
            hasPairing = true
            if started {
                status = "New pairing file saved. Close SpoofMe fully and open it again to use it."
            } else {
                start()
            }
        } catch {
            status = "Couldn't save that file: \(error.localizedDescription)"
        }
    }

    // MARK: On-device pairing (iOS 27+)

    let pairer = PairHost()
    @Published var pairPhase: PairHost.Phase = .idle
    @Published var pairPin = ""
    @Published var pairText = ""
    var pairing: Bool { [.waiting, .connected, .pin].contains(pairPhase) }

    /// Makes SpoofMe show up as "Pair with SpoofMe" in Settings › Developer Mode.
    func pairOnDevice(fresh: Bool = false) {
        PortFinder.find(timeout: 1) { _ in }   // asks for Local Network access if needed
        if let err = pairer.start(path: pairingURL.path) {
            pairPhase = .error
            pairText = err.isEmpty ? "Couldn't start pairing. Allow Local Network for SpoofMe in Settings › Apps › SpoofMe." : err
            return
        }
        pairPhase = .waiting
        pairPin = ""
        pairText = pairer.text
        keepAlive(true)
    }

    func stopPairing() {
        pairer.stop()
        pairPhase = .idle
        pairPin = ""
        if active == nil { keepAlive(false) }
    }

    private func pollPairing() {
        let p = pairer.phase
        let pin = pairer.pin
        let text = pairer.text
        if pin != pairPin { pairPin = pin; if !pin.isEmpty { pairer.showPin(pin); Haptic.tap() } }
        if text != pairText { pairText = text }
        guard p != pairPhase else { return }
        pairPhase = p
        switch p {
        case .paired:
            pairer.finish()
            Haptic.success()
            hasPairing = true
            if active == nil { keepAlive(false) }
            if started { refreshPort(); sm_connect() } else { start() }
        case .error, .stopped:
            pairer.finish()
            if active == nil { keepAlive(false) }
        default: break
        }
    }

    // MARK: Connection

    func start() {
        guard !started else { return }
        conn = .connecting
        status = "Looking for your iPhone…"
        PortFinder.find { [weak self] port in self?.begin(port ?? 0) }
    }

    private func begin(_ port: UInt16) {
        guard !started else { return }
        lastPortLookup = Date()
        let r = sm_start(pairingURL.path, host, port)
        switch r {
        case 0, 3:
            started = true
            ddi.folder.path.withCString { sm_set_ddi_dir($0) }
            sm_connect()
            if let a = active { sm_set(a.latitude, a.longitude); keepAlive(true) }
        case 1:
            conn = .badPairing
            status = "That pairing file isn't valid. Pair this iPhone again or import a new file."
        case 2:
            conn = .error
            status = "The tunnel address in Settings isn't valid."
        default:
            conn = .error
            status = "Couldn't start (\(r))."
        }
    }

    /// Try again now (after the user fixed something, or the app came back to the front).
    func wake() {
        guard hasPairing else { return }
        if !started { start(); return }
        if !conn.ok { refreshPort() }
        poke()
    }

    private func poke() {
        guard started else { return }
        sm_connect()
    }

    /// The pairing service port can change after LocalDevVPN or the iPhone restarts.
    func refreshPort() {
        guard Date().timeIntervalSince(lastPortLookup) > 8 else { return }
        lastPortLookup = Date()
        PortFinder.find { port in if let port { sm_set_port(port) } }
    }

    private func poll() {
        if pairPhase != .idle && pairPhase != .paired { pollPairing() }
        guard started else { return }
        if let p = sm_status() {
            let s = String(cString: p)
            sm_free(p)
            if s != status { status = s }
        }
        let c = Conn(rawValue: Int(sm_state())) ?? .error
        if c != conn { conn = c }
        if !hasPairing, FileManager.default.fileExists(atPath: pairingURL.path) { hasPairing = true }
        if c == .error { refreshPort() }
    }

    // MARK: Teleport

    func set(_ c: CLLocationCoordinate2D) {
        stopTrip(keepPosition: false)
        apply(c)
    }

    private func apply(_ c: CLLocationCoordinate2D) {
        active = c
        UserDefaults.standard.set(c.latitude, forKey: "activeLat")
        UserDefaults.standard.set(c.longitude, forKey: "activeLon")
        if started { sm_set(c.latitude, c.longitude) } else { start() }
        keepAlive(true)
    }

    func clear() {
        stopTrip(keepPosition: false)
        active = nil
        UserDefaults.standard.removeObject(forKey: "activeLat")
        UserDefaults.standard.removeObject(forKey: "activeLon")
        if started { sm_clear() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            if self?.active == nil { self?.keepAlive(false) }
        }
    }

    // MARK: Travel

    struct Trip {
        var path: [CLLocationCoordinate2D]      // one point per second of travel
        var line: [CLLocationCoordinate2D]      // the route, for drawing
        var index = 0
        var paused = false
        var loop = false
        var forward = true
        var speedKmh: Double
        var name: String

        var progress: Double { path.count > 1 ? Double(index) / Double(path.count - 1) : 1 }
        var secondsLeft: Int { forward ? path.count - 1 - index : index }
        var done: Bool { !loop && index >= path.count - 1 }
    }

    enum RouteKind { case walk, drive, straight }

    /// Plans a trip and starts moving. Returns an error message, or nil.
    func startTrip(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D, speedKmh: Double,
                   route: RouteKind, loop: Bool, name: String) async -> String? {
        var line = [a, b]
        if route != .straight {
            let req = MKDirections.Request()
            req.source = MKMapItem(placemark: MKPlacemark(coordinate: a))
            req.destination = MKMapItem(placemark: MKPlacemark(coordinate: b))
            req.transportType = route == .walk ? .walking : .automobile
            if let r = try? await MKDirections(request: req).calculate(), let best = r.routes.first {
                let poly = best.polyline
                var pts = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: poly.pointCount)
                poly.getCoordinates(&pts, range: NSRange(location: 0, length: poly.pointCount))
                if pts.count >= 2 { line = pts }
            }
        }
        let path = Engine.resample(line, speedKmh: speedKmh)
        guard path.count >= 2 else { return "Those two places are too close together." }
        await MainActor.run {
            self.mover?.invalidate()
            self.trip = Trip(path: path, line: line, loop: loop, speedKmh: speedKmh, name: name)
            self.apply(path[0])
            self.mover = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.step() }
        }
        return nil
    }

    private func step() {
        guard var t = trip, !t.paused else { return }
        if t.forward {
            if t.index < t.path.count - 1 { t.index += 1 }
            else if t.loop { t.forward = false; t.index -= 1 }
        } else {
            if t.index > 0 { t.index -= 1 }
            else { t.forward = true; t.index += 1 }
        }
        trip = t
        apply(t.path[t.index])
        if t.done {
            mover?.invalidate(); mover = nil
            Haptic.success()
        }
    }

    func pauseTrip(_ paused: Bool) { trip?.paused = paused }

    func stopTrip(keepPosition: Bool = true) {
        mover?.invalidate(); mover = nil
        trip = nil
        _ = keepPosition // the last point stays set either way; "Real location" clears it
    }

    /// Points along `line`, one per second at the given speed.
    static func resample(_ line: [CLLocationCoordinate2D], speedKmh: Double) -> [CLLocationCoordinate2D] {
        let mps = max(0.3, speedKmh / 3.6)
        var out: [CLLocationCoordinate2D] = [line[0]]
        var carry = 0.0
        for (p, q) in zip(line, line.dropFirst()) {
            let d = CLLocation(latitude: p.latitude, longitude: p.longitude)
                .distance(from: CLLocation(latitude: q.latitude, longitude: q.longitude))
            guard d > 0 else { continue }
            var pos = mps - carry
            while pos <= d {
                let f = pos / d
                out.append(CLLocationCoordinate2D(latitude: p.latitude + (q.latitude - p.latitude) * f,
                                                  longitude: p.longitude + (q.longitude - p.longitude) * f))
                pos += mps
                if out.count > 200_000 { return out }
            }
            carry = d - (pos - mps)
        }
        if let last = line.last { out.append(last) }
        return out
    }

    // MARK: Background

    /// Keeps SpoofMe running in the background so the location keeps being re-sent.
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

    var backgroundAllowed: Bool {
        keeper.authorizationStatus == .authorizedAlways || keeper.authorizationStatus == .authorizedWhenInUse
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

/// Downloads Apple's developer image once. iOS forgets it on every restart, and the core
/// mounts it again from these files.
final class DeveloperImage: ObservableObject {
    @Published var ready = false
    @Published var failed = false
    var onReady: (() -> Void)?

    private static let base = "https://github.com/doronz88/DeveloperDiskImage/raw/refs/heads/main/PersonalizedImages/Xcode_iOS_DDI_Personalized/"
    private static let files = ["BuildManifest.plist", "Image.dmg.trustcache", "Image.dmg"]

    let folder: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DeveloperImage")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    private var have: Bool {
        DeveloperImage.files.allSatisfy { f in
            let p = folder.appendingPathComponent(f).path
            let size = ((try? FileManager.default.attributesOfItem(atPath: p))?[.size] as? NSNumber)?.intValue ?? 0
            return size > 0
        }
    }

    func fetchIfNeeded() {
        if have { ready = true; return }
        failed = false
        Task {
            do {
                for f in DeveloperImage.files {
                    let dest = folder.appendingPathComponent(f)
                    if FileManager.default.fileExists(atPath: dest.path) { continue }
                    let (tmp, resp) = try await URLSession.shared.download(from: URL(string: DeveloperImage.base + f)!)
                    guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.moveItem(at: tmp, to: dest)
                }
                await MainActor.run { self.ready = true; self.onReady?() }
            } catch {
                await MainActor.run { self.failed = true }
            }
        }
    }
}
