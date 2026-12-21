import SwiftUI

@main
struct PortalApp: App {
    @StateObject private var skydive = SkydiveController()

    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(skydive)
        }
    }
}
