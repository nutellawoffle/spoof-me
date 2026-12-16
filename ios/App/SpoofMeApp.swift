import SwiftUI

@main
struct SpoofMeApp: App {
    @StateObject private var engine = Engine()
    @StateObject private var membership = Membership()
    @StateObject private var places = Places()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(engine)
                .environmentObject(membership)
                .environmentObject(places)
                .preferredColorScheme(.dark)
                .tint(Color.mint2)
                .onOpenURL { engine.importPairing(from: $0) }
                .onChange(of: phase) { _, p in
                    if p == .active {
                        engine.wake()
                        membership.refresh()
                    }
                }
        }
    }
}

extension Color {
    static let mint2 = Color(red: 139/255, green: 240/255, blue: 200/255)
    static let ghost = Color(red: 160/255, green: 140/255, blue: 255/255)
    static let ink = Color(red: 9/255, green: 9/255, blue: 11/255)
    static let warn = Color(red: 255/255, green: 179/255, blue: 64/255)
    static let card = Color(red: 28/255, green: 28/255, blue: 32/255)
}

enum Links {
    static let site = URL(string: "https://spoofme.net")!
    static let howTo = URL(string: "https://spoofme.net/how-to#iphone")!
    static let manage = URL(string: "https://spoofme.net/refunds")!
    static let email = "support@spoofme.net"
    static var mail: URL { URL(string: "mailto:\(email)?subject=SpoofMe%20iPhone%20help")! }
    static let localDevVPN = URL(string: "https://apps.apple.com/app/localdevvpn/id6755608044")!
    static let iloader = URL(string: "https://iloader.app")!
    static let wireGuard = URL(string: "https://apps.apple.com/app/wireguard/id1441195209")!
    static let wireGuardConf = URL(string: "https://spoofme.net/SpoofMe.conf")!
}

enum Haptic {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warn() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
}

/// The SpoofMe mark: a mint pin with a dashed "ghost" pin behind it.
struct LogoMark: View {
    var size: CGFloat = 56
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.23, style: .continuous).fill(Color.ink)
            Canvas { ctx, sz in
                let s = sz.width / 1024
                func pin(dx: CGFloat, dy: CGFloat) -> Path {
                    var p = Path()
                    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: (290 + (x + dx) * 17) * s, y: (330 + (y + dy) * 17) * s) }
                    p.move(to: pt(12, 2.5))
                    p.addCurve(to: pt(4, 10.3), control1: pt(7.6, 2.5), control2: pt(4, 5.9))
                    p.addCurve(to: pt(12, 23), control1: pt(4, 16), control2: pt(12, 23))
                    p.addCurve(to: pt(20, 10.3), control1: pt(12, 23), control2: pt(20, 16))
                    p.addCurve(to: pt(12, 2.5), control1: pt(20, 5.9), control2: pt(16.4, 2.5))
                    p.closeSubpath()
                    return p
                }
                ctx.stroke(pin(dx: 9, dy: -5), with: .color(.ghost),
                           style: StrokeStyle(lineWidth: 1.25 * 17 * s, lineCap: .round, dash: [2.4 * 17 * s, 2 * 17 * s]))
                ctx.fill(pin(dx: 0, dy: 0), with: .color(.mint2))
                let c = CGPoint(x: (290 + 12 * 17) * s, y: (330 + 10.3 * 17) * s), r = 3 * 17 * s
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: .color(.ink))
            }
        }
        .frame(width: size, height: size)
    }
}
