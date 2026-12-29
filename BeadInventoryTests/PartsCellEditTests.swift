import XCTest
@testable import BeadInventory

/// 在清单里按格子改零件。改错了豆子会凭空多出来、少掉，或者核对过的颜色悄悄作废，用户都看不出来。
final class PartsCellEditTests: XCTestCase {

    private let grid = PartsGridCalibration(cellWidth: 0.01, cellHeight: 0.012, originX: 0.123, originY: 0.164)

    /// 第几行第几列那条格线上的点
    private func at(_ row: Double, _ col: Double) -> CGPoint {
        CGPoint(x: grid.originX + col * grid.cellWidth, y: grid.originY + row * grid.cellHeight)
    }

    /// 按字符画造零件，一个字母一个零件，名字就是那个字母
    private func parts(_ art: [String]) -> [BeadPart] {
        Set(art.joined()).subtracting(["."]).sorted().reduce(into: []) { parts, mark in
            let part = BeadPart(customName: String(mark), rowBand: 0, bounds: .zero)
            parts = PartsCellEdit.assign(cells(art, mark), to: part, in: parts, on: grid)
        }
    }

    private func cells(_ art: [String], _ mark: Character) -> Set<SheetCell> {
        Set(art.enumerated().flatMap { r, row in
            row.enumerated().filter { $0.element == mark }.map { SheetCell(row: r, col: $0.offset) }
        })
    }

    /// 反过来画回字符画。同一格归了两个零件会画成 `!`
    private func art(_ parts: [BeadPart], like size: [String]) -> [String] {
        var drawn = size.map { $0.map { _ in Character(".") } }
        for part in parts {
            for cell in PartsCellEdit.cells(of: part, on: grid) ?? [] {
                drawn[cell.row][cell.col] = drawn[cell.row][cell.col] == "." ? Character(part.customName ?? "?") : "!"
            }
        }
        return drawn.map { String($0) }
    }

    func testMergesFragmentsWithoutRealigning() throws {
        let before = ["AA.BB", "AA.BB", "..C.."]
        let start = parts(before)
        let merged = PartsCellEdit.combined([start[0].id, start[1].id], boxed: [], in: start, on: grid, sheet: nil)
        let after = PartsCellEdit.assign(merged.cells, to: start[0], in: start, on: grid, open: merged.open)
        // 中间没认出来的也合进来，标成还不知道有没有豆子，判色时再看
        XCTAssertEqual(art(after, like: before), ["AAAAA", "AAAAA", "..C.."])
        XCTAssertEqual(after[0].beadMask, ["11311", "11311"])
        XCTAssertEqual(after.map(\.id), [start[0].id, start[2].id])
        // 格子还是对好的，不会再叫用户去对
        let whole = try XCTUnwrap(after.first)
        XCTAssertTrue(whole.isGridConfirmed)
        XCTAssertEqual([whole.rows, whole.cols], [2, 5])
        XCTAssertNotNil(whole.maskCells)
    }

    /// 框住零件的一部分就把那一部分分出来，原来的少掉那几格。旁边的零件只被框进来一点，不动它。
    func testBoxingTakesPartOfAPart() {
        let before = ["AAAAB", "AAAAB"]
        let start = parts(before)
        let corner = PartsCellEdit.cells(in: CGRect(corner: at(0.2, 2.7), to: at(1.8, 4.3)), on: grid)
        XCTAssertEqual(corner, [SheetCell(row: 0, col: 3), SheetCell(row: 1, col: 3)])
        XCTAssertTrue(PartsCellEdit.covered(by: corner, in: start, on: grid).isEmpty)
        let piece = PartsCellEdit.combined([], boxed: corner, in: start, on: grid, sheet: nil)
        let after = PartsCellEdit.assign(piece.cells, to: BeadPart(customName: "N", rowBand: 0, bounds: .zero), in: start, on: grid)
        XCTAssertEqual(art(after, like: before), ["AAANB", "AAANB"])

        // 选了 B，又顺手蹭到 A 的两格：只有 B
        XCTAssertEqual(PartsCellEdit.combined([start[1].id], boxed: corner, in: start, on: grid, sheet: nil).cells, cells(before, "B"))
    }

    /// 「补零件」的框边压到邻居一列，补的是框里那一块，邻居一格不少。大半都框在零件里面，才是要从它身上分一块。
    func testFrameSkipsTouchedNeighbour() {
        let before = ["....AAA", "....AAA", "....AAA"]
        let start = parts(before)
        let frame = PartsCellEdit.cells(in: CGRect(corner: at(0, 0), to: at(3, 5)), on: grid)
        XCTAssertEqual(PartsCellEdit.framed(frame, covering: [], in: start, on: grid), cells(before, ".").filter { $0.col < 4 })
        let corner = PartsCellEdit.cells(in: CGRect(corner: at(0, 4), to: at(2, 6)), on: grid)
        XCTAssertEqual(PartsCellEdit.framed(corner, covering: [], in: start, on: grid), corner)
        // 顺着一颗豆高的零件拖，框很扁，没碰到格子的中心
        XCTAssertEqual(PartsCellEdit.cells(in: CGRect(corner: at(1.6, 0), to: at(1.8, 3)), on: grid),
                       Set((0..<3).map { SheetCell(row: 1, col: $0) }))
    }

