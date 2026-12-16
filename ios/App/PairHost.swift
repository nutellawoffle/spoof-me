import Foundation
import SwiftUI
import UIKit
import UserNotifications

/// On-device pairing (iOS 27 and later). SpoofMe shows up in
/// Settings › Privacy & Security › Developer Mode as "Pair with SpoofMe";
/// the owner taps it and types the 6-digit code SpoofMe shows.
final class PairHost: NSObject, NetServiceDelegate, UNUserNotificationCenterDelegate {
    enum Phase: Int { case idle = 0, waiting, connected, pin, paired, error, stopped }

    static var supported: Bool { ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 }

    private var service: NetService?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var shownPin = ""
    var published = false

    /// Starts listening and advertising. Returns an error message, or nil.
    func start(path: String) -> String? {
        stop()
        let port = path.withCString { p in "SpoofMe".withCString { n in sm_host_start(p, n) } }
        guard port > 0 else { return PairHost.read(sm_host_text()) }
        let id = PairHost.read(sm_host_identifier())
        var txt: [String: Data] = [:]
        for line in PairHost.read(sm_host_txt()).split(separator: "\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            txt[String(line[..<eq])] = Data(line[line.index(after: eq)...].utf8)
        }
        let s = NetService(domain: "local.", type: "_remotepairing-pairable-host._tcp.", name: id, port: Int32(port))
        s.setTXTRecord(NetService.data(fromTXTRecord: txt))
        s.includesPeerToPeer = true
        s.delegate = self
        s.publish()
        service = s
        published = false
        shownPin = ""
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        return nil
    }

    /// Stops advertising and listening.
    func stop() {
        sm_host_stop()
        finish()
    }

    /// Stops advertising (after pairing ended by itself).
    func finish() {
        service?.stop()
        service = nil
        published = false
        clearNotification()
        endBackground()
    }

    var phase: Phase { Phase(rawValue: Int(sm_host_phase())) ?? .error }
    var text: String { PairHost.read(sm_host_text()) }
    var pin: String { PairHost.read(sm_host_pin()) }

    /// Shows the code as a notification too, since the owner is in Settings when it appears.
    func showPin(_ pin: String) {
        guard !pin.isEmpty, pin != shownPin else { return }
        shownPin = pin
        let c = UNMutableNotificationContent()
        c.title = "SpoofMe pairing code: \(pin)"
        c.body = "Type \(pin) on the Pair with SpoofMe screen."
        c.sound = .default
        if #available(iOS 15.0, *) { c.interruptionLevel = .timeSensitive }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "spoofme-pin", content: c, trigger: nil))
    }

    func clearNotification() {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: ["spoofme-pin"])
        center.removePendingNotificationRequests(withIdentifiers: ["spoofme-pin"])
    }

    /// Extra time while the owner is in Settings (location keep-alive does the rest).
    func enterBackground() {
        guard service != nil, bgTask == .invalid else { return }
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "Pairing") { [weak self] in self?.endBackground() }
    }

    func endBackground() {
        if bgTask != .invalid {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
    }

    // NetServiceDelegate
    func netServiceDidPublish(_ sender: NetService) { published = true }
    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) { published = false }

    // Show the code banner even while SpoofMe is open.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    static func read(_ p: UnsafeMutablePointer<CChar>?) -> String {
        guard let p else { return "" }
        let s = String(cString: p)
        sm_free(p)
        return s
    }
}

/// The pairing screen: used in the Fix sheet and in Settings.
struct PairView: View {
    @EnvironmentObject var engine: Engine
    var importFile: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !PairHost.supported {
                older
            } else if engine.pairing {
                active
            } else {
                start
            }
        }
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 18) {
            PairSteps(list: ["Tap Pair this iPhone below and allow Local Network and Notifications if asked.",
                             "Open Settings › Privacy & Security › Developer Mode and scroll down.",
                             "Tap Pair with SpoofMe and type the 6-digit code SpoofMe shows (it also appears as a notification).",
                             "Come back to SpoofMe. Done, you only do this once."])
            if engine.pairPhase == .error || engine.pairPhase == .stopped, !engine.pairText.isEmpty {
                Text(engine.pairText).font(.footnote).foregroundStyle(Color.warn)
            }
            BigButton(title: engine.hasPairing ? "Pair this iPhone again" : "Pair this iPhone", icon: "link", style: .primary) {
                engine.pairOnDevice(); Haptic.tap()
            }
            importLink
        }
    }

    private var active: some View {
        VStack(alignment: .leading, spacing: 18) {
            if engine.pairPin.isEmpty {
                PairSteps(list: ["Open the Settings app (swipe up and switch to it, or open it from your Home Screen).",
                                 "Go to Privacy & Security › Developer Mode and scroll to the bottom.",
                                 "Tap Pair with SpoofMe.",
                                 "SpoofMe then shows a code here and as a notification. Type it in Settings."])
                HStack(spacing: 10) {
                    ProgressView()
                    Text(engine.pairText).font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                VStack(spacing: 8) {
                    Text("Type this code on your iPhone").font(.headline)
                    Text(engine.pairPin.map(String.init).joined(separator: " "))
                        .font(.system(size: 44, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(Color.mint2)
                        .textSelection(.enabled)
                    Text("In Settings › Developer Mode › Pair with SpoofMe").font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(20)
                .background(Color.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            Button(role: .cancel) { engine.stopPairing() } label: {
                Text("Cancel pairing").font(.footnote.weight(.semibold))
            }
        }
    }

    /// iOS 26 and older can't pair on the iPhone itself, so a pairing file from a computer is needed once.
    private var older: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Pairing right on the iPhone needs iOS 27 or later. This iPhone is on iOS \(UIDevice.current.systemVersion), so make the pairing once on your computer:")
                .font(.callout)
            PairSteps(list: ["On your computer, open iloader and plug your iPhone in.",
                             "Open Pairing File › Export (or Manage Pairing File) and save the file.",
                             "Send it to your iPhone with AirDrop, Files or email.",
                             "Tap Import pairing file below and pick it. Done, you only do this once."])
            BigButton(title: "Import pairing file", icon: "doc.badge.plus", style: .primary) { importFile() }
            Text("Or update this iPhone to iOS 27 to pair without a computer.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var importLink: some View {
        Button { importFile() } label: {
            Label("Have a pairing file from iloader? Import it", systemImage: "doc.badge.plus").font(.footnote.weight(.semibold))
        }
    }
}

struct PairSteps: View {
    let list: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(list.enumerated()), id: \.offset) { pair in
                HStack(alignment: .top, spacing: 12) {
                    Text("\(pair.offset + 1)").font(.footnote.weight(.bold)).foregroundStyle(Color.ink)
                        .frame(width: 24, height: 24).background(Color.mint2, in: Circle())
                    Text(pair.element).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
