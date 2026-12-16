import SwiftUI

struct Guide: Identifiable, Hashable {
    let id: String
    let title: String
    let icon: String
    let color: Color
    let intro: String
    let steps: [String]
    var note: String? = nil
}

enum Guides {
    static let howItWorks = Guide(
        id: "how", title: "How SpoofMe works", icon: "sparkles", color: .mint2,
        intro: "SpoofMe uses the location tool built into iOS for app developers. It's the same feature Xcode uses, so nothing is hacked or jailbroken.",
        steps: [
            "LocalDevVPN (or WireGuard) makes a private tunnel that stays inside your iPhone. SpoofMe uses it to reach your iPhone's developer tools without a computer. None of your internet traffic goes through it.",
            "Pairing (you tap Allow once) is the key that lets SpoofMe use those tools. It stays on your iPhone.",
            "When you set a location, every app sees it: Maps, Find My, Snapchat, games and so on.",
            "Keep SpoofMe running in the background. If you swipe it away in the app switcher, your real location comes back.",
            "Tap Real Location anytime to go back. Restarting your iPhone also brings it back."
        ],
        note: "SpoofMe only talks to the internet to check your membership and, after a restart, to download Apple's developer image.")

    static let firstSetup = Guide(
        id: "setup", title: "First-time setup", icon: "list.number", color: .ghost,
        intro: "You need a computer once, for about 10 minutes. After that, SpoofMe works on its own.",
        steps: [
            "On your iPhone, open Settings › Privacy & Security › Developer Mode, turn it on and restart. Then tap Turn On.",
            "Install LocalDevVPN from the App Store, open it, tap Connect and allow the VPN. Not in your App Store? Use WireGuard instead: Settings › Tunnel app in SpoofMe shows how.",
            "On your computer, download iloader from iloader.app. On Windows, also install iTunes from Apple.",
            "Download SpoofMe for iPhone from spoofme.net/how-to (iPhone tab).",
            "Plug your iPhone in with a cable, open iloader and sign in with an Apple ID. A free one works. Apple may ask you to tap Allow on your iPhone.",
            "Pick your iPhone in iloader, choose Import IPA and select SpoofMe-iPhone.ipa.",
            "On your iPhone, open Settings › General › VPN & Device Management, tap your Apple ID and tap Trust.",
            "iOS 27 or later: open SpoofMe, tap Pair this iPhone, then in Settings › Privacy & Security › Developer Mode tap Pair with SpoofMe and type the code SpoofMe shows. Done!",
            "iOS 26 or older: in iloader open Pairing File › Export (with the iPhone still plugged in), send the file to your iPhone and tap Import pairing file in SpoofMe."
        ],
        note: "Use the same Apple ID every time you refresh SpoofMe.")

    static let refresh = Guide(
        id: "refresh", title: "Every 7 days: refresh the app", icon: "arrow.clockwise", color: .warn,
        intro: "Apple only lets apps installed with a free Apple ID run for 7 days. Refreshing takes about a minute and keeps everything: your places, settings and pairing file.",
        steps: [
            "Plug your iPhone into your computer and open iloader.",
            "Sign in with the same Apple ID you used before.",
            "Pick your iPhone, choose Import IPA and select the newest SpoofMe-iPhone.ipa from spoofme.net.",
            "Wait for it to finish. SpoofMe now works for another 7 days."
        ],
        note: "Already expired? Nothing is lost. Do the same steps. With a paid Apple Developer account, SpoofMe lasts a whole year. Free Apple IDs can have up to 3 sideloaded apps at once.")

    static let notConnected = Guide(
        id: "connect", title: "If it says Not connected", icon: "wifi.exclamationmark", color: .warn,
        intro: "SpoofMe needs these to be true. Go down the list:",
        steps: [
            "Your tunnel is on: LocalDevVPN connected, or the SpoofMe tunnel switched on in WireGuard. The VPN icon should show at the top of your screen.",
            "You're on Wi-Fi or mobile data. Airplane Mode with no Wi-Fi can stop the tunnel.",
            "Local Network is allowed: Settings › Apps › SpoofMe › Local Network on.",
            "Developer Mode is on: Settings › Privacy & Security › Developer Mode.",
            "Close SpoofMe from the app switcher and open it again.",
            "Still stuck? Restart your iPhone, turn your tunnel on, then open SpoofMe while online.",
            "If it says the pairing was refused, pair this iPhone again (see below)."
        ])

