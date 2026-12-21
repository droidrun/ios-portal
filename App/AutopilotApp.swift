import SwiftUI

@main
struct AutopilotApp: App {
    @StateObject private var skydive = SkydiveController()

    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(skydive)
        }
    }
}
