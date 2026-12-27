import XCTest
@testable import BeadInventory

/// 在清单里按格子改零件。改错了豆子会凭空多出来、少掉，或者核对过的颜色悄悄作废，用户都看不出来。
final class PartsCellEditTests: XCTestCase {

    private let grid = PartsGridCalibration(cellWidth: 0.01, cellHeight: 0.012, originX: 0.003, originY: 0.004)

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
        let merged = PartsCellEdit.combined([start[0].id, start[1].id], circled: [], in: start, on: grid, sheet: nil)
        let after = PartsCellEdit.assign(merged, to: start[0], in: start, on: grid)
        XCTAssertEqual(art(after, like: before), ["AA.AA", "AA.AA", "..C.."])
        XCTAssertEqual(after.map(\.id), [start[0].id, start[2].id])
        // 格子还是对好的，不会再叫用户去对
        let whole = try XCTUnwrap(after.first)
        XCTAssertTrue(whole.isGridConfirmed)
        XCTAssertEqual([whole.rows, whole.cols], [2, 5])
        XCTAssertNotNil(whole.maskCells)
    }

    /// 圈住零件的一部分就把那一部分分出来，原来的少掉那几格。旁边的零件被圈进来一点不动它。
    func testCirclingTakesPartOfAPart() {
        let before = ["AAAAB", "AAAAB"]
        let start = parts(before)
        let corner = PartsCellEdit.cells(inside: [CGPoint(x: 0.0335, y: 0), CGPoint(x: 0.0429, y: 0),
                                                  CGPoint(x: 0.0429, y: 0.03), CGPoint(x: 0.0335, y: 0.03)], on: grid)
        XCTAssertEqual(corner, [SheetCell(row: 0, col: 3), SheetCell(row: 1, col: 3)])
        XCTAssertTrue(PartsCellEdit.covered(by: corner, in: start, on: grid).isEmpty)
        let piece = PartsCellEdit.combined([], circled: corner, in: start, on: grid, sheet: nil)
        let after = PartsCellEdit.assign(piece, to: BeadPart(customName: "N", rowBand: 0, bounds: .zero), in: start, on: grid)
        XCTAssertEqual(art(after, like: before), ["AAANB", "AAANB"])

        // 选了 B，又顺手蹭到 A 的两格：只有 B
        XCTAssertEqual(PartsCellEdit.combined([start[1].id], circled: corner, in: start, on: grid, sheet: nil), cells(before, "B"))
    }

    func testSplitsAlongStroke() throws {
        let before = ["AAAAAA", "AAAAAA", "AAAAAA"]
        let whole = cells(before, "A")
        // 从上往下划，画得有点歪，两头都没划出零件
        let line = [CGPoint(x: 0.0222, y: 0.0065), CGPoint(x: 0.0238, y: 0.022), CGPoint(x: 0.0225, y: 0.0375)]
        let pieces = try XCTUnwrap(PartsCellEdit.split(whole, along: line, on: grid))
        XCTAssertEqual(pieces.map(\.count), [12, 6])
        XCTAssertEqual(pieces[0].union(pieces[1]), whole)
        // 只划到一半不算
        XCTAssertNil(PartsCellEdit.split(whole, along: [CGPoint(x: 0.0222, y: -0.02), CGPoint(x: 0.0222, y: 0.008)], on: grid))
    }

    /// 核对过的颜色跟着格子走，只有新添的格子现判。旁边零件少了最左边一列，剩下的颜色不能错位。
    func testColorsStayWithTheirCells() throws {
        let before = ["AABB", "AABB"]
        var start = parts(before)
        start[0].cells = [[.code("H1"), .code("H2")], [.anyColor, .code("H4")]]
        start[1].cells = [[.code("K1"), .code("K2")], [.code("K3"), .code("K4")]]
        var target = cells(before, "A")
        target.insert(SheetCell(row: 0, col: 2))
        target.insert(SheetCell(row: 2, col: 0))
        let after = PartsCellEdit.assign(target, to: start[0], in: start, on: grid) { part in
            var judged = part
            judged.cells = Array(repeating: Array(repeating: .code("NEW"), count: part.cols), count: part.rows)
            return judged
        }
        XCTAssertEqual(after[0].cells, [[.code("H1"), .code("H2"), .code("K1")],
                                        [.anyColor, .code("H4"), .empty],
                                        [.code("NEW"), .empty, .empty]])
        XCTAssertEqual(after[1].cells, [[.empty, .code("K2")], [.code("K3"), .code("K4")]])
        XCTAssertEqual(after.reduce(0) { $0 + $1.beadCount }, 9)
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

        // 去掉最上面一排，剩下的一排不挪位置
        let row = Set((0..<3).map { SheetCell(row: 4, col: $0) })
        let trimmed = PartsCellEdit.assign(row, to: start[1], in: start, on: grid)[1]
        let kept = try XCTUnwrap(trimmed.gridRect), whole = try XCTUnwrap(start[1].gridRect)
        XCTAssertEqual(kept.maxY, whole.maxY, accuracy: 1e-9)
        XCTAssertEqual(kept.minX, whole.minX, accuracy: 1e-9)
        XCTAssertEqual([trimmed.rows, trimmed.cols], [1, 3])

        // 跟没错开的合到一起，一格不多一格不少
        let all = PartsCellEdit.combined(Set(start.map(\.id)), circled: [], in: start, on: grid, sheet: nil)
        let merged = PartsCellEdit.assign(all, to: start[0], in: start, on: grid)
        XCTAssertEqual(art(merged, like: before), ["AAA", "AAA", "...", "AAA", "AAA"])
    }

    /// 套在圆环里的零件：圆环要知道中间那几格是别人的，不然判色会把它们再算一遍
    func testMarksCellsOfNestedParts() {
        let start = parts(["AAAA", "ABBA", "AAAA"])
        XCTAssertEqual(start[0].beadMask, ["1111", "1221", "1111"])
        let after = PartsCellEdit.assign([SheetCell(row: 1, col: 1)], to: start[1], in: start, on: grid)
        XCTAssertEqual(after[0].beadMask, ["1111", "1201", "1111"])
    }
}
