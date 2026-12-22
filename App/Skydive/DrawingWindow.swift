import AVKit
import Combine
import SwiftUI

/// A Picture in Picture window over the app in front, for what ChatGPT draws: iOS lets no app draw on another.
/// iOS opens it when the app goes to the background, and never later, so it is there for the whole session:
/// low and wide until there is a drawing, then in the shape of the screen.
@MainActor
final class DrawingWindow {
    static var available: Bool { AVPictureInPictureController.isPictureInPictureSupported() }
    /// What iOS grows the window from: it only opens one for a view that is on screen.
    static let source = UIView()
    /// iOS sets the size itself and takes only the shape from here. Of the shapes tried, this one covers the least.
    private static let waiting = CGSize(width: 320, height: 140)

    private var pip: AVPictureInPictureController?
    private var resizing: AnyCancellable?

    func open(_ drawing: Drawing) {
        guard pip == nil, Self.available else { return }
        let host = UIHostingController(rootView: DrawingView(drawing: drawing))
        let window = AVPictureInPictureVideoCallViewController()
        window.addChild(host)
        host.view.frame = window.view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.view.addSubview(host.view)
        host.didMove(toParent: window)
        resizing = drawing.$marks.map(\.isEmpty).removeDuplicates().sink { [weak window] empty in
            window?.preferredContentSize = empty ? Self.waiting : drawing.size
        }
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
        resizing = nil
    }
}

/// Keeps the view the window grows from behind the card.
struct DrawingWindowSource: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { DrawingWindow.source }
    func updateUIView(_ view: UIView, context: Context) {}
}
