import AVKit
import SwiftUI

/// Shows a session in a Picture in Picture window over the app in front: what ChatGPT last said, and whether
/// it is listening. iOS opens the window when the app goes to the background, places it and takes its touches.
@MainActor
final class ReplyWindow {
    static var available: Bool { AVPictureInPictureController.isPictureInPictureSupported() }
    /// What iOS grows the window from: it only opens one for a view that is on screen.
    static let source = UIView()

    private var pip: AVPictureInPictureController?

    func open(_ content: some View) {
        guard pip == nil, Self.available else { return }
        let host = UIHostingController(rootView: content)
        let window = AVPictureInPictureVideoCallViewController()
        window.preferredContentSize = CGSize(width: 320, height: 140)
        window.addChild(host)
        host.view.frame = window.view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.view.addSubview(host.view)
        host.didMove(toParent: window)
        let pip = AVPictureInPictureController(
            contentSource: .init(activeVideoCallSourceView: Self.source, contentViewController: window))
        pip.canStartPictureInPictureAutomaticallyFromInline = true
        self.pip = pip
    }

    /// Takes the window away until the app next goes to the background.
    func hide() { pip?.stopPictureInPicture() }

    func close() {
        hide()
        pip = nil
    }
}

/// Keeps the view the window grows from behind the card.
struct ReplyWindowSource: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { ReplyWindow.source }
    func updateUIView(_ view: UIView, context: Context) {}
}

struct ReplyWindowView: View {
    @EnvironmentObject private var skydive: SkydiveController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                MobilerunMark().fill(Theme.foreground).frame(width: 14, height: 14)
                Text("ChatGPT").font(.footnote.weight(.semibold)).foregroundStyle(Theme.foreground)
                Spacer()
                Image(systemName: skydive.muted ? "mic.slash.fill" : "mic.fill").font(.footnote).foregroundStyle(Theme.muted)
            }
            Text(skydive.label ?? idle)
                .font(.callout)
                .foregroundStyle(skydive.label == nil ? Theme.muted : Theme.foreground)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(12)
        .background(Theme.card)
    }

    private var idle: String {
        guard skydive.phase == .live else { return "Connecting…" }
        return skydive.muted ? "Microphone off" : "Listening"
    }
}
