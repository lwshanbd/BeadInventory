import XCTest
@testable import BeadInventory

/// 分区对齐模式切零件。切错了用户很难发现：两个零件粘成一块、水印被当成豆子，照着拼就是错的。
final class PartsSheetGridTests: XCTestCase {

    private let cell = 26.0
    private let origin = CGPoint(x: 37.4, y: 21.8)

    /// 灰底图纸：一个空心圆环套着小零件、一个只隔一格的长条、一颗孤零零的标记，外加阴影和斜水印
    private let art = [
        "#######.##",
        "#.....#.##",
        "#.WW..#.##",
        "#.WW..#.##",
        "#.....#.##",
        "#######.##",
        "..........",
        "...x......",
    ]

    private func sheet(bead: UIColor = UIColor(red: 0.45, green: 0.85, blue: 1, alpha: 1)) -> PartsWorkImage {
        let size = CGSize(width: 340, height: 270)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.82, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            func each(_ body: (Character, CGRect) -> Void) {
                for (r, row) in art.enumerated() {
                    for (c, mark) in row.enumerated() where mark != "." {
                        body(mark, CGRect(x: origin.x + Double(c) * cell, y: origin.y + Double(r) * cell,
                                          width: cell, height: cell))
                    }
                }
            }
            UIColor(white: 0, alpha: 0.35).setFill()
            each { _, rect in context.fill(rect.offsetBy(dx: -5, dy: 5)) }
            each { mark, rect in
                // W 跟底色一样，只靠黑线和字认
                (mark == "W" ? UIColor(white: 0.82, alpha: 1) : bead).setFill()
                context.fill(rect)
                UIColor.black.setStroke()
                let path = UIBezierPath(rect: rect)
                path.lineWidth = 2
                path.stroke()
                ("C4" as NSString).draw(at: CGPoint(x: rect.minX + 5, y: rect.minY + 5),
                                        withAttributes: [.font: UIFont.boldSystemFont(ofSize: 11)])
            }
            context.cgContext.rotate(by: -0.3)
            ("786548242" as NSString).draw(at: CGPoint(x: 20, y: 190), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 34), .foregroundColor: UIColor(white: 0, alpha: 0.25)])
        }
        return .whole(image)
    }

    private var calibration: PartsGridCalibration {
        PartsGridCalibration(cellWidth: cell / 340, cellHeight: cell / 270,
                             originX: origin.x / 340, originY: origin.y / 270)
    }

    func testCutsConnectedParts() {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let found = PartsSheetGrid.extract(work: sheet(), block: PartsGridBlock(rect: whole, calibration: calibration),
                                           within: whole, page: 0)
        XCTAssertEqual(found.singles, 1)
        let masks = found.parts.compactMap(\.beadMask).sorted { $0.joined() < $1.joined() }
        XCTAssertEqual(masks, [
            ["11", "11"],
            ["1111111", "1000001", "1022001", "1022001", "1000001", "1111111"],
            ["11", "11", "11", "11", "11", "11"],
        ].sorted { $0.joined() < $1.joined() })
        XCTAssertTrue(found.parts.allSatisfy(\.isGridConfirmed))
    }

    /// 合并、补框之后重新定格子：框里属于别的零件的豆子不能算进来，不然会多拼、多扣
    func testFillSkipsOtherParts() {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1), work = sheet()
        let found = PartsSheetGrid.extract(work: work, block: PartsGridBlock(rect: whole, calibration: calibration),
                                           within: whole, page: 0).parts
        let ring = found.first { $0.cols == 7 }!, inner = found.first { $0.beadMask == ["11", "11"] }!
        let redrawn = BeadPart(rowBand: 0, bounds: ring.bounds)
        XCTAssertEqual(PartsSheetGrid.fill(redrawn, others: [inner], work: work, calibration: calibration).beadMask, ring.beadMask)
    }

    /// 在「量格子」里单独对的零件：判色前得知道哪几格是豆子，中间的底色和水印不能算。
    /// 框得正好、整块都是豆子的那种，也不能把豆子当成底色（深色豆子才试得出来）。
    /// 几个一起补、又套在一起时，一颗豆子只能算一次。
    func testFillsMissingMasks() {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        for work in [sheet(), sheet(bead: UIColor(red: 0.6, green: 0.05, blue: 0.1, alpha: 1))] {
            let found = PartsSheetGrid.extract(work: work, block: PartsGridBlock(rect: whole, calibration: calibration),
                                               within: whole, page: 0).parts
            let bare = found.map { part in
                var copy = part
                copy.beadMask = nil
                return copy
            }
            let filled = PartsSheetGrid.fillMissingMasks(bare, all: bare, pages: PartsPages(single: work))
            XCTAssertEqual(filled.map(\.beadMask), found.map(\.beadMask))
            XCTAssertEqual(filled.map(\.gridRect?.width), found.map(\.gridRect?.width))
        }
    }

    /// 自动对的格线偏了小半格，边上就会多认、漏认豆子：只能用压准了的那张，一张都不准就得让用户自己对
    func testAlignRejectsShiftedGrid() {
        let ring = CGRect(x: calibration.originX, y: calibration.originY,
                          width: calibration.cellWidth * 7, height: calibration.cellHeight * 6)
        var shifted = calibration
        shifted.originX += shifted.cellWidth / 3
        for bead in [UIColor(red: 0.45, green: 0.85, blue: 1, alpha: 1), UIColor(white: 0.13, alpha: 1)] {
            let work = sheet(bead: bead)
            XCTAssertNil(PartsSheetGrid.align(ring, candidates: [shifted], work: work))
            XCTAssertEqual(PartsSheetGrid.align(ring, candidates: [shifted, calibration], work: work), calibration)
        }
    }

    /// 一颗豆子都认不出来，不能当成整块都是空的，不然这个零件会一声不吭地变成 0 颗
    func testKeepsUnreadablePartsUnmasked() {
        let work = sheet()
        let blank = BeadPart(rowBand: 0, bounds: CGRect(x: 1.5 * cell / 340 + origin.x / 340, y: 6.1 * cell / 270 + origin.y / 270,
                                                        width: 1.5 * cell / 340, height: 0.8 * cell / 270))
        XCTAssertNil(PartsSheetGrid.fill(blank, others: [], work: work, calibration: calibration).beadMask)
        // 零件区缩小之后，零件整个落在工作图外面
        let cropped = PartsWorkImage(image: work.image, region: CGRect(x: 0, y: 0, width: 0.2, height: 0.2))
        let outside = BeadPart(rowBand: 0, bounds: CGRect(x: 0.9, y: 0.9, width: 0.05, height: 0.05))
        let small = PartsGridCalibration(cellWidth: 0.01, cellHeight: 0.01, originX: 0, originY: 0)
        XCTAssertNil(PartsSheetGrid.fill(outside, others: [], work: cropped, calibration: small).beadMask)
    }
}
