import SwiftUI

/// What ChatGPT has drawn, over a picture of the screen it was drawn on. Points and sizes are in screen points.
@MainActor
final class Drawing: ObservableObject {
    enum Mark: Equatable {
        /// `outlined` adds a thin contrasting edge, which keeps the line visible on any screen.
        case line([CGPoint], UIColor, width: CGFloat, outlined: Bool)
        case box(CGRect, fill: UIColor?, edge: UIColor?, width: CGFloat)
        /// `bubble` puts a dark note behind the words, which then read on any screen.
        case text(String, at: CGPoint, UIColor, size: CGFloat, bubble: Bool)
    }

    private static let most = 80

    @Published private(set) var marks: [Mark] = []
    private(set) var screen: CGImage?
    private(set) var size = CGSize.zero
    /// The screen as it was at a time.
    var capture: (Int64) -> CGImage? = { _ in nil }
    private var screenNs = Int64.min
    /// Marks planned within this of the picture behind them go on it too: later ones show the window itself,
    /// over whatever it covers.
    private static let sameScreenNs: Int64 = 3_000_000_000

    /// `planned` is when the picture the mark was planned on was taken, and `input` when ChatGPT last touched
    /// the screen.
    func add(_ mark: Mark, on size: CGSize, planned: Int64, input: Int64) {
        if marks.isEmpty || (screenNs < input && planned >= input) || planned - screenNs > Self.sameScreenNs {
            screen = capture(planned)
            screenNs = planned
        }
        self.size = size
        var next = marks
        // Words written again, or over others, take their place.
        if case .text(let text, _, _, _, true) = mark {
            let box = mark.area(on: size).boundingBox
            next.removeAll {
                guard case .text(let old, _, _, _, true) = $0 else { return false }
                let under = $0.area(on: size).boundingBox
                return under.intersects(box) && (old == text || under.contains(CGPoint(x: box.midX, y: box.midY)))
            }
        }
        if next.count >= Self.most { next.removeFirst() }
        marks = next + [mark]
    }

    /// Removes every mark the eraser passes over.
    func erase(_ points: [CGPoint], width: CGFloat) {
        let path = Mark.line(points, .black, width: max(width, 12), outlined: false).area(on: size)
        marks.removeAll { $0.area(on: size).intersects(path) }
    }

    func clear() {
        if marks.isEmpty { return }
        marks = []
        screen = nil
    }

    /// A color name or #rgb, #rrggbb or #rrggbbaa.
    static func color(_ value: String) -> UIColor? {
        let v = value.trimmingCharacters(in: .whitespaces).lowercased()
        if let hex = named[v] { return rgba(hex) }
        guard v.hasPrefix("#"), var n = UInt32(v.dropFirst(), radix: 16) else { return nil }
        switch v.count {
        case 4:
            let (r, g, b) = (n >> 8 & 15, n >> 4 & 15, n & 15)
            n = r * 17 << 24 | g * 17 << 16 | b * 17 << 8 | 255
        case 7: n = n << 8 | 255
        case 9: break
        default: return nil
        }
        return rgba(n)
    }

    private static func rgba(_ n: UInt32) -> UIColor {
        UIColor(red: CGFloat(n >> 24) / 255, green: CGFloat(n >> 16 & 255) / 255, blue: CGFloat(n >> 8 & 255) / 255, alpha: CGFloat(n & 255) / 255)
    }

    private static let named: [String: UInt32] = [
        "white": 0xFFFFFFFF, "black": 0x111111FF, "red": 0xFF4D4FFF, "green": 0x2FBF71FF, "blue": 0x3D7BFFFF, "yellow": 0xFFD43BFF,
        "orange": 0xFF922BFF, "purple": 0x9B5DE5FF, "pink": 0xFF6FB5FF, "gray": 0x8A8F98FF, "grey": 0x8A8F98FF,
    ]
}

extension Drawing.Mark {
    /// Words as they are shown: large enough to read in the window, and moved to fit on the screen.
    struct Words {
        let string: NSAttributedString
        let box: CGRect
        /// The note around the words, or the words alone.
        let outer: CGRect
        let corner: CGFloat

        init(_ text: String, at: CGPoint, _ color: UIColor, size: CGFloat, bubble: Bool, on screen: CGSize) {
            let size = max(size, screen.width * (bubble ? 0.055 : 0.04))
            let pad = bubble ? size * 0.45 : 0
            string = NSAttributedString(string: text, attributes: [
                .font: UIFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: bubble && color.isDark ? .white : color,
            ])
            let edge = pad + size * 0.2
            let room = CGSize(width: screen.width - 2 * edge, height: .greatestFiniteMagnitude)
            let fit = string.boundingRect(with: room, options: .usesLineFragmentOrigin, context: nil).size
            let (width, height) = (ceil(fit.width), ceil(fit.height))
            box = CGRect(x: max(edge, min(at.x, screen.width - width - edge)), y: max(edge, min(at.y, screen.height - height - edge)),
                         width: width, height: height)
            outer = box.insetBy(dx: -pad, dy: -pad)
            corner = size * 0.5
        }
    }