    func testSplitsAlongStroke() throws {
        let before = ["AAAAAA..AA", "AAAAAA..AA", "AAAAAA...."]
        let whole = cells(before, "A")
        // 从上往下划，画得有点歪，两头都没划出零件。右边那几颗本来就没连着，这条线没碰到它们，还跟着大的那块
        let line = [at(0.8, 1.92), at(1.5, 2.08), at(2.2, 1.95)]
        let pieces = try XCTUnwrap(PartsCellEdit.split(whole, along: line, ownGrid: grid))
        XCTAssertEqual(pieces, [whole.filter { $0.col >= 2 }, whole.filter { $0.col < 2 }])
        // 只划到一半、划在零件外面，都不算
        XCTAssertNil(PartsCellEdit.split(whole, along: [at(-2, 1.92), at(0.3, 1.92)], ownGrid: grid))
        XCTAssertNil(PartsCellEdit.split(whole, along: [at(5, 1), at(6, 9)], ownGrid: grid))
        // 划在本来就有的缝里，两边分开。没贯穿整道缝、蹭到零件的边也算
        let gap = try XCTUnwrap(PartsCellEdit.split(whole, along: [at(0.4, 7), at(1.4, 7.1)], ownGrid: grid))
        XCTAssertEqual(gap, [whole.filter { $0.col < 6 }, whole.filter { $0.col >= 6 }])
    }

    /// 核对过的颜色跟着格子走，只有新添的格子现判。旁边零件少了最左边一列，外框缩小，剩下的颜色不能错位。
    func testColorsStayWithTheirCells() throws {
        let before = [".....", ".AABB", ".AABB"]
        var start = parts(before)
        start[0].cells = [[.code("H1"), .code("H2")], [.anyColor, .code("H4")]]
        start[1].cells = [[.code("K1"), .code("K2")], [.code("K3"), .code("K4")]]
        // 每一格判出来的都不一样，拿错了位置看得出来
        let judge: (BeadPart) -> BeadPart? = { part in
            var judged = part
            judged.cells = (0..<part.rows).map { r in (0..<part.cols).map { .code("N\(r)\($0)") } }
            return judged
        }
        var target = cells(before, "A").union([SheetCell(row: 1, col: 3), SheetCell(row: 3, col: 1)])
        let corner = PartsCellEdit.assign(target, to: start[0], in: start, on: grid, judge: judge)
        XCTAssertEqual(corner[0].cells, [[.code("H1"), .code("H2"), .code("K1")],
                                         [.anyColor, .code("H4"), .empty],
                                         [.code("N20"), .empty, .empty]])
        XCTAssertEqual(corner[1].cells, [[.empty, .code("K2")], [.code("K3"), .code("K4")]])
        XCTAssertEqual(corner.reduce(0) { $0 + $1.beadCount }, 9)
        // 拿走的那一格在图上有颜色，不能列在核对页的「空」里让人改回来
        XCTAssertTrue(corner[1].isDeleted(row: 0, col: 0))

        // 自己擦掉的也一样
        let erased = PartsCellEdit.assign(cells(before, "A").subtracting([SheetCell(row: 1, col: 1)]), to: start[0], in: start, on: grid)
        XCTAssertEqual(erased[0].cells, [[.empty, .code("H2")], [.anyColor, .code("H4")]])
        XCTAssertTrue(erased[0].isDeleted(row: 0, col: 0))

        target.insert(SheetCell(row: 2, col: 3))
        XCTAssertEqual(PartsCellEdit.assign(target, to: start[0], in: start, on: grid, judge: judge)[1].cells, [[.code("K2")], [.code("K4")]])
        // 判不了颜色时整个零件留着等下次判，不能把没颜色的格子当成空的
        XCTAssertFalse(PartsCellEdit.assign(target, to: start[0], in: start, on: grid)[0].hasCells)
    }

