import AppIntents
import SwiftUI

@main
struct AutopilotApp: App {
    @StateObject private var skydive: SkydiveController
    #if !targetEnvironment(simulator)
    @StateObject private var pairing = PhonePairing()
    #endif

    init() {
        let skydive = SkydiveController()
        _skydive = StateObject(wrappedValue: skydive)
        AppDependencyManager.shared.add(dependency: skydive)
    }

    var body: some Scene {
        WindowGroup {
            #if targetEnvironment(simulator)
            ContentView().environmentObject(skydive)
            #else
            ContentView().environmentObject(skydive).environmentObject(pairing)
            #endif
        }
    }
}