    /// The part of the screen the mark covers.
    func area(on screen: CGSize) -> CGPath {
        switch self {
        case .line(_, _, let width, _):
            return path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
        case .box(_, let fill, _, let width):
            return fill == nil ? path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1) : path
        case .text(let text, let at, let color, let size, let bubble):
            return CGPath(rect: Words(text, at: at, color, size: size, bubble: bubble, on: screen).outer, transform: nil)
        }
    }

    var path: CGPath {
        let path = CGMutablePath()
        switch self {
        case .line(let points, _, _, _):
            guard let first = points.first else { break }
            path.move(to: first)
            // A dot is a line too short to see, with round ends.
            if points.count == 1 { path.addLine(to: CGPoint(x: first.x + 0.1, y: first.y)) }
            for point in points.dropFirst() { path.addLine(to: point) }
        case .box(let rect, _, _, _): path.addRect(rect)
        case .text: break
        }
        return path
    }
}

/// The last few seconds of the screen, for finding what a drawing was planned on. Only the newest frame is
/// always here: the others are `gapNs` apart, since each takes megabytes.
struct RecentFrames {
    private static let gapNs: Int64 = 400_000_000
    private static let most = 12
    private var frames: [RunnerClient.Frame] = []

    mutating func add(_ frame: RunnerClient.Frame) {
        if frames.count > 1, frames[frames.count - 1].captureNs - frames[frames.count - 2].captureNs < Self.gapNs { frames.removeLast() }
        frames.append(frame)
        if frames.count > Self.most { frames.removeFirst() }
    }

    /// The frame taken closest to `captureNs`.
    func at(_ captureNs: Int64) -> RunnerClient.Frame? { frames.min { abs($0.captureNs - captureNs) < abs($1.captureNs - captureNs) } }
}

/// The drawing on its picture of the screen, as large as fits.
struct DrawingView: View {
    @ObservedObject var drawing: Drawing

    var body: some View {
        if drawing.marks.isEmpty {
            HStack(spacing: 8) {
                MobilerunMark().fill(Theme.muted).frame(width: 14, height: 14)
                Text("ChatGPT draws here").font(.footnote).foregroundStyle(Theme.muted)
            }
            .minimumScaleFactor(0.6)
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.card)
        } else {
            Canvas(rendersAsynchronously: false) { context, size in paint(context, size) }
                .background(.black)
        }
    }

    private func paint(_ context: GraphicsContext, _ size: CGSize) {
        let screen = drawing.size
        let scale = min(size.width / screen.width, size.height / screen.height)
        // From here on in screen points.
        var context = context
        context.translateBy(x: (size.width - screen.width * scale) / 2, y: (size.height - screen.height * scale) / 2)
        context.scaleBy(x: scale, y: scale)
        let whole = CGRect(origin: .zero, size: screen)
        context.clip(to: Path(whole))
        if let picture = drawing.screen { context.draw(Image(decorative: picture, scale: 1), in: whole) }
        for mark in drawing.marks {
            switch mark {
            case .line(_, let color, let width, let outlined):
                let shown = max(width, (outlined ? 2 : 1) / scale)
                if outlined { stroke(context, mark.path, color.isLight ? .black.opacity(0.6) : .white.opacity(0.7), shown + 1.5 / scale) }
                stroke(context, mark.path, Color(uiColor: color), shown)
            case .box(_, let fill, let edge, let width):
                if let fill { context.fill(Path(mark.path), with: .color(Color(uiColor: fill))) }
                if let edge { stroke(context, mark.path, Color(uiColor: edge), max(width, 1 / scale)) }
            case .text(let text, let at, let color, let size, let bubble):
                let words = Drawing.Mark.Words(text, at: at, color, size: size, bubble: bubble, on: screen)
                if bubble { context.fill(Path(roundedRect: words.outer, cornerRadius: words.corner), with: .color(.black.opacity(0.85))) }
                context.withCGContext { cg in
                    UIGraphicsPushContext(cg)
                    words.string.draw(with: words.box, options: .usesLineFragmentOrigin, context: nil)
                    UIGraphicsPopContext()
                }
            }
        }
    }

    private func stroke(_ context: GraphicsContext, _ path: CGPath, _ color: Color, _ width: CGFloat) {
        context.stroke(Path(path), with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
}

private extension UIColor {
    private var luminance: CGFloat {
        var (r, g, b): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        getRed(&r, green: &g, blue: &b, alpha: nil)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    var isLight: Bool { luminance > 0.6 }
    var isDark: Bool { luminance < 0.25 }
}
