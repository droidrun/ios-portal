import SwiftUI
import UIKit

/// Mobilerun design tokens, light and dark, as in the Android Portal.
enum Theme {
    static let background = Color("Background")
    static let card = dynamic(0xFFFDFA, 0x161311)
    static let foreground = dynamic(0x272320, 0xE6E4E1)
    static let muted = dynamic(0x76706C, 0x9C9793)
    static let primary = dynamic(0x4566D9, 0x73A0FF)
    static let primaryForeground = dynamic(0xF7F8FC, 0x0E111B)
    static let secondary = dynamic(0xF3F0EA, 0x24211F)
    static let border = dynamic(0xE6E4E0, 0x24211F)
    static let destructive = dynamic(0xC74C41, 0xC5372F)
    static let destructiveForeground = dynamic(0xFDFCF9, 0xF0EEEB)
    static let success = dynamic(0x2E9E62, 0x4CC38A)

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) })
    }

    private static func rgb(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
}

/// The Mobilerun M mark, drawn from the same paths as the Android vector.
struct MobilerunMark: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 292.76
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        // Path.addLines starts a new piece at its first point, so each piece is drawn line by line.
        func piece(_ start: CGPoint, _ rest: [CGPoint]) {
            path.move(to: start)
            for point in rest { path.addLine(to: point) }
        }
        piece(p(233.97, 274.2), [p(292.76, 274.2), p(292.76, 212.45), p(233.97, 212.45)])
        path.closeSubpath()

        piece(p(116.99, 151.09), [p(116.99, 274.2), p(172.65, 212.45), p(172.65, 151.09), p(233.97, 151.09), p(233.97, 212.45), p(290.28, 154.62)])
        path.addCurve(to: p(292.76, 148.54), control1: p(291.87, 152.99), control2: p(292.76, 150.81))
        path.addLine(to: p(292.76, 29.86))
        path.addCurve(to: p(285.37, 27.11), control1: p(292.76, 25.97), control2: p(287.91, 24.16))
        for point in [p(233.97, 86.62), p(172.65, 86.62)] { path.addLine(to: point) }
        path.closeSubpath()

        piece(p(0, 151.09), [p(0, 274.2), p(55.66, 212.45), p(55.66, 151.09), p(116.98, 151.09), p(116.98, 86.62), p(55.66, 86.62)])
        path.closeSubpath()
        return path
    }
}
