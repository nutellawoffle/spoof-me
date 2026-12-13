import SwiftUI
import MapKit
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var engine: Engine
    @State private var camera: MapCameraPosition = .automatic
    @State private var picked: CLLocationCoordinate2D?
    @State private var pickedName = ""
    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var importing = false
    @State private var showSettings = false

    var body: some View {
        ZStack(alignment: .top) {
            MapReader { proxy in
                Map(position: $camera) {
                    if let a = engine.active {
                        Annotation("", coordinate: a) { Pin(color: .mint2) }
                    }
                    if let p = picked, p.latitude != engine.active?.latitude || p.longitude != engine.active?.longitude {
                        Annotation("", coordinate: p) { Pin(color: .ghost) }
                    }
                }
                .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
                .onTapGesture { pt in
                    if let c = proxy.convert(pt, from: .local) { pick(c, name: String(format: "%.4f, %.4f", c.latitude, c.longitude)) }
                }
            }
            .ignoresSafeArea()

            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search a place", text: $query)
                            .submitLabel(.search)
                            .onSubmit(search)
                            .autocorrectionDisabled()
                    }
                    .padding(12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape.fill").padding(12)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    }
                }
                if !results.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(results, id: \.self) { item in
                            Button {
                                pick(item.placemark.coordinate, name: item.name ?? "Place")
                                results = []; query = ""
                                hideKeyboard()
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name ?? "Place").font(.subheadline.weight(.semibold))
                                    Text(item.placemark.title ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14).padding(.vertical, 10)
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .padding(.horizontal)

            VStack { Spacer(); panel }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.propertyList, .data, .item]) { r in
            if case .success(let url) = r { engine.importPairing(from: url) }
        }
        .sheet(isPresented: $showSettings) { SettingsView(importing: $importing) }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle().fill(engine.active != nil ? Color.mint2 : Color.secondary).frame(width: 8, height: 8)
                Text(engine.status).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            if !engine.hasPairing {
                Button { importing = true } label: {
                    Text("Import pairing file").bold().frame(maxWidth: .infinity).padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent).foregroundStyle(Color.ink)
            } else {
                if !pickedName.isEmpty {
                    Text(pickedName).font(.headline).lineLimit(1)
                }
                HStack(spacing: 10) {
                    Button { if let p = picked { withAnimation { engine.set(p) } } } label: {
                        Text("Set location").bold().frame(maxWidth: .infinity).padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent).foregroundStyle(Color.ink)
                    .disabled(picked == nil)
                    Button { withAnimation { engine.clear() } } label: {
                        Text("Real location").frame(maxWidth: .infinity).padding(.vertical, 14)
                    }
                    .buttonStyle(.bordered)
                    .disabled(engine.active == nil)
                }
            }
        }
        .padding(18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
        .padding(.horizontal).padding(.bottom, 8)
    }

    private func pick(_ c: CLLocationCoordinate2D, name: String) {
        picked = c; pickedName = name
        withAnimation(.easeInOut(duration: 1.2)) {
            camera = .camera(MapCamera(centerCoordinate: c, distance: 2500))
        }
    }

    private func search() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        let req = MKLocalSearch.Request(); req.naturalLanguageQuery = q
        MKLocalSearch(request: req).start { resp, _ in
            results = Array((resp?.mapItems ?? []).prefix(5))
        }
    }

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

struct Pin: View {
    var color: Color
    var body: some View {
        Image(systemName: "mappin.circle.fill")
            .font(.system(size: 34))
            .foregroundStyle(Color.ink, color)
            .shadow(radius: 4)
    }
}

struct SettingsView: View {
    @EnvironmentObject var engine: Engine
    @Binding var importing: Bool
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Pairing file") {
                    Text(engine.hasPairing ? "Imported" : "Not imported yet").foregroundStyle(.secondary)
                    Button("Import a new pairing file") { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { importing = true } }
                }
                Section {
                    TextField("Tunnel address", text: $engine.host).keyboardType(.decimalPad)
                } header: { Text("LocalDevVPN address") } footer: { Text("Leave this as 10.7.0.1 unless you changed it in LocalDevVPN. Restart SpoofMe after changing it.") }
                Section("Status") { Text(engine.status).font(.footnote) }
            }
            .navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
