import XCTest
@testable import BeadInventory

/// 分区对齐。判错了用户看不见：没对上的零件被当成对上了，格子会整片错位，照着拼就是错的。
final class PartsSheetGridTests: XCTestCase {

    private let sheet = CGSize(width: 6000, height: 10000)

    /// 32 像素一格、原点 (7, 14)，外框四边都带 3.5 像素描边
    private func part(col: Int, row: Int, cols: Int, rows: Int, shift: Double = 0) -> BeadPart {
        let x = 7 + Double(col) * 32 + shift, y = 14 + Double(row) * 32
        return BeadPart(rowBand: 0, bounds: CGRect(
            x: (x - 3.5) / 6000, y: (y - 3.5) / 10000,
            width: (Double(cols) * 32 + 7) / 6000, height: (Double(rows) * 32 + 7) / 10000))
    }

    private var aligned: [BeadPart] {
        [part(col: 10, row: 80, cols: 15, rows: 9), part(col: 40, row: 80, cols: 21, rows: 15),
         part(col: 100, row: 90, cols: 4, rows: 5), part(col: 160, row: 120, cols: 3, rows: 2),
         part(col: 12, row: 200, cols: 12, rows: 12), part(col: 150, row: 205, cols: 17, rows: 11)]
    }

    /// 量出来的格距差了千分之三，也要能靠零件外框收准；错开小半格的零件不能混进来。
    func testStrayPartIsLeftOut() {
        let stray = part(col: 70, row: 130, cols: 10, rows: 8, shift: 13)
        var parts = aligned + [stray]
        let seed = PartsGridCalibration(cellWidth: 32.09 / 6000, cellHeight: 32.09 / 10000)
        let fit = PartsSheetGrid.refine(seed, bounds: parts.map(\.bounds), sheet: sheet)
        XCTAssertEqual(fit.cellWidth * 6000, 32, accuracy: 0.005)

        let block = PartsGridBlock(rect: CGRect(x: 0, y: 0, width: 1, height: 1), calibration: fit)
        PartsSheetGrid.apply([block], to: &parts, page: 0, keepingConfirmed: false)
        XCTAssertEqual(parts.filter(\.isGridConfirmed).map(\.id), aligned.indices.map { parts[$0].id })
        XCTAssertFalse(parts.last!.isGridConfirmed)
        XCTAssertEqual(parts[0].cols, 15)
        XCTAssertEqual(parts[0].rows, 9)
        XCTAssertEqual(parts[0].gridRect!.minX * 6000, 7 + 320, accuracy: 0.5)
    }

    /// 两块区域各有各的格线，各自对齐
    func testBlocksKeepTheirOwnGrid() {
        let left = [part(col: 5, row: 80, cols: 9, rows: 9), part(col: 30, row: 100, cols: 6, rows: 5),
                    part(col: 60, row: 150, cols: 8, rows: 7)]
        let right = [part(col: 100, row: 80, cols: 9, rows: 9, shift: 15), part(col: 130, row: 100, cols: 6, rows: 5, shift: 15),
                     part(col: 160, row: 150, cols: 8, rows: 7, shift: 15)]
        let seed = PartsGridCalibration(cellWidth: 32.0 / 6000, cellHeight: 32.0 / 10000)
        let blocks = [(left, 0.0), (right, 0.5)].map { parts, x in
            PartsGridBlock(rect: CGRect(x: x, y: 0, width: 0.5, height: 1),
                           calibration: PartsSheetGrid.refine(seed, bounds: parts.map(\.bounds), sheet: sheet))
        }
        var all = left + right
        PartsSheetGrid.apply(blocks, to: &all, page: 0, keepingConfirmed: false)
        XCTAssertTrue(all.allSatisfy(\.isGridConfirmed))
        XCTAssertEqual(all[3].gridRect!.minX * 6000, 7 + 3200 + 15, accuracy: 0.5)
    }

    /// 判过色的零件不能换网格：格子内容是按旧行列数存的
    func testClassifiedPartIsUntouched() {
        var parts = aligned
        parts[0].rows = 1; parts[0].cols = 1; parts[0].cells = [[.anyColor]]
        let c = PartsGridCalibration(cellWidth: 32.0 / 6000, cellHeight: 32.0 / 10000,
                                     originX: 7.0 / 6000, originY: 14.0 / 10000)
        PartsSheetGrid.apply([PartsGridBlock(rect: CGRect(x: 0, y: 0, width: 1, height: 1), calibration: c)],
                             to: &parts, page: 0, keepingConfirmed: false)
        XCTAssertEqual(parts[0].cols, 1)
        XCTAssertNil(parts[0].gridRect)
    }
}
