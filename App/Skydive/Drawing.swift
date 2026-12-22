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
    /// The screen as it is now.
    var capture: () -> CGImage? = { nil }
    private var inputNs = Int64.min

    /// `input` is when ChatGPT last touched the screen: the picture behind the marks is taken again after that.
    func add(_ mark: Mark, on size: CGSize, after input: Int64) {
        if marks.isEmpty || input != inputNs {
            screen = capture()
            inputNs = input
        }
        self.size = size
        var next = marks
        // Words written again, or over others, take their place.
        if case .text(let text, _, _, _, true) = mark {
            let area = mark.area
            next.removeAll {
                guard case .text(let old, _, _, _, true) = $0 else { return false }
                return $0.area.intersects(area) && (old == text || $0.area.contains(CGPoint(x: area.boundingBox.midX, y: area.boundingBox.midY)))
            }
        }
        if next.count >= Self.most { next.removeFirst() }
        marks = next + [mark]
    }

    /// Removes every mark the eraser passes over.
    func erase(_ points: [CGPoint], width: CGFloat) {
        let path = Mark.line(points, .black, width: max(width, 12), outlined: false).area
        marks.removeAll { $0.area.intersects(path) }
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
    /// The part of the screen the mark covers.
    var area: CGPath {
        switch self {
        case .line(_, _, let width, _):
            return path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
        case .box(_, let fill, _, let width):
            return fill == nil ? path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1) : path
        case .text(let text, let at, _, let size, _):
            let box = (text as NSString).boundingRect(
                with: CGSize(width: 40 * size, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin,
                attributes: [.font: UIFont.systemFont(ofSize: size)], context: nil)
            return CGPath(rect: CGRect(origin: at, size: box.size), transform: nil)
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
        let scale = min(size.width / drawing.size.width, size.height / drawing.size.height)
        let whole = CGRect(x: (size.width - drawing.size.width * scale) / 2, y: (size.height - drawing.size.height * scale) / 2,
                           width: drawing.size.width * scale, height: drawing.size.height * scale)
        let fit = CGAffineTransform(translationX: whole.minX, y: whole.minY).scaledBy(x: scale, y: scale)
        var context = context
        context.clip(to: Path(whole))
        if let screen = drawing.screen { context.draw(Image(decorative: screen, scale: 1), in: whole) }
        for mark in drawing.marks {
            let path = Path(mark.path).applying(fit)
            switch mark {
            case .line(_, let color, let width, let outlined): stroke(context, path, color, max(width * scale, outlined ? 2 : 1), outlined)
            case .box(_, let fill, let edge, let width):
                if let fill { context.fill(path, with: .color(Color(uiColor: fill))) }
                if let edge { stroke(context, path, edge, max(width * scale, 1), false) }
            case .text(let text, let at, let color, let size, let bubble):
                write(context, text, at.applying(fit), color, max(size * scale, bubble ? 11 : 9), bubble, whole)
            }
        }
    }

    private func stroke(_ context: GraphicsContext, _ path: Path, _ color: UIColor, _ width: CGFloat, _ outlined: Bool) {
        if outlined {
            let edge = color.isLight ? Color.black.opacity(0.6) : Color.white.opacity(0.7)
            context.stroke(path, with: .color(edge), style: StrokeStyle(lineWidth: width + 1.5, lineCap: .round, lineJoin: .round))
        }
        context.stroke(path, with: .color(Color(uiColor: color)), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    private func write(_ context: GraphicsContext, _ text: String, _ at: CGPoint, _ color: UIColor, _ size: CGFloat, _ bubble: Bool, _ whole: CGRect) {
        let ink = bubble && color.isDark ? .white : color
        let words = context.resolve(Text(text).font(.system(size: size, weight: .medium)).foregroundStyle(Color(uiColor: ink)))
        let pad: CGFloat = bubble ? 5 : 0
        // Words near the right edge move left before they wrap.
        let widest = words.measure(in: CGSize(width: whole.width - 2 * pad - 4, height: whole.height))
        let x = max(whole.minX + pad + 2, min(at.x, whole.maxX - widest.width - pad - 2))
        let y = max(whole.minY + pad + 2, min(at.y, whole.maxY - widest.height - pad - 2))
        let box = CGRect(x: x, y: y, width: widest.width, height: widest.height)
        if bubble {
            context.fill(Path(roundedRect: box.insetBy(dx: -pad, dy: -pad), cornerRadius: 6), with: .color(.black.opacity(0.85)))
        }
        context.draw(words, in: box)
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