    /// 整排错开小半格的零件：改了形状还得压在它自己的格线上，编号跟没错开的零件对得上，格子不能多不能少
    func testDriftedPartsStayOnTheirOwnLines() throws {
        let before = ["AAA", "AAA", "...", "BBB", "BBB"]
        var start = parts(before)
        let drift = CGSize(width: 0.4 * grid.cellWidth, height: -0.4 * grid.cellHeight)
        start[1].gridRect = start[1].gridRect!.offsetBy(dx: drift.width, dy: drift.height)
        start[1].bounds = start[1].gridRect!
        XCTAssertEqual(PartsCellEdit.cells(of: start[1], on: grid), cells(before, "B"))
        let whole = try XCTUnwrap(start[1].gridRect)

        // 把最下面一排分给新零件：留下的、分出去的都不挪位置
        let row = Set((0..<3).map { SheetCell(row: 4, col: $0) })
        let halves = PartsCellEdit.assign(row, to: BeadPart(customName: "N", rowBand: 0, bounds: .zero), in: start, on: grid,
                                          place: PartsCellEdit.grid(of: start[1], in: grid))
        let kept = try XCTUnwrap(halves[1].gridRect), given = try XCTUnwrap(halves[2].gridRect)
        XCTAssertEqual([halves[1].rows, halves[1].cols, halves[2].rows, halves[2].cols], [1, 3, 1, 3])
        XCTAssertEqual(kept.minY, whole.minY, accuracy: 1e-9)
        XCTAssertEqual(given.maxY, whole.maxY, accuracy: 1e-9)
        for half in [kept, given] { XCTAssertEqual(half.minX, whole.minX, accuracy: 1e-9) }

        // 跟没错开的合到一起，一格不多一格不少
        let all = PartsCellEdit.combined(Set(start.map(\.id)), boxed: [], in: start, on: grid, sheet: nil)
        let merged = PartsCellEdit.assign(all.cells, to: start[0], in: start, on: grid)
        XCTAssertEqual(art(merged, like: before), Array(repeating: "AAA", count: 5))
    }

