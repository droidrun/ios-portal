import ReplayKit
import SwiftUI

/// The system's Screen Sharing sheet. Only iOS can start sharing the screen with an app, and only from
/// that sheet, on the user's tap.
@MainActor
enum ScreenBroadcast {
    static let picker: RPSystemBroadcastPickerView = {
        let view = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        view.preferredExtension = Bundle.main.bundleIdentifier.map { $0 + ".broadcast" }
        view.showsMicrophoneButton = false
        return view
    }()

    /// Brings the sheet up, as a tap on the system's own button does.
    static func ask() {
        for case let button as UIButton in picker.subviews { button.sendActions(for: .touchUpInside) }
    }
}

/// Keeps the system's button in the window, which it needs to show its sheet.
struct BroadcastPickerHost: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView { ScreenBroadcast.picker }
    func updateUIView(_ view: RPSystemBroadcastPickerView, context: Context) {}
}
