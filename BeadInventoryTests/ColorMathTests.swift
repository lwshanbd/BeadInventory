import XCTest
@testable import BeadInventory

/// 拼图模式色彩转换 + ΔE 数学的回归测试。
/// 这些是纯函数，一个 sign flip 或通道交换就能毁掉整个识别。
final class ColorMathTests: XCTestCase {

    // MARK: - rgbFromHex

    func testRgbFromHex_withHash() {
        let rgb = GridCellSampler.rgbFromHex("#FF8000")
        XCTAssertNotNil(rgb)
        XCTAssertEqual(rgb?.r, 255)
        XCTAssertEqual(rgb?.g, 128)
        XCTAssertEqual(rgb?.b, 0)
    }

    // MARK: - lab(forHex:)

    func testLabFromHex_white() {
        let lab = GridCellSampler.lab(forHex: "#FFFFFF")
        XCTAssertNotNil(lab)
        XCTAssertEqual(lab!.l, 100, accuracy: 0.1)
        XCTAssertEqual(lab!.a, 0, accuracy: 0.5)
        XCTAssertEqual(lab!.b, 0, accuracy: 0.5)
    }

    func testLabFromHex_grayHasZeroChroma() {
        let lab = GridCellSampler.lab(forHex: "#808080")
        XCTAssertNotNil(lab)
        // 中灰：L 在中间，a/b 接近 0（无色度）
        XCTAssertEqual(lab!.a, 0, accuracy: 1)
        XCTAssertEqual(lab!.b, 0, accuracy: 1)
        XCTAssertGreaterThan(lab!.l, 30)
        XCTAssertLessThan(lab!.l, 70)
    }
}