    static let afterRestart = Guide(
        id: "restart", title: "After restarting your iPhone", icon: "restart", color: .mint2,
        intro: "A restart clears your fake location and Apple's developer image. SpoofMe sets it all up again by itself.",
        steps: [
            "Turn your tunnel on again (LocalDevVPN › Connect, or WireGuard › SpoofMe). It doesn't always reconnect after a restart.",
            "Open SpoofMe while you're online. The first connection after a restart takes about 20 seconds while it prepares your iPhone.",
            "Set your location again."
        ])

    static let pairing = Guide(
        id: "pairing", title: "Pair this iPhone again", icon: "key.fill", color: .ghost,
        intro: "Pair again after updating iOS, after resetting \"Location & Privacy\", or if SpoofMe says the pairing was refused.",
        steps: [
            "iOS 27 or later: in SpoofMe, open Settings › Pair this iPhone again and tap the button.",
            "Open Settings › Privacy & Security › Developer Mode, scroll down and tap Pair with SpoofMe.",
            "Type the 6-digit code SpoofMe shows (it also appears as a notification).",
            "iOS 26 or older: use iloader on your computer instead (Pairing File › Export), send the file to your iPhone and tap Import a pairing file in SpoofMe's Settings."
        ],
        note: "The pairing gives SpoofMe access to your iPhone's developer tools. It stays on your iPhone. Never share a pairing file with anyone, including support.")

    static let membership = Guide(
        id: "membership", title: "Membership & billing", icon: "creditcard.fill", color: .mint2,
        intro: "Every new device gets 24 hours free, no card needed.",
        steps: [
            "After that, SpoofMe costs $9 a month or $49.99 a year (₹499 or ₹3,499 in India).",
            "One membership works on up to 3 devices: computers and iPhones together.",
            "Already a member on your computer? Tap Enter code and paste the code from your receipt email. It starts with txn_ or sub_.",
            "Buying on your iPhone unlocks it by itself. Come back to SpoofMe after paying.",
            "Cancel or ask for a refund anytime at spoofme.net/refunds."
        ])

    static let tunnel = Guide(
        id: "tunnel", title: "LocalDevVPN or WireGuard", icon: "network", color: .ghost,
        intro: "SpoofMe needs one free tunnel app. LocalDevVPN is the simplest. If it isn't in your country's App Store, WireGuard works too.",
        steps: [
            "LocalDevVPN: get it from the App Store, open it, tap Connect and allow the VPN.",
            "WireGuard: get WireGuard from the App Store.",
            "In SpoofMe, open Settings › Tunnel app, choose WireGuard and tap Add the SpoofMe tunnel to WireGuard.",
            "Pick WireGuard in the share sheet (or save SpoofMe.conf to Files and import it in WireGuard with + › Create from file or archive).",
            "In WireGuard, switch on SpoofMe. Keep SpoofMe running in the background."
        ],
        note: "Neither app sends your internet traffic anywhere. The tunnel only lets SpoofMe talk to your own iPhone.")

    static let all = [howItWorks, firstSetup, tunnel, refresh, notConnected, afterRestart, pairing, membership]
}

struct GuideView: View {
    let guide: Guide
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: guide.icon).font(.system(size: 30, weight: .semibold)).foregroundStyle(guide.color)
                    .frame(width: 64, height: 64)
                    .background(guide.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                Text(guide.intro).font(.body).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(guide.steps.enumerated()), id: \.offset) { pair in
                        HStack(alignment: .top, spacing: 12) {
                            Text("\(pair.offset + 1)").font(.footnote.weight(.bold)).foregroundStyle(Color.ink)
                                .frame(width: 24, height: 24).background(guide.color, in: Circle())
                            Text(pair.element).font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(16)
                .background(Color.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                if let n = guide.note {
                    Label { Text(n).font(.footnote) } icon: { Image(systemName: "info.circle.fill") }
                        .foregroundStyle(.secondary)
                }
                if guide.id == "refresh", let d = AppExpiry.date {
                    Label("This copy of SpoofMe works until \(d.formatted(date: .abbreviated, time: .shortened)).", systemImage: "calendar")
                        .font(.footnote.weight(.semibold)).foregroundStyle(Color.warn)
                }
            }
            .padding(20)
        }
        .navigationTitle(guide.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
