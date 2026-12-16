import SwiftUI
import MapKit
import UniformTypeIdentifiers

enum Mode: String { case teleport, travel }

enum SheetKind: Identifiable {
    case settings, paywall, fix
    var id: Int { hashValue }
}

struct ContentView: View {
    @EnvironmentObject var engine: Engine
    @EnvironmentObject var membership: Membership
    @EnvironmentObject var places: Places

    @State private var camera: MapCameraPosition = .automatic
    @State private var center = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    @State private var picked: Place?
    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var importing = false
    @State private var sheet: SheetKind?
    @State private var mode: Mode = .teleport
    @State private var startOverride: Place?
    @AppStorage("speedPreset") private var speedPreset = "walk"
    @AppStorage("customSpeed") private var customSpeed = 30.0
    @AppStorage("followRoads") private var followRoads = true
    @AppStorage("loopTrip") private var loopTrip = false
    @State private var planning = false
    @State private var note: String?
    @FocusState private var searching: Bool

    var body: some View {
        ZStack(alignment: .top) {
            map.ignoresSafeArea()
            VStack(spacing: 8) {
                searchBar
                if !results.isEmpty { resultsList }
                banners
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)
            VStack { Spacer(); card }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.propertyList, .xml, .data, .item]) { r in
            if case .success(let url) = r { engine.importPairing(from: url) }
        }
        .sheet(item: $sheet) { s in
            switch s {
            case .settings: SettingsView(importing: $importing).presentationDragIndicator(.visible)
            case .paywall: PaywallView().presentationDetents([.large]).presentationDragIndicator(.visible)
            case .fix: FixView(importing: $importing).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
            }
        }
        .onAppear {
            if let a = engine.active {
                camera = .camera(MapCamera(centerCoordinate: a, distance: 3000))
            } else if let r = places.recents.first {
                camera = .camera(MapCamera(centerCoordinate: r.coordinate, distance: 6000))
            }
        }
    }

    // MARK: Map

    private var map: some View {
        MapReader { proxy in
            Map(position: $camera) {
                if let line = engine.trip?.line {
                    MapPolyline(coordinates: line).stroke(Color.ghost.opacity(0.9), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                }
                if mode == .travel, engine.trip == nil, let s = startOverride {
                    Annotation("Start", coordinate: s.coordinate, anchor: .center) { StartDot() }
                }
                if let a = engine.active {
                    Annotation("", coordinate: a, anchor: .center) { ActiveDot(moving: engine.trip != nil) }
                }
                if let p = picked, !(engine.active.map(p.same) ?? false) {
                    Annotation(p.name, coordinate: p.coordinate, anchor: .bottom) { PickedPin() }
                }
            }
            .mapStyle(.standard(elevation: .realistic))
            .mapControls { MapCompass(); MapScaleView() }
            .onMapCameraChange(frequency: .onEnd) { ctx in center = ctx.region.center }
            .onTapGesture { pt in
                searching = false
                if let c = proxy.convert(pt, from: .local) { pick(coordinate: c) }
            }
        }
    }

    // MARK: Top

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search Maps", text: $query)
                    .focused($searching)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit(search)
                    .onChange(of: query) { _, q in if q.isEmpty { results = [] } }
                if !query.isEmpty {
                    Button { query = ""; results = [] } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                }
            }
            .padding(.horizontal, 14).frame(height: 46)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Button { sheet = .settings } label: {
                Image(systemName: "gearshape.fill").font(.system(size: 18, weight: .semibold))
                    .frame(width: 46, height: 46)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .foregroundStyle(.primary)
            .overlay(alignment: .topTrailing) {
                if needsAttention { Circle().fill(Color.warn).frame(width: 10, height: 10).offset(x: 2, y: -2) }
            }
        }
    }

    private var needsAttention: Bool {
        !engine.hasPairing || !membership.allowed || (AppExpiry.daysLeft ?? 9) <= 2
    }

    private var resultsList: some View {
        VStack(spacing: 0) {
            ForEach(Array(results.enumerated()), id: \.offset) { pair in
                let i = pair.offset, item = pair.element
                Button {
                    let p = Place(name: item.name ?? "Place", subtitle: item.placemark.title ?? "", coordinate: item.placemark.coordinate)
                    choose(p, zoom: true)
                    results = []; query = ""; searching = false
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "mappin.circle.fill").font(.title2).foregroundStyle(Color.white, Color.red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name ?? "Place").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            Text(item.placemark.title ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if i < results.count - 1 { Divider().padding(.leading, 52) }
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder private var banners: some View {
        if engine.pairing {
            Banner(icon: "lock.shield", tint: .mint2,
                   title: engine.pairPin.isEmpty ? "Pair in Settings" : "Code: \(engine.pairPin)",
                   text: engine.pairPin.isEmpty ? "Settings › Privacy & Security › Developer Mode › Pair with SpoofMe" : "Type this code on the Pair with SpoofMe screen.",
                   action: "Show") { sheet = .fix }
        } else if !engine.hasPairing {
            Banner(icon: "link.badge.plus", tint: .warn, title: "Finish setting up",
                   text: "Pair SpoofMe with this iPhone. It takes a few seconds.", action: "Pair") { sheet = .fix }
        } else if !engine.conn.ok && engine.conn != .notStarted {
            let connecting = engine.conn == .connecting
            Banner(icon: connecting ? "antenna.radiowaves.left.and.right" : "exclamationmark.triangle.fill",
                   tint: connecting ? Color.secondary : Color.warn,
                   title: connecting ? "Connecting…" : problemTitle,
                   text: connecting ? "Make sure \(engine.tunnelName) is connected." : engine.status,
                   action: connecting ? nil : "Fix") { sheet = .fix }
        }
        if let days = AppExpiry.daysLeft, days <= 2 {
            Banner(icon: "clock.badge.exclamationmark", tint: .warn,
                   title: days == 0 ? "SpoofMe expires today" : "SpoofMe expires in \(days) day\(days == 1 ? "" : "s")",
                   text: "Refresh it with iloader on your computer to keep it working.", action: "How") { sheet = .settings }
        }
        if let n = note {
            Text(n).font(.footnote.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 9)
                .background(.regularMaterial, in: Capsule())
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var problemTitle: String {
        switch engine.conn {
        case .needsDeveloperMode: return "Turn on Developer Mode"
        case .needsImage: return "Getting your iPhone ready"
        case .badPairing: return "Pair this iPhone again"
        default: return "Not connected"
        }
    }

    // MARK: Bottom card

    private var card: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                ConnectionPill()
                Spacer()
                MembershipPill().onTapGesture { sheet = membership.allowed ? .settings : .paywall }
            }
            Picker("Mode", selection: $mode.animation(.snappy)) {
                Label("Teleport", systemImage: "location.fill").tag(Mode.teleport)
                Label("Travel", systemImage: "figure.walk").tag(Mode.travel)
            }
            .pickerStyle(.segmented)
            if mode == .teleport { teleport } else { travel }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 20, y: 6)
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }

    // Teleport

    private var target: Place {
        picked ?? Place(name: "Map center", subtitle: String(format: "%.4f, %.4f", center.latitude, center.longitude), coordinate: center)
    }

    private var teleport: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: picked == nil ? "scope" : "mappin.and.ellipse")
                    .font(.title3).foregroundStyle(Color.mint2)
                    .frame(width: 40, height: 40)
                    .background(Color.mint2.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(picked?.name ?? "Tap the map or search").font(.headline).lineLimit(1)
                    Text(picked?.subtitle ?? "Or use the middle of the map").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if let p = picked {
                    Button { places.toggleFavorite(p); tap() } label: {
                        Image(systemName: places.isFavorite(p.coordinate) ? "star.fill" : "star")
                            .font(.title3).foregroundStyle(places.isFavorite(p.coordinate) ? Color.yellow : Color.secondary)
                    }
                }
            }
            HStack(spacing: 10) {
                BigButton(title: "Set Location", icon: "location.fill", style: .primary) { teleportNow() }
                if engine.active != nil {
                    BigButton(title: "Real Location", icon: "location.slash", style: .secondary) {
                        withAnimation { engine.clear() }
                        flash("Back to your real location")
                        tap()
                    }
                    .frame(maxWidth: 150)
                }
            }
            quickPlaces
        }
    }

    @ViewBuilder private var quickPlaces: some View {
        let list: [Place] = places.favorites + places.recents.filter { r in !places.isFavorite(r.coordinate) }
        if !list.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(list) { p in
                        let fav = places.isFavorite(p.coordinate)
                        Button { choose(p, zoom: true) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: fav ? "star.fill" : "clock.arrow.circlepath")
                                    .font(.caption).foregroundStyle(fav ? Color.yellow : Color.secondary)
                                Text(p.name).font(.footnote.weight(.medium)).lineLimit(1)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(Color.white.opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(fav ? "Remove from Favorites" : "Add to Favorites", systemImage: fav ? "star.slash" : "star") { places.toggleFavorite(p) }
                            if !fav { Button("Remove from Recents", systemImage: "trash", role: .destructive) { places.recents.removeAll { $0.id == p.id } } }
                        }
                    }
                }
            }
        }
    }

    private func teleportNow() {
        guard ready() else { return }
        let p = target
        withAnimation { engine.set(p.coordinate) }
        places.used(p)
        picked = p
        flash("You're now at \(p.name)")
        success()
    }

    // Travel

    private var speedKmh: Double {
        switch speedPreset {
        case "walk": return 5
        case "run": return 10
        case "cycle": return 18
        case "drive": return 50
        default: return customSpeed
        }
    }

    private var startPlace: Place? {
        if let s = startOverride { return s }
        if let a = engine.active { return Place(name: "Current SpoofMe location", coordinate: a) }
        return nil
    }

    @ViewBuilder private var travel: some View {
        if let t = engine.trip {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.done ? "Arrived" : (t.paused ? "Paused" : "Travelling to \(t.name)")).font(.headline).lineLimit(1)
                        Text(t.done ? t.name : "\(duration(t.secondsLeft)) left · \(places.speed(t.speedKmh))\(t.loop ? " · back and forth" : "")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(Int(t.progress * 100))%").font(.title3.monospacedDigit().weight(.semibold)).foregroundStyle(Color.mint2)
                }
                ProgressView(value: t.progress).tint(Color.mint2)
                HStack(spacing: 10) {
                    if !t.done {
                        BigButton(title: t.paused ? "Resume" : "Pause", icon: t.paused ? "play.fill" : "pause.fill", style: .primary) {
                            engine.pauseTrip(!t.paused); tap()
                        }
                    }
                    BigButton(title: t.done ? "Done" : "Stop", icon: t.done ? "checkmark" : "stop.fill", style: .secondary) {
                        withAnimation { engine.stopTrip() }
                        tap()
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                VStack(spacing: 0) {
                    routeRow(icon: "circle.circle.fill", tint: .mint2, label: "From",
                             value: startPlace?.name ?? "Set a location first, or pick a start") {
                        if let p = picked { startOverride = p; picked = nil; flash("Start set. Now pick where to go.") }
                        else { flash("Tap the map to pick a start, then tap here") }
                    }
                    Divider().padding(.leading, 34)
                    routeRow(icon: "mappin.circle.fill", tint: .ghost, label: "To",
                             value: picked?.name ?? "Tap the map or search", action: nil)
                }
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        speedChip("walk", "Walk", "figure.walk")
                        speedChip("run", "Run", "figure.run")
                        speedChip("cycle", "Cycle", "bicycle")
                        speedChip("drive", "Drive", "car.fill")
                        speedChip("custom", "Custom", "speedometer")
                    }
                }
                if speedPreset == "custom" {
                    HStack {
                        Slider(value: $customSpeed, in: 1...300, step: 1)
                        Text(places.speed(customSpeed)).font(.footnote.monospacedDigit()).frame(width: 70, alignment: .trailing)
                    }
                }
                HStack(spacing: 16) {
                    Toggle(isOn: $followRoads) { Text("Follow roads").font(.footnote) }
                    Toggle(isOn: $loopTrip) { Text("Back & forth").font(.footnote) }
                }
                .toggleStyle(.switch).tint(Color.mint2)

                BigButton(title: planning ? "Planning route…" : "Start Travel", icon: "arrow.triangle.turn.up.right.diamond.fill", style: .primary) {
                    startTravel()
                }
            }
        }
    }

    private func routeRow(icon: String, tint: Color, label: String, value: String, action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(tint).frame(width: 22)
                Text(label).font(.footnote).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
                Text(value).font(.subheadline.weight(.medium)).lineLimit(1).foregroundStyle(.primary)
                Spacer()
                if action != nil, picked != nil { Text("Use selected").font(.caption.weight(.semibold)).foregroundStyle(Color.mint2) }
            }
            .padding(.horizontal, 12).padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
    }

    private func speedChip(_ id: String, _ title: String, _ icon: String) -> some View {
        let on = speedPreset == id
        return Button { speedPreset = id; tap() } label: {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.footnote)
                Text(title).font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .foregroundStyle(on ? Color.ink : Color.primary)
            .background(on ? Color.mint2 : Color.white.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func startTravel() {
        guard !planning, ready() else { return }
        guard let from = startPlace else {
            flash("Pick a start: tap the map, then tap From")
            Haptic.warn(); return
        }
        guard let to = picked else {
            flash("Tap the map or search to pick where to go")
            Haptic.warn(); return
        }
        planning = true
        let kind: Engine.RouteKind = !followRoads ? .straight : (speedKmh > 25 ? .drive : .walk)
        Task {
            let err = await engine.startTrip(from: from.coordinate, to: to.coordinate, speedKmh: speedKmh,
                                             route: kind, loop: loopTrip, name: to.name)
            await MainActor.run {
                planning = false
                if let err { flash(err); Haptic.warn() }
                else {
                    places.used(to)
                    startOverride = nil
                    success()
                    withAnimation(.easeInOut(duration: 1)) { camera = .automatic }
                }
            }
        }
    }

    // MARK: Helpers

    /// Checks membership and setup before changing the location.
    private func ready() -> Bool {
        if !membership.allowed { sheet = .paywall; Haptic.warn(); return false }
        if !engine.hasPairing { sheet = .fix; Haptic.warn(); return false }
        return true
    }

    private func pick(coordinate c: CLLocationCoordinate2D) {
        let p = Place(name: "Dropped pin", subtitle: String(format: "%.5f, %.5f", c.latitude, c.longitude), coordinate: c)
        choose(p, zoom: false)
        tap()
        CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: c.latitude, longitude: c.longitude)) { marks, _ in
            guard let m = marks?.first, picked?.same(c) == true else { return }
            let name = m.name ?? m.locality ?? "Dropped pin"
            let sub = [m.locality, m.administrativeArea, m.country].compactMap { $0 }.filter { $0 != name }.joined(separator: ", ")
            var np = Place(name: name, subtitle: sub.isEmpty ? p.subtitle : sub, coordinate: c)
            np.id = p.id
            picked = np
        }
    }

    private func choose(_ p: Place, zoom: Bool) {
        withAnimation(.snappy) { picked = p }
        if zoom {
            withAnimation(.easeInOut(duration: 1.2)) {
                camera = .camera(MapCamera(centerCoordinate: p.coordinate, distance: 3000))
            }
        }
    }

    private func search() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = q
        MKLocalSearch(request: req).start { resp, _ in
            let items = Array((resp?.mapItems ?? []).prefix(6))
            withAnimation(.snappy) { results = items }
            if items.isEmpty { flash("No places found for “\(q)”") }
        }
    }

    private func flash(_ text: String) {
        withAnimation(.snappy) { note = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
            if note == text { withAnimation(.easeOut) { note = nil } }
        }
    }

    private func tap() { if places.haptics { Haptic.tap() } }
    private func success() { if places.haptics { Haptic.success() } }
}

