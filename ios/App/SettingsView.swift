import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var engine: Engine
    @EnvironmentObject var membership: Membership
    @EnvironmentObject var places: Places
    @Binding var importing: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var showCode = false
    @State private var copied = false

    private var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        LogoMark(size: 56)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("SpoofMe").font(.title3.weight(.bold))
                            Text(membershipLine).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                membershipSection
                connectionSection

                if let d = AppExpiry.date {
                    Section {
                        NavigationLink { GuideView(guide: Guides.refresh) } label: {
                            row("calendar.badge.clock", (AppExpiry.daysLeft ?? 9) <= 2 ? Color.warn : Color.secondary,
                                "Works until", d.formatted(date: .abbreviated, time: .omitted))
                        }
                    } header: { Text("App") } footer: {
                        Text("Apps installed with a free Apple ID stop opening after 7 days. Refresh SpoofMe with iloader before then.")
                    }
                }

                Section("Preferences") {
                    Picker(selection: $places.miles) {
                        Text("Kilometres").tag(false)
                        Text("Miles").tag(true)
                    } label: { Label("Units", systemImage: "ruler") }
                    Toggle(isOn: $places.haptics) { Label("Haptics", systemImage: "hand.tap") }
                    if !places.recents.isEmpty {
                        Button(role: .destructive) { places.recents = [] } label: { Label("Clear recent places", systemImage: "clock.arrow.circlepath") }
                    }
                }

                Section {
                    ForEach(Guides.all) { g in
                        NavigationLink { GuideView(guide: g) } label: {
                            Label { Text(g.title) } icon: { Image(systemName: g.icon).foregroundStyle(g.color) }
                        }
                    }
                } header: { Text("Help") } footer: { Text("Everything you need to set up, refresh and fix SpoofMe.") }

                Section {
                    Link(destination: Links.mail) { row("envelope.fill", .mint2, "Email support", Links.email) }
                    Link(destination: Links.howTo) { row("safari.fill", .mint2, "Install guide", "spoofme.net") }
                    Button {
                        UIPasteboard.general.string = membership.device
                        copied = true
                    } label: {
                        row("number", .secondary, copied ? "Copied" : "Your SpoofMe ID", String(membership.device.prefix(12)) + "…")
                    }
                } header: { Text("Support") } footer: {
                    Text("We usually reply within a day. Tell us your iPhone model, your iOS version, and what the status in Connection says. Never send your pairing file.")
                }

                Section {
                    VStack(spacing: 6) {
                        Text("SpoofMe for iPhone \(version)").font(.footnote).foregroundStyle(.secondary)
                        Text("Built by Adi").font(.footnote.weight(.semibold)).foregroundStyle(Color.mint2)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
            .sheet(isPresented: $showCode) { CodeEntryView().presentationDetents([.medium]) }
            .onAppear { membership.refresh() }
        }
    }

    private var membershipLine: String {
        switch membership.kind {
        case .checking: return "Checking membership…"
        case .trial(let e): return "Free trial · \(hoursLeft(e))"
        case .member(let plan, _): return plan == "year" ? "Member · Yearly" : "Member · Monthly"
        case .expired: return "Free trial ended"
        }
    }

    private var isMember: Bool {
        if case .member = membership.kind { return true }
        return false
    }

    @ViewBuilder private var membershipSection: some View {
        Section {
            switch membership.kind {
            case .member(let plan, let ends):
                row("checkmark.seal.fill", .mint2, "Plan", plan == "year" ? "Yearly" : "Monthly")
                if let ends { row("calendar", .secondary, "Renews or ends", ends.formatted(date: .abbreviated, time: .omitted)) }
                Link(destination: Links.manage) { row("creditcard", .secondary, "Manage or cancel", "") }
            case .trial(let e):
                row("gift.fill", .mint2, "Free trial", hoursLeft(e))
                buyLinks
            case .expired:
                row("lock.fill", .warn, "Free trial ended", "")
                buyLinks
            case .checking:
                row("hourglass", .secondary, "Checking…", "")
            }
            if !isMember {
                Button { showCode = true } label: { row("key.fill", .ghost, "Enter code from receipt", "") }
            }
            Button { membership.refresh(force: true) } label: { row("arrow.clockwise", .secondary, "Refresh membership", membership.offline ? "Offline" : "") }
        } header: { Text("Membership") } footer: {
            Text("One membership covers up to 3 devices: computers and iPhones. Already paying on your computer? Enter the code from your receipt email.")
        }
    }

    @ViewBuilder private var buyLinks: some View {
        Link(destination: membership.buyURL("month")) { row("star.circle.fill", .mint2, "Monthly", Pricing.month) }
        Link(destination: membership.buyURL("year")) { row("star.circle.fill", .mint2, "Yearly (save 50%+)", Pricing.year) }
    }

    @ViewBuilder private var connectionSection: some View {
        Section {
            HStack {
                ConnectionPill()
                Spacer()
                Button("Reconnect") { engine.wake() }.font(.footnote.weight(.semibold))
            }
            Text(engine.status).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            NavigationLink { TunnelView() } label: { row("network", .mint2, "Tunnel app", engine.tunnelName) }
            Button { engine.pairOnDevice(fresh: engine.hasPairing) } label: {
                row(engine.hasPairing ? "checkmark.circle.fill" : "link.badge.plus", engine.hasPairing ? Color.mint2 : Color.warn,
                    engine.hasPairing ? "Pair this iPhone again" : "Pair this iPhone", engine.hasPairing ? "Paired" : "Needed")
            }
            Button {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { importing = true }
            } label: {
                row("doc.badge.plus", .secondary, "Import a pairing file instead", "")
            }
            HStack {
                row("internaldrive", engine.ddi.ready ? Color.mint2 : (engine.ddi.failed ? Color.warn : Color.secondary), "Developer image",
                    engine.ddi.ready ? "Downloaded" : (engine.ddi.failed ? "Failed" : "Downloading…"))
                if engine.ddi.failed { Button("Retry") { engine.ddi.fetchIfNeeded() }.font(.footnote.weight(.semibold)) }
            }
            NavigationLink { AdvancedView() } label: { row("slider.horizontal.3", .secondary, "Advanced", "") }
        } header: { Text("Connection") } footer: {
            Text("Keep \(engine.tunnelName) connected while you use SpoofMe. If something's wrong, open Help › If it says Not connected.")
        }
    }

    private func row(_ icon: String, _ tint: Color, _ title: String, _ value: String) -> some View {
        HStack {
            Label { Text(title).foregroundStyle(.primary) } icon: { Image(systemName: icon).foregroundStyle(tint) }
            Spacer()
            Text(value).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

enum Pricing {
    static var india: Bool { Locale.current.region?.identifier == "IN" }
    static var month: String { india ? "₹499 / month" : "$9 / month" }
    static var year: String { india ? "₹3,499 / year" : "$49.99 / year" }
}

struct AdvancedView: View {
    @EnvironmentObject var engine: Engine
    var body: some View {
        Form {
            Section {
                TextField("10.7.0.1", text: $engine.host).keyboardType(.decimalPad).font(.body.monospaced())
            } header: { Text("LocalDevVPN address") } footer: {
                Text("Leave this as 10.7.0.1 unless you changed it in LocalDevVPN. Close and reopen SpoofMe after changing it.")
            }
            Section("Background") {
                Label(engine.backgroundAllowed ? "Location access allowed" : "Allow location access in Settings so SpoofMe can stay running in the background.",
                      systemImage: engine.backgroundAllowed ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .font(.footnote)
                Link("Open iPhone Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
            }
        }
        .navigationTitle("Advanced")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct CodeEntryView: View {
    @EnvironmentObject var membership: Membership
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("Paste the code from your SpoofMe receipt email or the thank-you page. It starts with txn_ or sub_.")
                    .font(.subheadline).foregroundStyle(.secondary)
                TextField("txn_… or sub_…", text: $code)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.body.monospaced())
                    .padding(14)
                    .background(Color.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                if let error { Text(error).font(.footnote).foregroundStyle(Color.warn) }
                BigButton(title: busy ? "Checking…" : "Activate", icon: "checkmark.seal.fill", style: .primary) {
                    guard !busy else { return }
                    busy = true; error = nil
                    Task {
                        let e = await membership.claim(code)
                        await MainActor.run {
                            busy = false
                            if let e { error = e; Haptic.warn() } else { Haptic.success(); dismiss() }
                        }
                    }
                }
                Spacer()
            }
            .padding(20)
            .navigationTitle("Enter code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onAppear {
                if let s = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                   s.hasPrefix("txn_") || s.hasPrefix("sub_") { code = s }
            }
        }
    }
}

struct PaywallView: View {
    @EnvironmentObject var membership: Membership
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var plan = "year"
    @State private var showCode = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    LogoMark(size: 80).padding(.top, 10)
                    VStack(spacing: 8) {
                        Text(membership.allowed ? "SpoofMe membership" : "Your free day is over").font(.title2.weight(.bold))
                        Text("Keep changing your location from anywhere, right on your iPhone.")
                            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        perk("location.fill", "Teleport anywhere in one tap")
                        perk("figure.walk", "Travel mode: walk, cycle or drive along real roads")
                        perk("laptopcomputer.and.iphone", "Works on your computer too, up to 3 devices")
                        perk("xmark.circle", "Cancel anytime")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(spacing: 10) {
                        planCard("year", "Yearly", Pricing.year, "Best value")
                        planCard("month", "Monthly", Pricing.month, nil)
                    }
                    BigButton(title: "Continue", icon: "lock.open.fill", style: .primary) { openURL(membership.buyURL(plan)) }
                    Text("Checkout opens on spoofme.net (Paddle). Card, PayPal, Apple Pay, and UPI in India. Come back to SpoofMe afterwards and it unlocks by itself.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    HStack(spacing: 18) {
                        Button("I have a code") { showCode = true }
                        Button("Refresh") { membership.refresh(force: true) }
                    }
                    .font(.footnote.weight(.semibold))
                }
                .padding(22)
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .sheet(isPresented: $showCode) { CodeEntryView().presentationDetents([.medium]) }
            .onChange(of: membership.kind) { _, k in if case .member = k { Haptic.success(); dismiss() } }
        }
    }

    private func perk(_ icon: String, _ text: String) -> some View {
        Label { Text(text).font(.subheadline) } icon: { Image(systemName: icon).foregroundStyle(Color.mint2) }
    }

    private func planCard(_ id: String, _ title: String, _ price: String, _ badge: String?) -> some View {
        let on = plan == id
        return Button { plan = id } label: {
            HStack {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(on ? Color.mint2 : .secondary)
                Text(title).font(.headline)
                if let badge {
                    Text(badge).font(.caption2.weight(.bold)).foregroundStyle(Color.ink)
                        .padding(.horizontal, 7).padding(.vertical, 3).background(Color.mint2, in: Capsule())
                }
                Spacer()
                Text(price).font(.subheadline.weight(.semibold))
            }
            .padding(16)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(on ? Color.mint2 : Color.clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
    }
}

/// Shown when SpoofMe isn't connected: what's wrong and exactly what to do.
struct FixView: View {
    @EnvironmentObject var engine: Engine
    @Binding var importing: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        ConnectionPill()
                        Text(engine.status).font(.footnote).foregroundStyle(.secondary)
                    }
                    content
                    HStack(spacing: 10) {
                        BigButton(title: "Try again", icon: "arrow.clockwise", style: .primary) { engine.wake(); Haptic.tap() }
                        Link(destination: engine.tunnelApp == "wireguard" ? Links.wireGuard : Links.localDevVPN) {
                            Label(engine.tunnelName, systemImage: "network").font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity).frame(height: 52)
                                .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        }
                        .foregroundStyle(.primary)
                    }
                    NavigationLink { TunnelView() } label: {
                        Label("LocalDevVPN not in your App Store? Use WireGuard", systemImage: "network").font(.footnote.weight(.semibold))
                    }
                    NavigationLink { GuideView(guide: Guides.notConnected) } label: {
                        Label("Full troubleshooting guide", systemImage: "questionmark.circle").font(.footnote.weight(.semibold))
                    }
                }
                .padding(20)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onChange(of: engine.conn) { _, c in if c.ok { Haptic.success(); dismiss() } }
        }
    }

    private var title: String {
        if engine.conn == .awaitingTrust { return "Tap Allow on your iPhone" }
        if !engine.hasPairing { return "Pair this iPhone" }
        switch engine.conn {
        case .needsDeveloperMode: return "Turn on Developer Mode"
        case .needsImage: return "Getting your iPhone ready"
        case .badPairing: return "Pair this iPhone again"
        default: return "SpoofMe isn't connected"
        }
    }

    @ViewBuilder private var content: some View {
        if engine.conn == .awaitingTrust {
            steps(["An alert is showing on your iPhone, asking to allow pairing.",
                   "Tap Allow (or Trust) and enter your passcode.",
                   "SpoofMe connects by itself right after."])
        } else if !engine.hasPairing || engine.conn == .badPairing {
            pairing
        } else {
            switch engine.conn {
            case .needsDeveloperMode:
                steps(["Open Settings › Privacy & Security › Developer Mode.",
                       "Turn it on and tap Restart.",
                       "After the restart, tap Turn On and enter your passcode.",
                       "Turn \(engine.tunnelName) on again, then come back here."])
            case .needsImage:
                steps(["Your iPhone restarted, so SpoofMe needs Apple's developer image again (about 20 MB, only once).",
                       "Stay on Wi-Fi or mobile data and keep SpoofMe open.",
                       engine.ddi.failed ? "The download failed. Check your internet and tap Try again." : "It continues by itself when the download finishes."])
                if engine.ddi.failed {
                    BigButton(title: "Retry download", icon: "arrow.down.circle", style: .secondary) { engine.ddi.fetchIfNeeded() }
                }
            default:
                steps([engine.tunnelApp == "wireguard"
                       ? "Open WireGuard and switch on the SpoofMe tunnel. The VPN icon should show at the top of the screen."
                       : "Open LocalDevVPN and tap Connect. The VPN icon should show at the top of the screen.",
                       "Make sure you're on Wi-Fi or mobile data.",
                       "Allow Local Network: Settings › Apps › SpoofMe › Local Network.",
                       "Come back and tap Try again."])
            }
        }
    }

    /// Pair right on the iPhone. The pairing file from iloader stays as a fallback.
    @ViewBuilder private var pairing: some View {
        steps(["Make sure \(engine.tunnelName) is on (the VPN icon shows at the top).",
               "Tap Pair this iPhone below.",
               "Your iPhone shows an alert: tap Allow (or Trust) and enter your passcode.",
               "Done. SpoofMe remembers it, so you only do this once."])
        BigButton(title: "Pair this iPhone", icon: "link", style: .primary) {
            engine.pairOnDevice(fresh: engine.conn == .badPairing); Haptic.tap()
        }
        Button {
            dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { importing = true }
        } label: {
            Label("Have a pairing file from iloader? Import it", systemImage: "doc.badge.plus").font(.footnote.weight(.semibold))
        }
        Text("Pairing right on the iPhone needs a recent iOS (26 or later). On older iOS, import a pairing file made with iloader on your computer.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func steps(_ list: [String]) -> some View {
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
        .background(Color.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Choose the app that makes the on-device tunnel, and set up WireGuard.
struct TunnelView: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        Form {
            Section {
                Picker("Tunnel app", selection: $engine.tunnelApp) {
                    Text("LocalDevVPN").tag("localdevvpn")
                    Text("WireGuard").tag("wireguard")
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("SpoofMe needs a tunnel that stays inside your iPhone so it can reach your iPhone's developer tools. None of your internet traffic goes through it. Both apps are free; use whichever your App Store has.")
            }

            if engine.tunnelApp == "wireguard" {
                Section("Set up WireGuard (once)") {
                    Link(destination: Links.wireGuard) { Label("1. Get WireGuard from the App Store", systemImage: "arrow.down.app") }
                    ShareLink(item: engine.wireGuardFile) { Label("2. Add the SpoofMe tunnel to WireGuard", systemImage: "square.and.arrow.up") }
                    Label("3. In WireGuard, switch on “SpoofMe”", systemImage: "togglepower")
                }
                Section {
                    Text("In step 2, choose WireGuard in the share sheet. If it isn't there, tap Save to Files, then in WireGuard tap + › Create from file or archive and pick SpoofMe.conf.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("Keep SpoofMe running in the background: with WireGuard, SpoofMe itself answers the tunnel.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Section("Set up LocalDevVPN (once)") {
                    Link(destination: Links.localDevVPN) { Label("1. Get LocalDevVPN from the App Store", systemImage: "arrow.down.app") }
                    Label("2. Open it and tap Connect, then Allow", systemImage: "togglepower")
                }
                Section {
                    Text("App Store says it isn't available in your country? Switch to WireGuard above. It works the same way.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                Button("Reconnect now") { engine.wake() }
            }
        }
        .navigationTitle("Tunnel app")
        .navigationBarTitleDisplayMode(.inline)
    }
}
