import SwiftUI

@main
struct SkydiveApp: App {
    @StateObject private var skydive = SkydiveController()

    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(skydive)
        }
    }
}
