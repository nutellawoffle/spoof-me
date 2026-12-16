import Foundation
import CryptoKit
import Security

/// Same membership as the computer app: one free day per device, then $9/month or
/// $49.99/year bought on spoofme.net. The trial clock and purchases live on the
/// SpoofMe server; if it can't be reached, the app keeps working on what it last knew.
final class Membership: ObservableObject {
    enum Kind: Equatable {
        case checking
        case trial(ends: Date)
        case member(plan: String, ends: Date?)
        case expired
    }

    @Published var kind: Kind = .checking
    @Published var offline = false

    private static let site = "https://spoofme.net"
    private static let defaultAPI = "https://spoofme-api.toxxicadi.workers.dev"
    private static let trial: TimeInterval = 24 * 3600
    private static let grace: TimeInterval = 3 * 24 * 3600
    private let store = UserDefaults.standard

    let device: String = Membership.makeDeviceID()

    var allowed: Bool {
        switch kind {
        case .checking, .trial, .member: return true
        case .expired: return false
        }
    }

    init() {
        if store.object(forKey: "m.firstRun") == nil { store.set(Date().timeIntervalSince1970, forKey: "m.firstRun") }
        decide()
        refresh(force: true)
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.decide() }
    }

    // MARK: Server

    private func apiBase() async -> String {
        if let a = store.string(forKey: "m.api"), Date().timeIntervalSince1970 - store.double(forKey: "m.apiAt") < 6 * 3600 { return a }
        if let u = URL(string: Membership.site + "/config.json"),
           let res = try? await URLSession.shared.data(from: u),
           let j = try? JSONSerialization.jsonObject(with: res.0) as? [String: Any], let a = j["api"] as? String {
            store.set(a, forKey: "m.api"); store.set(Date().timeIntervalSince1970, forKey: "m.apiAt")
            return a
        }
        return store.string(forKey: "m.api") ?? Membership.defaultAPI
    }

    func refresh(force: Bool = false) {
        let now = Date().timeIntervalSince1970
        guard force || now - store.double(forKey: "m.checkedAt") > 300 else { decide(); return }
        Task {
            let base = await apiBase()
            var req = URLRequest(url: URL(string: base + "/v1/status?device=" + device)!, timeoutInterval: 10)
            req.setValue("SpoofMe-iOS", forHTTPHeaderField: "User-Agent")
            if let res = try? await URLSession.shared.data(for: req), (res.1 as? HTTPURLResponse)?.statusCode == 200,
               let j = try? JSONSerialization.jsonObject(with: res.0) as? [String: Any], j["trial_ends"] != nil {
                let d = res.0
                store.set(d, forKey: "m.server")
                store.set(Date().timeIntervalSince1970, forKey: "m.checkedAt")
                let srvNow = (j["now"] as? Double) ?? Date().timeIntervalSince1970
                store.set(srvNow - Date().timeIntervalSince1970, forKey: "m.offset")
            }
            await MainActor.run { self.decide() }
        }
    }

    private func decide() {
        let now = Date().timeIntervalSince1970
        let checked = store.double(forKey: "m.checkedAt")
        var server: [String: Any]?
        if let d = store.data(forKey: "m.server") { server = try? JSONSerialization.jsonObject(with: d) as? [String: Any] }
        let fresh = server != nil && now - checked < Membership.grace
        offline = server == nil || now - checked > 900

        if fresh, let m = server?["member"] as? [String: Any], (m["active"] as? Bool) == true {
            let ends = (m["ends_at"] as? Double).map { Date(timeIntervalSince1970: $0) }
            set(.member(plan: (m["plan"] as? String) ?? "month", ends: ends))
            return
        }
        let trialEnds: Double
        if fresh, let te = server?["trial_ends"] as? Double {
            trialEnds = te - store.double(forKey: "m.offset")
        } else {
            trialEnds = store.double(forKey: "m.firstRun") + Membership.trial
        }
        set(trialEnds > now ? .trial(ends: Date(timeIntervalSince1970: trialEnds)) : .expired)
    }

    private func set(_ k: Kind) { if k != kind { kind = k } }

    /// Unlocks this iPhone with the code from the receipt (txn_… or sub_…). Returns an error, or nil.
    func claim(_ raw: String) async -> String? {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return "Paste the code from your receipt email." }
        let base = await apiBase()
        var req = URLRequest(url: URL(string: base + "/v1/claim")!, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["device": device, "code": code])
        guard let res = try? await URLSession.shared.data(for: req) else {
            return "Couldn't reach SpoofMe. Check your internet and try again."
        }
        let (d, r) = res
        let j = (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        if (r as? HTTPURLResponse)?.statusCode == 200, (j["ok"] as? Bool) == true {
            store.set(0, forKey: "m.checkedAt")
            refresh(force: true)
            return nil
        }
        let msg = (j["error"] as? String) ?? "That code didn't work. Check it and try again."
        return msg.replacingOccurrences(of: "computers", with: "devices")
    }

    func buyURL(_ plan: String) -> URL {
        URL(string: "\(Membership.site)/buy?device=\(device)&plan=\(plan)")!
    }

    // MARK: Device ID (kept in the Keychain, so deleting the app doesn't reset it)

    private static func makeDeviceID() -> String {
        let service = "net.spoofme.ios", account = "device"
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let d = out as? Data,
           let s = String(data: d, encoding: .utf8), s.count >= 12 {
            return s
        }
        let digest = SHA256.hash(data: Data(("spoofme-ios:" + UUID().uuidString).utf8))
        let id = "i" + String(digest.map { String(format: "%02x", $0) }.joined().prefix(31))
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                  kSecAttrAccount as String: account, kSecValueData as String: Data(id.utf8),
                                  kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        SecItemAdd(add as CFDictionary, nil)
        return id
    }
}

/// When this copy of the app stops opening (free Apple IDs sign apps for 7 days).
enum AppExpiry {
    static let date: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"), let end = text.range(of: "</plist>") else { return nil }
        let xml = String(text[start.lowerBound..<end.upperBound])
        guard let plist = try? PropertyListSerialization.propertyList(from: Data(xml.utf8), format: nil) as? [String: Any] else { return nil }
        return plist["ExpirationDate"] as? Date
    }()

    static var daysLeft: Int? {
        guard let d = date else { return nil }
        return max(0, Int(ceil(d.timeIntervalSinceNow / 86400)))
    }
}