// MARK: - Pieces

struct BigButton: View {
    enum Style { case primary, secondary }
    var title: String
    var icon: String
    var style: Style
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                Text(title).lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .foregroundStyle(style == .primary ? Color.ink : Color.primary)
            .background(style == .primary ? Color.mint2 : Color.white.opacity(0.1),
                        in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(PressStyle())
    }
}

/// Shrinks a little when pressed. Never dims.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

struct Banner: View {
    var icon: String
    var tint: Color
    var title: String
    var text: String
    var action: String?
    var onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title3).foregroundStyle(tint).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 4)
                if let action {
                    Text(action).font(.footnote.weight(.semibold)).foregroundStyle(Color.ink)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.mint2, in: Capsule())
                }
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

struct ConnectionPill: View {
    @EnvironmentObject var engine: Engine
    var body: some View {
        let (color, text): (Color, String) = {
            if engine.pairing { return (Color.mint2, "Pairing…") }
            if !engine.hasPairing { return (Color.warn, "Not paired") }
            switch engine.conn {
            case .spoofing: return (Color.mint2, engine.trip != nil ? "Travelling" : "Location active")
            case .connected: return (Color.mint2, "Connected")
            case .connecting, .notStarted: return (Color.secondary, "Connecting…")
            default: return (Color.warn, "Not connected")
            }
        }()
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
                .shadow(color: color.opacity(0.8), radius: engine.conn.ok ? 4 : 0)
            Text(text).font(.footnote.weight(.semibold))
        }
    }
}

