import UIKit
import XCTest
@testable import Skydive

final class ScreenPictureTests: XCTestCase {
    private func png(_ width: Int, _ height: Int, _ color: UIColor) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).pngData { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    func testScalesToTheShortEdgeAndKeepsTheShape() throws {
        let frame = try XCTUnwrap(ScreenPicture.decode(png(1320, 2868, .red), shortEdge: 540, captureNs: 7))
        XCTAssertEqual(frame.width, 540)
        XCTAssertEqual(frame.height, 1173)
        XCTAssertEqual(frame.stride, 540 * 4)
        XCTAssertEqual(frame.pixels.count, 540 * 1173 * 4)
        XCTAssertEqual(frame.captureNs, 7)
    }

    func testPixelsAreBgra() throws {
        let frame = try XCTUnwrap(ScreenPicture.decode(png(600, 1200, .red), shortEdge: 300, captureNs: 0))
        let middle = (frame.height / 2) * frame.stride + (frame.width / 2) * 4
        XCTAssertLessThan(frame.pixels[middle], 30)
        XCTAssertLessThan(frame.pixels[middle + 1], 30)
        XCTAssertGreaterThan(frame.pixels[middle + 2], 225)
    }

    func testSmallPicturesAreNotBlownUp() throws {
        let frame = try XCTUnwrap(ScreenPicture.decode(png(200, 400, .blue), shortEdge: 540, captureNs: 0))
        XCTAssertEqual(frame.width, 200)
        XCTAssertEqual(frame.height, 400)
    }

    func testJunkIsRefused() {
        XCTAssertNil(ScreenPicture.decode(Data([1, 2, 3]), shortEdge: 540, captureNs: 0))
    }
}
