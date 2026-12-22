import XCTest
@testable import Autopilot

@MainActor
final class DrawingTests: XCTestCase {
    private let size = CGSize(width: 400, height: 800)
    private let drawing = Drawing()

    private func line(_ points: [CGPoint]) -> Drawing.Mark { .line(points, .red, width: 4, outlined: true) }

    private func note(_ text: String, _ x: CGFloat, _ y: CGFloat) -> Drawing.Mark {
        .text(text, at: CGPoint(x: x, y: y), .white, size: 20, bubble: true)
    }

    func testMarksGoOnThePictureTheyWerePlannedOn() {
        let second: Int64 = 1_000_000_000
        var taken: [Int64] = []
        drawing.capture = { taken.append($0); return nil }
        func draw(_ planned: Int64, input: Int64 = 0) {
            drawing.add(line([.zero, CGPoint(x: 9, y: 9)]), on: size, planned: planned, input: input)
        }
        draw(10 * second)
        draw(11 * second)
        // One drawing, one picture.
        XCTAssertEqual(taken, [10 * second])
        // A touch, but this was still planned before it.
        draw(11 * second, input: 12 * second)
        XCTAssertEqual(taken, [10 * second])
        draw(12 * second, input: 12 * second)
        draw(16 * second, input: 12 * second)
        XCTAssertEqual(taken, [10 * second, 12 * second, 16 * second])
        drawing.clear()
        XCTAssertTrue(drawing.marks.isEmpty)
        draw(16 * second, input: 12 * second)
        XCTAssertEqual(taken.count, 4)
    }

    func testRecentFramesKeepTheScreenAsItWas() {
        var recent = RecentFrames()
        XCTAssertNil(recent.at(0))
        func frame(_ ms: Int64) -> RunnerClient.Frame { .init(pixels: Data(), width: 1, height: 1, stride: 4, captureNs: ms * 1_000_000) }
        func at(_ ms: Int64) -> Int64? { recent.at(ms * 1_000_000).map { $0.captureNs / 1_000_000 } }
        for ms in stride(from: Int64(0), through: 2000, by: 33) { recent.add(frame(ms)) }
        XCTAssertEqual(at(5000), 1980)
        for ms in stride(from: Int64(0), through: 1980, by: 90) { XCTAssertLessThanOrEqual(abs(at(ms)! - ms), 250, "\(ms)") }
        for ms in stride(from: Int64(3000), through: 60_000, by: 1000) { recent.add(frame(ms)) }
        XCTAssertEqual(at(0), 49_000)
        XCTAssertEqual(at(57_100), 57_000)
    }

    func testANoteAtTheEdgeIsErasedWhereItIsShown() throws {
        let edge = note("Tap here to see your name", 390, 790)
        drawing.add(edge, on: size, planned: 0, input: 0)
        let shown = edge.area(on: size).boundingBox
        XCTAssertTrue(CGRect(origin: .zero, size: size).contains(shown))
        drawing.erase([CGPoint(x: 398, y: 300), CGPoint(x: 398, y: 500)], width: 10)
        XCTAssertEqual(drawing.marks, [edge])
        drawing.erase([CGPoint(x: shown.minX + 10, y: shown.midY), CGPoint(x: shown.minX + 20, y: shown.midY)], width: 10)
        XCTAssertTrue(drawing.marks.isEmpty)
    }

    func testTheEraserTakesOnlyWhatItPassesOver() {
        let far = line([CGPoint(x: 0, y: 700), CGPoint(x: 300, y: 700)])
        let frame = Drawing.Mark.box(CGRect(x: 50, y: 300, width: 300, height: 300), fill: nil, edge: .red, width: 4)
        for mark in [line([CGPoint(x: 0, y: 100), CGPoint(x: 300, y: 100)]), far, frame] { drawing.add(mark, on: size, planned: 0, input: 0) }
        // Down through the first line, and on inside the frame without touching its edge.
        drawing.erase([CGPoint(x: 200, y: 50), CGPoint(x: 200, y: 150)], width: 10)
        drawing.erase([CGPoint(x: 200, y: 400), CGPoint(x: 200, y: 500)], width: 10)
        XCTAssertEqual(drawing.marks, [far, frame])
    }

    func testANoteWrittenAgainTakesThePlaceOfTheOldOne() {
        drawing.add(note("Tap here", 40, 100), on: size, planned: 0, input: 0)
        drawing.add(note("Tap here", 44, 103), on: size, planned: 0, input: 0)
        drawing.add(note("Then here", 40, 500), on: size, planned: 0, input: 0)
        XCTAssertEqual(drawing.marks, [note("Tap here", 44, 103), note("Then here", 40, 500)])
    }

    func testColors() {
        XCTAssertEqual(Drawing.color("#ff0000"), UIColor(red: 1, green: 0, blue: 0, alpha: 1))
        XCTAssertEqual(Drawing.color("#0F0"), UIColor(red: 0, green: 1, blue: 0, alpha: 1))
        XCTAssertEqual(Drawing.color("#0000ff00"), UIColor(red: 0, green: 0, blue: 1, alpha: 0))
        XCTAssertNotNil(Drawing.color(" Red "))
        for bad in ["", "#12", "#12345", "sparkly", "#gggggg"] { XCTAssertNil(Drawing.color(bad), bad) }
    }

    func testAPictureOfTheScreenKeepsItsColors() throws {
        // One blue and one red pixel, as the screen arrives: blue, green, red, then an unused byte.
        let frame = RunnerClient.Frame(pixels: Data([255, 0, 0, 0, 0, 0, 255, 0]), width: 2, height: 1, stride: 8, captureNs: 0)
        let image = try XCTUnwrap(frame.image)
        var out = [UInt8](repeating: 0, count: 8)
        let context = try XCTUnwrap(CGContext(data: &out, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 8,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 2, height: 1))
        XCTAssertEqual(Array(out[0..<3]), [0, 0, 255])
        XCTAssertEqual(Array(out[4..<7]), [255, 0, 0])
    }
}