struct MembershipPill: View {
    @EnvironmentObject var membership: Membership
    var body: some View {
        Group {
            switch membership.kind {
            case .trial(let ends):
                Text("Free trial · \(hoursLeft(ends))").foregroundStyle(Color.mint2)
            case .expired:
                Text("Get membership").foregroundStyle(Color.ink)
                    .padding(.horizontal, 10).padding(.vertical, 4).background(Color.mint2, in: Capsule())
            case .member:
                Label("Member", systemImage: "checkmark.seal.fill").foregroundStyle(Color.mint2)
            case .checking:
                EmptyView()
            }
        }
        .font(.caption.weight(.semibold))
    }
}

func hoursLeft(_ d: Date) -> String {
    let s = max(0, d.timeIntervalSinceNow)
    if s >= 3600 { return "\(Int(s / 3600))h left" }
    return "\(max(1, Int(s / 60)))m left"
}

struct ActiveDot: View {
    var moving: Bool
    @State private var pulse = false
    var body: some View {
        ZStack {
            Circle().fill(Color.mint2.opacity(0.25)).frame(width: 44, height: 44)
                .scaleEffect(pulse ? 1.25 : 0.8).opacity(pulse ? 0 : 1)
            Circle().fill(Color.white).frame(width: 24, height: 24).shadow(radius: 3)
            Circle().fill(Color.mint2).frame(width: 18, height: 18)
            if moving { Image(systemName: "arrow.up").font(.system(size: 9, weight: .black)).foregroundStyle(Color.ink) }
        }
        .onAppear { withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { pulse = true } }
    }
}

struct StartDot: View {
    var body: some View {
        Circle().fill(Color.white).frame(width: 18, height: 18)
            .overlay(Circle().fill(Color.mint2).frame(width: 10, height: 10)).shadow(radius: 2)
    }
}

struct PickedPin: View {
    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "mappin.circle.fill")
                .font(.system(size: 36))
                .foregroundStyle(Color.white, Color.ghost)
                .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
            Image(systemName: "arrowtriangle.down.fill").font(.system(size: 10)).foregroundStyle(Color.ghost).offset(y: -4)
        }
    }
}
