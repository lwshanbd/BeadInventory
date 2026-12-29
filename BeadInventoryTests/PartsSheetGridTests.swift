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

    /// 藏青豆子配深灰格线：线比豆子还浅
    private let navy = UIColor(red: 0.22, green: 0.18, blue: 0.47, alpha: 1), gray = UIColor(white: 0.4, alpha: 1)

    private func sheet(bead: UIColor = UIColor(red: 0.45, green: 0.85, blue: 1, alpha: 1), line: UIColor = .black) -> PartsWorkImage {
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
                line.setStroke()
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
        for work in [sheet(), sheet(bead: navy, line: gray)] {
            let found = PartsSheetGrid.extract(work: work, block: PartsGridBlock(rect: whole, calibration: calibration),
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
    }

    /// 有的图纸格线是灰的，不比藏青、蓝、棕这些豆子暗，只认暗线的话它们会整片消失。手上的真图纸线都偏黑，看不出来，
    /// 所以把颜色均匀取 64 个，各画两行三列的一小块，一块都不能少。最下面一排另外画：
    /// - 棕色的，压缩之后跟灰线分不开；藏青的，正中间那格四边的线糊没了。这两块也是零件；
    /// - 标题的粗笔画，跟格线颜色差不多，没盖满一格，不是零件；
    /// - 深色的像素插画，一格一个颜色，不是零件；
    /// - 浅粉的插画，花纹很淡，不是零件。右边紧挨着的两排是同一个颜色的豆子，这块才是。
    func testEveryColorSurvivesGrayLines() throws {
        let side = 18.0, size = CGSize(width: 33 * side, height: 29 * side), format = UIGraphicsImageRendererFormat()
        format.scale = 1
        func color(_ r: Double, _ g: Double, _ b: Double) -> UIColor { UIColor(red: r, green: g, blue: b, alpha: 1) }
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            func cell(_ row: Int, _ col: Int, _ fill: UIColor, line: UIColor? = nil, code: UIColor? = nil) {
                let rect = CGRect(x: Double(col) * side, y: Double(row) * side, width: side, height: side)
                fill.setFill()
                context.fill(rect)
                if let code {
                    ("A" as NSString).draw(at: CGPoint(x: rect.minX + 5, y: rect.minY + 3),
                                           withAttributes: [.font: UIFont.systemFont(ofSize: 10), .foregroundColor: code])
                }
                line?.setStroke()
                if line != nil { context.cgContext.stroke(rect, width: 1.5) }
            }
            color(0.89, 0.91, 0.97).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for i in 0..<64 {
                let rgb = [i / 16, i / 4 % 4, i % 4].map { 0.125 + 0.25 * Double($0) }
                // 深色格子上印浅色的字
                let code = UIColor(white: rgb.reduce(0, +) < 1.5 ? 0.9 : 0.1, alpha: 1)
                for k in 0..<6 { cell(i / 8 * 3 + 1 + k / 3, i % 8 * 4 + 1 + k % 3, color(rgb[0], rgb[1], rgb[2]), line: gray, code: code) }
            }
            for k in 0..<6 { cell(25 + k / 3, 1 + k % 3, color(0.47, 0.35, 0.33), line: gray) }
            for k in 0..<9 { cell(25 + k / 3, 5 + k % 3, navy, line: gray) }
            navy.setFill()
            context.fill(CGRect(x: 6 * side - 2, y: 26 * side - 2, width: side + 4, height: side + 4))
            color(0.47, 0.35, 0.33).setFill()
            context.fill(CGRect(x: 9 * side, y: 25 * side, width: 0.8 * side, height: 3 * side))
            for k in 0..<18 { cell(25 + k / 6, 11 + k % 6, (k / 6 + k) % 2 == 0 ? color(0.55, 0.27, 0.12) : color(0.48, 0.33, 0.2)) }
            for k in 0..<18 { cell(25 + k / 6, 20 + k % 6, color(0.98, 0.88, 0.9), line: color(0.82, 0.86, 0.98)) }
            for k in 0..<6 { cell(25 + k / 3, 26 + k % 3, color(0.98, 0.88, 0.9), line: gray) }
        }
        // 图纸多半压缩过，细线的颜色会糊
        let work = PartsWorkImage.whole(try XCTUnwrap(image.jpegData(compressionQuality: 0.8).flatMap(UIImage.init)))
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let grid = PartsGridCalibration(cellWidth: side / size.width, cellHeight: side / size.height, originX: 0, originY: 0)
        let found = PartsSheetGrid.extract(work: work, block: PartsGridBlock(rect: whole, calibration: grid), within: whole, page: 0).parts
        // 第几块：从左到右、从上到下数。64 是棕色的，65 是藏青的，70 是浅粉的
        let drawn = found.map { Int(($0.bounds.minY * 29).rounded()) / 3 * 8 + Int(($0.bounds.minX * 33).rounded()) / 4 }
        XCTAssertEqual(drawn.sorted(), Array(0..<66) + [70])
        for (i, part) in zip(drawn, found) { XCTAssertEqual(part.beadMask, Array(repeating: "111", count: i == 65 ? 3 : 2)) }
    }

    /// 浅蓝底上的深灰「任意色」，颜色正好是底色压暗一半，又不印色号，以前整圈被当成阴影。
    /// 圆环里面有渐变的阴影，右边还有一条方框线穿过两个零件之间，都不能算豆子。
    func testGrayBeadsAreNotShadows() throws {
        let side = 24.0, art = ["GGGG.AA", "G..G.AA", "G..G.AA", "GGGG.AA"], format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 11 * side, height: 8 * side)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(red: 0.847, green: 0.95, blue: 0.965, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let shadow = CGGradient(colorsSpace: nil, colors: [UIColor(white: 0, alpha: 0.5).cgColor, UIColor.clear.cgColor] as CFArray, locations: nil)!
            context.cgContext.saveGState()
            context.cgContext.clip(to: CGRect(x: 3 * side, y: 3 * side, width: 2 * side, height: 2 * side))
            context.cgContext.drawLinearGradient(shadow, start: CGPoint(x: 3 * side, y: 0), end: CGPoint(x: 5 * side, y: 0), options: [])
            context.cgContext.restoreGState()
            UIColor(red: 0.32, green: 0.64, blue: 0.92, alpha: 1).setFill()
            context.fill(CGRect(x: 6 * side + 7, y: 0, width: 9, height: size.height))
            for (r, row) in art.enumerated() {
                for (c, mark) in row.enumerated() where mark != "." {
                    let rect = CGRect(x: Double(c + 2) * side, y: Double(r + 2) * side, width: side, height: side)
                    (mark == "G" ? UIColor(red: 0.45, green: 0.49, blue: 0.486, alpha: 1) : UIColor(red: 0.68, green: 0.99, blue: 1, alpha: 1)).setFill()
                    context.fill(rect)
                    UIColor.black.setStroke()
                    context.cgContext.stroke(rect, width: 1.5)
                    guard mark == "A" else { continue }
                    ("A" as NSString).draw(at: CGPoint(x: rect.minX + 8, y: rect.minY + 6), withAttributes: [.font: UIFont.systemFont(ofSize: 10)])
                }
            }
        }
        let work = PartsWorkImage.whole(try XCTUnwrap(image.jpegData(compressionQuality: 0.8).flatMap(UIImage.init)))
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let grid = PartsGridCalibration(cellWidth: 1 / 11, cellHeight: 1 / 8, originX: 0, originY: 0)
        let found = PartsSheetGrid.extract(work: work, block: PartsGridBlock(rect: whole, calibration: grid), within: whole, page: 0).parts
        XCTAssertEqual(found.sorted { $0.bounds.minX < $1.bounds.minX }.map(\.beadMask), [["1111", "1001", "1001", "1111"], ["11", "11", "11", "11"]])
    }

    /// 有的图纸空白处也印满浅色格线。以前会把空白当成豆子，圈上面一半，连下面没圈的也选上了；黑豆子反而成了底色。
    /// 第二张是深色底，浅豆子排得很密，圈的边上几乎全是豆子，不能反过来把它们当成空白。
    func testBlankCellsWithLinesAreNotBeads() {
        let side = 20.0, black = UIColor(white: 0.12, alpha: 1), format = UIGraphicsImageRendererFormat()
        format.scale = 1
        // K 黑的，线压在上面看不出来；G 绿的，W 跟白纸一个颜色
        func cut(_ art: [String], paper: UIColor, ruled: UIColor?, zone rows: Int) -> [[String]?] {
            let size = CGSize(width: Double(art[0].count) * side, height: Double(art.count) * side)
            let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
                paper.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                for beads in [false, true] {
                    for (r, row) in art.enumerated() {
                        for (c, mark) in row.enumerated() where (mark != ".") == beads {
                            let rect = CGRect(x: Double(c) * side, y: Double(r) * side, width: side, height: side)
                            if beads {
                                (mark == "K" ? black : mark == "G" ? UIColor(red: 0.8, green: 0.89, blue: 0.65, alpha: 1) : .white).setFill()
                                context.fill(rect)
                                ("A" as NSString).draw(at: CGPoint(x: rect.minX + 6, y: rect.minY + 4), withAttributes: [
                                    .font: UIFont.systemFont(ofSize: 10), .foregroundColor: UIColor(white: mark == "K" ? 0.6 : 0.2, alpha: 1)])
                            }
                            if let line = beads ? black : ruled {
                                line.setStroke()
                                context.cgContext.stroke(rect, width: 1.5)
                            }
                        }
                    }
                }
            }
            let grid = PartsGridCalibration(cellWidth: side / size.width, cellHeight: side / size.height, originX: 0, originY: 0)
            let zone = CGRect(x: 0, y: 0, width: 1, height: Double(rows) / Double(art.count))
            return PartsSheetGrid.extract(work: .whole(image), block: PartsGridBlock(rect: zone, calibration: grid),
                                          within: CGRect(x: 0, y: 0, width: 1, height: 1), page: 0).parts.map(\.beadMask)
        }
        let light = ["..............", ".KKKKK..GGGGG.", ".KKKKK..GWWWG.", ".KKKKK..GGGGG.", "..............", "..............",
                     ".GGGGG..KKKKK.", ".GGGGG..KKKKK.", ".............."]
        XCTAssertEqual(cut(light, paper: .white, ruled: UIColor(red: 0.8, green: 0.87, blue: 0.9, alpha: 1), zone: 5),
                       Array(repeating: Array(repeating: "11111", count: 3), count: 2))
        // 圈得比一格还窄，什么也切不出来，不能崩
        let sliver = PartsGridBlock(rect: CGRect(x: 0.3, y: 0.1, width: 0.001, height: 0.8), calibration: calibration)
        XCTAssertTrue(PartsSheetGrid.extract(work: sheet(), block: sliver, within: CGRect(x: 0, y: 0, width: 1, height: 1), page: 0).parts.isEmpty)
        let dense = ["GGGGGG.GGGGGG", "GGGGGG.GGGGGG", "GGGGGG.GGGGGG", ".............", "GGGGGG.GGGGGG", "GGGGGG.GGGGGG", "GGGGGG.GGGGGG"]
        XCTAssertEqual(cut(dense, paper: UIColor(red: 0.45, green: 0.22, blue: 0.1, alpha: 1), ruled: nil, zone: 7),
                       Array(repeating: Array(repeating: "111111", count: 3), count: 4))
    }

    /// 白豆子跟底色差不多，每五格一条红线，还压着水印。红线不能把零件切开，水印不能算豆子。
    /// 红线要够浅才试得出来：深的红线，拿多深的标准都认得。
    func testPaleBeadsSurviveRedLines() {
        let size = CGSize(width: 420, height: 300), side = 20.0, corner = CGPoint(x: 40, y: 40)
        let format = UIGraphicsImageRendererFormat(), red = UIColor(red: 1, green: 0.45, blue: 0.45, alpha: 1)
        format.scale = 1
        // 左边一块白的，中间挖掉一格；右边一块有颜色的
        let art = ["##########..xxxx", "##########..xxxx", "###.######..xxxx", "##########..xxxx", "##########..xxxx", "##########..xxxx"]
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(red: 0.93, green: 0.98, blue: 0.99, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for (r, row) in art.enumerated() {
                for (c, mark) in row.enumerated() where mark != "." {
                    let rect = CGRect(x: corner.x + Double(c) * side, y: corner.y + Double(r) * side, width: side, height: side)
                    (mark == "#" ? UIColor(white: 0.91, alpha: 1) : UIColor(red: 0.95, green: 0.6, blue: 0.97, alpha: 1)).setFill()
                    context.fill(rect)
                    if mark == "#" {
                        ("H9" as NSString).draw(at: CGPoint(x: rect.minX + 4, y: rect.minY + 5), withAttributes: [
                            .font: UIFont.systemFont(ofSize: 9), .foregroundColor: UIColor(white: 0.2, alpha: 1)])
                    }
                }
            }
            func mark(_ r: Int, _ c: Int) -> Bool { art.indices.contains(r) && (0..<16).contains(c) && Array(art[r])[c] != "." }
            for r in 0...6 {
                for c in 0..<16 where mark(r - 1, c) || mark(r, c) {
                    (mark(r - 1, c) != mark(r, c) ? UIColor.black : r % 5 == 2 ? red : UIColor(white: 0.3, alpha: 1)).setFill()
                    context.fill(CGRect(x: corner.x + Double(c) * side, y: corner.y + Double(r) * side - 1, width: side, height: 2))
                }
            }
            for c in 0...16 {
                for r in 0..<6 where mark(r, c - 1) || mark(r, c) {
                    (mark(r, c - 1) != mark(r, c) ? UIColor.black : c % 5 == 3 ? red : UIColor(white: 0.3, alpha: 1)).setFill()
                    context.fill(CGRect(x: corner.x + Double(c) * side - 1, y: corner.y + Double(r) * side, width: 2, height: side))
                }
            }
            ("545136656" as NSString).draw(at: CGPoint(x: 60, y: 140), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 44), .foregroundColor: UIColor(white: 0.4, alpha: 0.35)])
        }
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let grid = PartsGridCalibration(cellWidth: side / 420, cellHeight: side / 300, originX: corner.x / 420, originY: corner.y / 300)
        let found = PartsSheetGrid.extract(work: .whole(image), block: PartsGridBlock(rect: whole, calibration: grid), within: whole, page: 0)
        XCTAssertEqual(found.parts.map(\.beadMask), [
            ["1111111111", "1111111111", "1110111111", "1111111111", "1111111111", "1111111111"],
            Array(repeating: "1111", count: 6),
        ])
        XCTAssertEqual(found.singles, 0)
    }

    /// 只有框的零件定格子：框里属于别的零件的豆子不能算进来，不然会多拼、多扣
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
        for work in [sheet(), sheet(bead: UIColor(red: 0.6, green: 0.05, blue: 0.1, alpha: 1)), sheet(bead: navy, line: gray)] {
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

    /// 画手一排一排贴上去，第二排比第一排横竖都错开了小半格。不用单独圈区，每个零件都得完整，框压在自己的格线上。
    /// 第二排紧贴着图的下边：按区的网格算，它最后一排有一截在图外面，也不能丢。
    /// 右上角那块真被图的右边切掉一截，只剩半格的那一列不能要：判色时会把整个零件切歪。
    func testReadsRowsThatDriftedApart() throws {
        let side = 20.0, size = CGSize(width: 412, height: 314), format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let corners = [CGPoint(x: 40, y: 40), CGPoint(x: 33, y: 212)]
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for corner in corners + [CGPoint(x: 340, y: 40)] {
                for i in 0..<60 {
                    let rect = CGRect(x: corner.x + Double(i % 12) * side, y: corner.y + Double(i / 12) * side, width: side, height: side)
                    UIColor(red: 0.7, green: 0.85, blue: 0.95, alpha: 1).setFill()
                    context.fill(rect)
                    UIColor.black.setStroke()
                    context.cgContext.stroke(rect, width: 1.5)
                }
            }
        }
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let grid = PartsGridCalibration(cellWidth: side / 412, cellHeight: side / 314, originX: 40 / 412, originY: 40 / 314)
        let found = PartsSheetGrid.extract(work: .whole(image), block: PartsGridBlock(rect: whole, calibration: grid), within: whole, page: 0)
        XCTAssertEqual(Set(found.parts.map(\.cols)), [12, 3])
        let drawn = found.parts.filter { $0.cols == 12 }
        XCTAssertEqual(drawn.map(\.beadMask), Array(repeating: Array(repeating: String(repeating: "1", count: 12), count: 5), count: 2))
        for (part, corner) in zip(drawn, corners) {
            let rect = try XCTUnwrap(part.gridRect)
            XCTAssertEqual(rect.minY * 314, corner.y, accuracy: 2)
            XCTAssertEqual(rect.minX * 412, corner.x, accuracy: 2)
        }
    }

    /// 上面一块往下错开将近半格，下面一块往上错开将近半格：下面那块的第一排按两边各读一遍，编号差一行，不能算成两份。
    func testRowBetweenOppositeDriftsCountsOnce() {
        let side = 20.0, size = CGSize(width: 320, height: 420), format = UIGraphicsImageRendererFormat()
        format.scale = 1
        // 最上面那块压在区的网格上，另外两块一个往下、一个往上错开 0.48 格
        let blocks = [(top: 0.0, rows: 5), (top: 8.48, rows: 4), (top: 13.52, rows: 4)]
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for block in blocks {
                for i in 0..<block.rows * 12 {
                    let rect = CGRect(x: 40 + Double(i % 12) * side, y: 40 + (block.top + Double(i / 12)) * side, width: side, height: side)
                    UIColor(red: 0.7, green: 0.85, blue: 0.95, alpha: 1).setFill()
                    context.fill(rect)
                    UIColor.black.setStroke()
                    context.cgContext.stroke(rect, width: 1.5)
                }
            }
        }
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let grid = PartsGridCalibration(cellWidth: side / 320, cellHeight: side / 420, originX: 40 / 320, originY: 40 / 420)
        let found = PartsSheetGrid.extract(work: .whole(image), block: PartsGridBlock(rect: whole, calibration: grid), within: whole, page: 0)
        XCTAssertEqual(found.parts.map { $0.beadMask!.map(\.count) }, blocks.map { Array(repeating: 12, count: $0.rows) })
    }

    /// 量成半格的话，一颗豆子会算成四颗，轮廓还都对得上，用户看不出来。照着容易量错的画法画：
    /// 灰细线压在绿豆子上，每五格一条黑粗线，格子正中间印着字；第二张还让两排左右错开半格。
    func testFitSeesTheWholeCell() throws {
        let side = 24.0, size = CGSize(width: 560, height: 620), format = UIGraphicsImageRendererFormat()
        format.scale = 1
        func sheet(shift: Double) -> PartsWorkImage {
            .whole(UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor(red: 0.68, green: 0.8, blue: 0.98, alpha: 1).setFill()
                context.fill(CGRect(origin: .zero, size: size))
                for corner in [CGPoint(x: 40, y: 40), CGPoint(x: 40 + shift * side, y: 330)] {
                    UIColor(red: 0.73, green: 0.87, blue: 0.4, alpha: 1).setFill()
                    context.fill(CGRect(x: corner.x, y: corner.y, width: 20 * side, height: 10 * side))
                    for i in 0..<200 {
                        ("H11" as NSString).draw(at: CGPoint(x: corner.x + Double(i % 20) * side + 3, y: corner.y + Double(i / 20) * side + 6),
                                                 withAttributes: [.font: UIFont.systemFont(ofSize: 10)])
                    }
                    for i in 0...20 {
                        (i % 5 == 0 ? UIColor.black : UIColor(white: 0.45, alpha: 1)).setFill()
                        let wide = i % 5 == 0 ? 3.0 : 1.0
                        context.fill(CGRect(x: corner.x + Double(i) * side, y: corner.y, width: wide, height: 10 * side))
                        if i <= 10 { context.fill(CGRect(x: corner.x, y: corner.y + Double(i) * side, width: 20 * side, height: wide)) }
                    }
                }
            })
        }
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        for shift in [0, 0.5] {
            XCTAssertEqual(try XCTUnwrap(PartsSheetGrid.fit(work: sheet(shift: shift), rect: whole)).cellWidth * size.width, side, accuracy: 0.1)
        }
        // 圈到空白的地方得说量不出来，不能硬给一张网格
        let blank = UIGraphicsImageRenderer(size: size, format: format).image { $0.fill(CGRect(origin: .zero, size: size)) }
        XCTAssertNil(PartsSheetGrid.fit(work: .whole(blank), rect: whole))
    }

    /// 框漏认的零件时会蹭到旁边的零件，不能把它们的格子拿走。也会带进来空白，空白不能算豆子：它也会判出颜色，多带一排就多扣一排。
    /// 用户擦掉、删掉的格子，合并时也不能又当成漏认的加回来。
    func testBoxingSkipsBlankAndRemovedCells() throws {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let found = PartsSheetGrid.extract(work: sheet(), block: PartsGridBlock(rect: whole, calibration: calibration),
                                           within: whole, page: 0)
        var seen = try XCTUnwrap(found.cells)
        func block(_ cols: Range<Int>) -> Set<SheetCell> { Set((0..<6).flatMap { r in cols.map { SheetCell(row: r, col: $0) } }) }
        // 右边那条当成漏认的，不在清单里
        let strip = block(8..<10), listed = found.parts.filter { PartsCellEdit.cells(of: $0, on: calibration) != strip }
        func combined(_ selected: Set<UUID>) -> Set<SheetCell> {
            PartsCellEdit.combined(selected, boxed: block(6..<11), in: listed, on: calibration, sheet: seen).cells
        }
        XCTAssertEqual(combined([]), strip)
        let small = try XCTUnwrap(listed.first { $0.cols == 2 }), own = try XCTUnwrap(PartsCellEdit.cells(of: small, on: calibration))
        XCTAssertEqual(combined([small.id]), own.union(strip))
        // 只剩孤零零一格的不并进来：多半是水印，或者画手放的分区标记
        seen.removed = strip.subtracting([SheetCell(row: 0, col: 9)])
        XCTAssertEqual(combined([small.id]), own)
        seen.removed = strip
        XCTAssertEqual(combined([small.id]), own)
    }

    /// 框大一点小一点，量出来的都得是同一张网格
    func testFitDoesNotDependOnHowTheZoneIsDrawn() throws {
        let work = sheet()
        for rect in [CGRect(x: 0, y: 0, width: 1, height: 1), CGRect(x: 0.05, y: 0.02, width: 0.85, height: 0.8),
                     CGRect(x: 0.09, y: 0.06, width: 0.6, height: 0.7)] {
            let found = try XCTUnwrap(PartsSheetGrid.fit(work: work, rect: rect))
            XCTAssertEqual(found.cellWidth * 340, cell, accuracy: 0.3)
            // 在零件中间那一格，格线差不到十分之一格
            let line = calibration.originX + 5 * calibration.cellWidth, row = calibration.originY + 3 * calibration.cellHeight
            XCTAssertEqual(found.snappedX(line), line, accuracy: calibration.cellWidth * 0.1)
            XCTAssertEqual(found.snappedY(row), row, accuracy: calibration.cellHeight * 0.1)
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
