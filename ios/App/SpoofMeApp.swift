import SwiftUI

@main
struct SpoofMeApp: App {
    @StateObject private var engine = Engine()
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(engine)
                .preferredColorScheme(.dark)
                .tint(Color.mint2)
        }
    }
}

extension Color {
    static let mint2 = Color(red: 139/255, green: 240/255, blue: 200/255)
    static let ghost = Color(red: 160/255, green: 140/255, blue: 255/255)
    static let ink = Color(red: 9/255, green: 9/255, blue: 11/255)
}