    /// 上面一块往下错开将近半格，下面一块往上错开将近半格：编号中间隔着一行，图上其实挨着。
    /// 合到一起要按图上的位置算，不能凭空多出一排，颜色也得跟着各自的豆子走。
    func testMergesByPositionNotByNumber() throws {
        var start = parts(["AAA", "...", "BBB", "BBB"])
        for (i, off) in [0.48, -0.48].enumerated() {
            start[i].gridRect = start[i].gridRect!.offsetBy(dx: 0, dy: off * grid.cellHeight)
            start[i].bounds = start[i].gridRect!
            start[i].cells = Array(repeating: Array(repeating: .code(i == 0 ? "H1" : "K1"), count: 3), count: start[i].rows)
        }
        let merged = PartsCellEdit.combined(Set(start.map(\.id)), boxed: [], in: start, on: grid, sheet: nil)
        let after = PartsCellEdit.assign(merged.cells, to: start[1], in: start, on: grid)
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after[0].cells, [["H1", "H1", "H1"], ["K1", "K1", "K1"], ["K1", "K1", "K1"]].map { $0.map { .code($0) } })
        XCTAssertEqual(try XCTUnwrap(after[0].gridRect).maxY, try XCTUnwrap(start[1].gridRect).maxY, accuracy: 1e-9)
    }

    /// 套在圆环里的零件：圆环要知道中间那几格是别人的，不然判色会把它们再算一遍
    func testMarksCellsOfNestedParts() {
        let start = parts(["AAAA", "ABBA", "AAAA"])
        XCTAssertEqual(start[0].beadMask, ["1111", "1221", "1111"])
        let after = PartsCellEdit.assign([SheetCell(row: 1, col: 1)], to: start[1], in: start, on: grid)
        XCTAssertEqual(after[0].beadMask, ["1111", "1201", "1111"])
    }

    /// 几块碎片合并：外框里的全归它，擦掉过的也算，只有没选中的零件不动。判成空白的格子用户再补上，就是豆子
    func testMergeTakesWholeFrame() throws {
        let before = ["AA.BB", ".....", "A.C.B"]
        var start = parts(before)
        for i in [0, 1] { start[i].cells = try XCTUnwrap(start[i].maskCells).map { $0.map { $0 == BeadPart.maskBead ? .code("H1") : .empty } } }
        start[0].setDeleted(true, row: 1, col: 1)
        // 新添的格子都判成空白
        let judge: (BeadPart) -> BeadPart? = { part in
            var judged = part
            judged.cells = Array(repeating: Array(repeating: .empty, count: part.cols), count: part.rows)
            return judged
        }
        let merged = PartsCellEdit.combined([start[0].id, start[1].id], boxed: [], in: start, on: grid, sheet: nil)
        let after = PartsCellEdit.assign(merged.cells, to: start[0], in: start, on: grid, open: merged.open, judge: judge)
        XCTAssertEqual(after[0].beadMask, ["11311", "33333", "13231"])
        XCTAssertEqual(art(after, like: before), ["AA.AA", ".....", "A.C.A"])
        let whole = try XCTUnwrap(PartsCellEdit.cells(of: after[0], on: grid))
        let filled = PartsCellEdit.assign(whole.union([SheetCell(row: 1, col: 2)]), to: after[0], in: after, on: grid)
        XCTAssertEqual(filled[0].beadMask?[1], "00100")
    }

    /// 判过色、框叠在一起的零件，一颗豆子只能算一次
    func testJudgedNestedPartsCountOnce() {
        let h = PartCellFill.code("H1"), hole = SheetCell(row: 1, col: 1)
        var ring = parts(["AAA", "A.A", "AAA"])
        ring[0].cells = [[h, h, h], [h, .empty, h], [h, h, h]]
        // 洞里补一个漏认的零件：圆环一格没少，也得记下中间是别人的，不然核对页的「空」里会列着它
        let core = BeadPart(rowBand: 0, bounds: .zero)
        let nested = PartsCellEdit.assign([hole], to: core, in: ring, on: grid)
        XCTAssertEqual(nested[0].beadMask, ["111", "121", "111"])
        XCTAssertTrue(nested[0].isDeleted(row: 1, col: 1))

        // 核对页从圆环上擦掉一格，回清单把它画给中间那个：重新判色时按标记算，还是 9 颗
        var erased = nested
        erased[0].cells[0][1] = .empty
        erased[0].setDeleted(true, row: 0, col: 1)
        let given = PartsCellEdit.assign([hole, SheetCell(row: 0, col: 1)], to: erased[1], in: erased, on: grid)
        XCTAssertEqual(given.map { $0.beadMask!.joined().filter { $0 == BeadPart.maskBead }.count }, [7, 2])
    }

    /// 改这一张图纸，另一张上同样位置的零件一格都不能动：它不在屏幕上，少了也看不见
    func testLeavesOtherPagesAlone() {
        let here = parts(["AAA", "AAA"])[0]
        let there = PartsCellEdit.assign(cells(["BB", "BB"], "B"), to: BeadPart(customName: "B", rowBand: 0, bounds: .zero, page: 1),
                                         in: [], on: grid)[0]
        let after = PartsCellEdit.assign(cells(["AAA", "A.A", "AAA"], "A"), to: here, in: [here, there], on: grid)
        XCTAssertEqual(after[1], there)
        XCTAssertEqual(after[0].beadMask, ["111", "101", "111"])
    }

    /// 改过零件后回「分区对齐」。只把区拉大：改过的原样留着，添上新圈进来的。网格挪了：整个用新切的，合并掉的也得回来。
    /// 哪种都不能少豆子，用户删掉的也不能自己回来。
    func testRecutNeverLosesBeads() {
        let sheet = ["AAAA.BB.CC", "AAAA.BB.CC", "..........", "WW....DDDD"]
        let cut = parts(sheet), ids = Dictionary(uniqueKeysWithValues: cut.map { ($0.customName!, $0.id) })
        // 清单里：A 的右半边分给了 N，B 和 C 合成一个，水印 W 删了。D 在区外面，还没切过
        var list = cut.filter { !["W", "D"].contains($0.customName) }
        list = PartsCellEdit.assign(cells(sheet, "A").filter { $0.col > 1 }, to: BeadPart(customName: "N", rowBand: 0, bounds: .zero), in: list, on: grid)
        list = PartsCellEdit.assign(cells(sheet, "B").union(cells(sheet, "C")), to: list.first { $0.customName == "B" }!, in: list, on: grid)
        XCTAssertEqual(art(list, like: sheet)[0], "AANN.BB.BB")
        // 形状跟清单里对不上的，重切出来是新零件；没进过清单的 D 也是
        let fresh = cut.map { part in
            guard ["A", "B", "D"].contains(part.customName) else { return part }
            var new = BeadPart(customName: part.customName, rowBand: 0, bounds: part.bounds, gridRect: part.gridRect, rows: part.rows, cols: part.cols)
            new.beadMask = part.beadMask
            return new
        }
        let small = PartsGridBlock(rect: CGRect(corner: at(-1, -1), to: at(2.5, 11)), calibration: grid)
        var larger = small, moved = small
        larger.rect = CGRect(corner: at(-1, -1), to: at(5, 11))
        moved.rect = larger.rect
        moved.calibration?.originX += 0.002
        func recut(_ block: PartsGridBlock) -> [String] {
            art(PartsSheetGrid.recut(fresh, over: list, listed: Set(["A", "B", "C", "W"].map { ids[$0]! }), from: [small], to: [block]), like: sheet)
        }
        XCTAssertEqual(recut(larger), ["AANN.BB.BB", "AANN.BB.BB", "..........", "......DDDD"])
        XCTAssertEqual(recut(moved), ["AAAA.BB.CC", "AAAA.BB.CC", "..........", "......DDDD"])
    }
}
