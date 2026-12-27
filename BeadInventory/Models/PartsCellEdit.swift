//
//  PartsCellEdit.swift
//  BeadInventory
//
//  分区对齐模式 · 在零件清单里改零件
//
//  一个区的格子只对一次。对好以后，零件就是「网格上的哪几格」：合并、拆开、补上、去掉，都只是换一批格子。
//  不用再对格子，也不回图上重认一遍。自动识别换一张图纸就可能认错，用户说是哪几格就是哪几格，
//  错了才改得过来。
//
//  判过色的零件，颜色跟着格子走：用户核对过的色号不会因为改了形状就作废。新添的格子现判。
//
//  ## 错开的零件
//
//  同一个区里格子大小一样，但画手一排一排贴上去，有的整排错开了小半格。这种零件压在自己的网格上
//  （`grid(of:in:)`），格子的编号仍然按区的网格取最近的，所以「第几行第几列」在一个区里只有一种说法。
//  下面的 `grid` 参数都是**区的**网格；零件的框按它自己的那张画。
//

import CoreGraphics
import Foundation

enum PartsCellEdit {

    // MARK: - 占哪几格

    /// 零件自己压着的那张网格：编号跟区的一样，起点可能错开小半格。
    /// 格子大小跟这个区不一样的返回 nil：那是单独对过格子的，或者别的区的。
    static func grid(of part: BeadPart, in zone: PartsGridCalibration) -> PartsGridCalibration? {
        guard let rect = part.gridRect, part.rows > 0, part.cols > 0, zone.isUsable,
              // 从头铺到尾差不到小半格，才算一样大
              abs(Double(rect.width) / zone.cellWidth - Double(part.cols)) < 0.2,
              abs(Double(rect.height) / zone.cellHeight - Double(part.rows)) < 0.2 else { return nil }
        var own = zone
        own.originX = Double(rect.minX) - ((Double(rect.minX) - zone.originX) / zone.cellWidth).rounded() * zone.cellWidth
        own.originY = Double(rect.minY) - ((Double(rect.minY) - zone.originY) / zone.cellHeight).rounded() * zone.cellHeight
        return own
    }

    /// 零件左上角是第几行第几列。格子大小不一样的返回 nil。
    static func corner(of part: BeadPart, on grid: PartsGridCalibration) -> SheetCell? {
        guard let own = Self.grid(of: part, in: grid), let rect = part.gridRect else { return nil }
        return own.cell(at: CGPoint(x: Double(rect.minX) + own.cellWidth / 2, y: Double(rect.minY) + own.cellHeight / 2))
    }

    /// 零件占了哪几格。格子大小不一样、或者一颗豆子都没认出来的返回 nil。
    static func cells(of part: BeadPart, on grid: PartsGridCalibration) -> Set<SheetCell>? {
        guard let corner = corner(of: part, on: grid), let own = part.ownCells else { return nil }
        var cells: Set<SheetCell> = []
        for (r, row) in own.enumerated() {
            for (c, mine) in row.enumerated() where mine { cells.insert(SheetCell(row: corner.row + r, col: corner.col + c)) }
        }
        return cells.isEmpty ? nil : cells
    }

    /// 一圈里有哪几格，看格子的中心。
    /// - Parameter outline: 手指画的那一圈（归一化），首尾自动连上
    static func cells(inside outline: [CGPoint], on grid: PartsGridCalibration) -> Set<SheetCell> {
        guard outline.count > 2, grid.isUsable else { return [] }
        let points = outline.map { units($0, on: grid) }
        let ys = points.map(\.y)
        var cells: Set<SheetCell> = []
        // 一行一行扫：这一行的中线跟这一圈有几个交点，两两之间就在圈里
        for row in Int(ys.min()!.rounded(.down))...Int(ys.max()!.rounded(.down)) {
            let y = Double(row) + 0.5
            var crossings: [Double] = []
            for (i, a) in points.enumerated() {
                let b = points[(i + 1) % points.count]
                if (a.y > y) != (b.y > y) { crossings.append(a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x)) }
            }
            crossings.sort()
            for pair in stride(from: 0, to: crossings.count - 1, by: 2) {
                let first = Int((crossings[pair] - 0.5).rounded(.up)), last = Int((crossings[pair + 1] - 0.5).rounded(.down))
                guard first <= last else { continue }
                for col in first...last { cells.insert(SheetCell(row: row, col: col)) }
            }
        }
        return cells
    }

    /// 归一化坐标换成以格为单位
    private static func units(_ point: CGPoint, on grid: PartsGridCalibration) -> (x: Double, y: Double) {
        ((Double(point.x) - grid.originX) / grid.cellWidth, (Double(point.y) - grid.originY) / grid.cellHeight)
    }

    // MARK: - 圈选

    /// 圈住了大半的零件。零件挨得近，要求整个都在圈里的话很难圈准。
    static func covered(by circled: Set<SheetCell>, in parts: [BeadPart], on grid: PartsGridCalibration) -> Set<UUID> {
        Set(parts.filter { part in
            guard let own = cells(of: part, on: grid) else { return false }
            return own.filter(circled.contains).count * 2 >= own.count
        }.map(\.id))
    }

    /// 选中的零件和圈住的格子合成一个零件，该占哪几格。
    ///
    /// - 选了零件：它们整个算进来，再加上圈里漏认的。旁边的零件被圈进来一点不动它，多半是手画歪了；
    /// - 一个零件都没选上：圈的是漏认的零件，就取漏认的那些；圈的是某个零件的一部分，就把那一部分分出来；
    /// - 圈里什么都没认出来：用户说这里是零件，那就整圈都算。
    static func combined(_ selected: Set<UUID>, circled: Set<SheetCell>, in parts: [BeadPart],
                         on grid: PartsGridCalibration, sheet: PartsSheetCells?) -> Set<SheetCell> {
        var chosen: Set<SheetCell> = [], others: Set<SheetCell> = []
        for part in parts {
            guard let own = cells(of: part, on: grid) else { continue }
            if selected.contains(part.id) { chosen.formUnion(own) } else { others.formUnion(own) }
        }
        let missed = circled.filter { sheet?.looksFilled($0) == true && !others.contains($0) }
        guard chosen.isEmpty else {
            chosen.formUnion(missed)
            return bridged(chosen, avoiding: others, sheet: sheet)
        }
        let inside = circled.intersection(others)
        if missed.isEmpty, inside.isEmpty { return circled }
        return missed.count >= inside.count ? missed : missed.union(inside)
    }

    /// 选中的几块之间还夹着漏认的格子时一起补上，不然合起来还是断的
    private static func bridged(_ cells: Set<SheetCell>, avoiding others: Set<SheetCell>, sheet: PartsSheetCells?) -> Set<SheetCell> {
        guard let sheet, let box = Box(cells) else { return cells }
        var result = cells, reached = Array(cells)
        while let cell = reached.popLast() {
            for next in cell.neighbors
            where box.contains(next) && sheet.looksFilled(next) && !others.contains(next) && result.insert(next).inserted {
                reached.append(next)
            }
        }
        return result
    }

    /// 像是有豆子、又不归任何零件的地方，挨着的算一处。只有一两格的多半是水印或者插图的边，不提。
    /// - Parameter area: 只看这个区里的。逐格看的时候往外多看了一圈，那里可能是别的区，格子对不上
    static func missedSpots(in sheet: PartsSheetCells, within area: CGRect, parts: [BeadPart]) -> [Set<SheetCell>] {
        var left = Set(sheet.maybe.indices.filter { sheet.maybe[$0] }.map(sheet.cell)
            .filter { area.contains(sheet.calibration.center(of: $0)) })
        for part in parts { cells(of: part, on: sheet.calibration).map { left.subtract($0) } }
        return pieces(of: left, diagonal: true).filter { $0.count > 2 }
    }

    // MARK: - 拆开

    /// 沿手指画的线切开。没有切断时返回 nil。
    /// - Parameters:
    ///   - line: 归一化坐标
    ///   - grid: 零件自己的网格（见 `grid(of:in:)`），错开的也得切得准
    /// - Returns: 从大到小
    static func split(_ cells: Set<SheetCell>, along line: [CGPoint], on grid: PartsGridCalibration) -> [Set<SheetCell>]? {
        var points = line.map { units($0, on: grid) }
        guard points.count > 1, grid.isUsable else { return nil }
        // 起笔、收笔常常差一点没出零件，两头各延长一格半
        func extended(_ end: (x: Double, y: Double), from near: (x: Double, y: Double)) -> (x: Double, y: Double) {
            let d = max(hypot(end.x - near.x, end.y - near.y), 1e-6)
            return (end.x + (end.x - near.x) / d * 1.5, end.y + (end.y - near.y) / d * 1.5)
        }
        let from = points.first { hypot($0.x - points[0].x, $0.y - points[0].y) > 0.5 } ?? points[points.count - 1]
        let to = points.last { hypot($0.x - points[points.count - 1].x, $0.y - points[points.count - 1].y) > 0.5 } ?? points[0]
        points = [extended(points[0], from: from)] + points + [extended(points[points.count - 1], from: to)]

        // 线从相邻两格的中心之间穿过去，这两格就断开
        var cut: Set<Link> = []
        for (a, b) in zip(points, points.dropFirst()) {
            for row in Int((min(a.y, b.y) - 1).rounded(.down))...Int((max(a.y, b.y) + 1).rounded(.down)) {
                for col in Int((min(a.x, b.x) - 1).rounded(.down))...Int((max(a.x, b.x) + 1).rounded(.down)) {
                    let cell = SheetCell(row: row, col: col), center = (x: Double(col) + 0.5, y: Double(row) + 0.5)
                    for next in [SheetCell(row: row, col: col + 1), SheetCell(row: row + 1, col: col)]
                    where crosses(a, b, center, (Double(next.col) + 0.5, Double(next.row) + 0.5)) {
                        cut.insert(Link(cell, next))
                    }
                }
            }
        }
        var found = pieces(of: cells, cut: cut)
        guard found.count > 1 else { return nil }
        // 线画得抖，会在边上蹭下来一两格：还给挨着的那块
        while found.count > 2, let crumb = found.last, crumb.count < 3,
              let host = found.indices.dropLast().max(by: { contacts(crumb, found[$0]) < contacts(crumb, found[$1]) }),
              contacts(crumb, found[host]) > 0 {
            found[host].formUnion(crumb)
            found.removeLast()
        }
        return found.sorted { $0.count > $1.count }
    }

    private struct Link: Hashable {
        let a: SheetCell, b: SheetCell
        init(_ a: SheetCell, _ b: SheetCell) {
            (self.a, self.b) = (a.row, a.col) < (b.row, b.col) ? (a, b) : (b, a)
        }
    }

    private static func contacts(_ a: Set<SheetCell>, _ b: Set<SheetCell>) -> Int {
        a.reduce(0) { $0 + $1.neighbors.filter(b.contains).count }
    }

    /// 两条线段相不相交
    private static func crosses(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double),
                                _ c: (x: Double, y: Double), _ d: (x: Double, y: Double)) -> Bool {
        func side(_ p: (x: Double, y: Double), _ q: (x: Double, y: Double), _ r: (x: Double, y: Double)) -> Bool {
            (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x) > 0
        }
        return side(a, b, c) != side(a, b, d) && side(c, d, a) != side(c, d, b)
    }

    /// 连在一起的算一块，从大到小
    private static func pieces(of cells: Set<SheetCell>, cut: Set<Link> = [], diagonal: Bool = false) -> [Set<SheetCell>] {
        var left = cells, found: [Set<SheetCell>] = []
        while let start = left.popFirst() {
            var piece: Set<SheetCell> = [start], reached = [start]
            while let cell = reached.popLast() {
                for next in diagonal ? cell.neighbors + cell.corners : cell.neighbors
                where left.contains(next) && !cut.contains(Link(cell, next)) {
                    left.remove(next)
                    piece.insert(next)
                    reached.append(next)
                }
            }
            found.append(piece)
        }
        return found.sorted { $0.count > $1.count }
    }

    // MARK: - 改

    /// 让 `part` 正好占住 `cells`，放进清单（原来没有就加在最后）。
    /// 别的零件占着的格子拿过来，一格都不剩的零件去掉。
    /// - Parameters:
    ///   - place: 新零件压在哪张网格上（见 `PartsSheetCells.grid(for:)`）。清单里已有的零件用它自己的
    ///   - judge: 判过色的零件添了新格子，给它们判颜色。判不了时返回 nil，这个零件等下次判色
    static func assign(_ cells: Set<SheetCell>, to part: BeadPart, in parts: [BeadPart], on grid: PartsGridCalibration,
                       place: PartsGridCalibration? = nil, judge: (BeadPart) -> BeadPart? = { _ in nil }) -> [BeadPart] {
        guard !cells.isEmpty else { return parts.filter { $0.id != part.id } }
        var known = colors(of: part, on: grid), touched: Set<UUID> = [part.id]
        var changed = part.gridRect ?? .null
        var result: [BeadPart] = []
        for other in parts where other.id != part.id {
            guard other.pageIndex == part.pageIndex, let own = Self.cells(of: other, on: grid),
                  !own.isDisjoint(with: cells) else {
                result.append(other)
                continue
            }
            let theirs = colors(of: other, on: grid)
            known.merge(theirs.filter { cells.contains($0.key) && $0.value != .deleted }) { mine, new in mine == .deleted ? new : mine }
            changed = changed.union(other.bounds)
            let left = own.subtracting(cells)
            guard !left.isEmpty else { continue }
            touched.insert(other.id)
            result.append(shaped(other, as: left, known: theirs, on: Self.grid(of: other, in: grid) ?? grid, judge: judge))
        }
        let updated = shaped(part, as: cells, known: known, on: Self.grid(of: part, in: grid) ?? place ?? grid, judge: judge)
        // 位置不变：前面可能有零件被拿空去掉了，按它后面第一个还在的零件找
        let after = parts.firstIndex { $0.id == part.id }.map { parts[($0 + 1)...].map(\.id) } ?? []
        let live = Set(result.map(\.id))
        let index = after.first(where: live.contains).flatMap { id in result.firstIndex { $0.id == id } } ?? result.count
        result.insert(updated, at: index)
        return marked(result, page: part.pageIndex, around: changed.union(updated.bounds), touched: touched, on: grid)
    }

    private enum Known: Equatable {
        case fill(PartCellFill)
        /// 用户亲手删掉的
        case deleted
    }

    /// 判过色的零件每一格的颜色。没判过的是空的
    private static func colors(of part: BeadPart, on grid: PartsGridCalibration) -> [SheetCell: Known] {
        guard let corner = corner(of: part, on: grid) else { return [:] }
        var known: [SheetCell: Known] = [:]
        for (r, row) in part.cells.enumerated() {
            for (c, fill) in row.enumerated() {
                let cell = SheetCell(row: corner.row + r, col: corner.col + c)
                if fill.needsBead { known[cell] = .fill(fill) } else if part.isDeleted(row: r, col: c) { known[cell] = .deleted }
            }
        }
        return known
    }

    /// - Parameter grid: 这个零件自己压着的网格
    private static func shaped(_ part: BeadPart, as cells: Set<SheetCell>, known: [SheetCell: Known],
                               on grid: PartsGridCalibration, judge: (BeadPart) -> BeadPart?) -> BeadPart {
        guard let box = Box(cells) else { return part }
        var shaped = part
        shaped.gridRect = grid.rect(from: box.first, to: box.last)
        shaped.bounds = grid.rect(from: box.first, to: box.last)
        shaped.rows = box.last.row - box.first.row + 1
        shaped.cols = box.last.col - box.first.col + 1
        func table<T>(_ value: (SheetCell) -> T) -> [[T]] {
            (box.first.row...box.last.row).map { r in (box.first.col...box.last.col).map { value(SheetCell(row: r, col: $0)) } }
        }
        shaped.beadMask = table { cells.contains($0) ? BeadPart.maskBead : BeadPart.maskBlank }.map { String($0) }
        shaped.gridConfirmed = true
        shaped.handShaped = true
        shaped.cells = []
        shaped.deletedCells = nil
        shaped.space = nil

        func fill(_ cell: SheetCell) -> PartCellFill? {
            if case .fill(let fill)? = known[cell] { return fill }
            return nil
        }
        guard cells.contains(where: { fill($0) != nil }) else { return shaped }
        var judged: [[PartCellFill]] = []
        if cells.contains(where: { fill($0) == nil }) {
            judged = judge(shaped)?.cells ?? []
            guard judged.count == shaped.rows else { return shaped }
        }
        shaped.cells = table { cell in
            guard cells.contains(cell) else { return .empty }
            return fill(cell) ?? judged[cell.row - box.first.row][cell.col - box.first.col]
        }
        for (cell, state) in known where state == .deleted && box.contains(cell) && !cells.contains(cell) {
            shaped.setDeleted(true, row: cell.row - box.first.row, col: cell.col - box.first.col)
        }
        return shaped
    }

    /// 框套着框的零件，互相标清楚哪几格是别人的：判色时要跳过，核对颜色的「空」里也不列。
    private static func marked(_ parts: [BeadPart], page: Int, around changed: CGRect, touched: Set<UUID>,
                               on grid: PartsGridCalibration) -> [BeadPart] {
        let nearby = parts.indices.filter { parts[$0].pageIndex == page && parts[$0].bounds.intersects(changed) }
        let area = nearby.reduce(changed) { $0.union(parts[$1].bounds) }
        var owners: [SheetCell: UUID] = [:]
        for part in parts where part.pageIndex == page && part.bounds.intersects(area) {
            for cell in cells(of: part, on: grid) ?? [] { owners[cell] = part.id }
        }
        var result = parts
        for index in nearby {
            let part = parts[index]
            guard let corner = corner(of: part, on: grid), let mask = part.maskCells else { continue }
            result[index].beadMask = mask.enumerated().map { r, row in
                String(row.enumerated().map { c, mark -> Character in
                    guard mark != BeadPart.maskBead else { return mark }
                    let owner = owners[SheetCell(row: corner.row + r, col: corner.col + c)]
                    return owner == nil || owner == part.id ? BeadPart.maskBlank : BeadPart.maskOther
                })
            }
            if touched.contains(part.id), part.hasCells {
                for i in result[index].cellsOfOtherParts ?? [] {
                    result[index].setDeleted(true, row: i / part.cols, col: i % part.cols)
                }
            }
        }
        return result
    }

    /// 一批格子的外框
    private struct Box {
        let first: SheetCell, last: SheetCell

        init?(_ cells: Set<SheetCell>) {
            guard let any = cells.first else { return nil }
            var low = any, high = any
            for cell in cells {
                low = SheetCell(row: min(low.row, cell.row), col: min(low.col, cell.col))
                high = SheetCell(row: max(high.row, cell.row), col: max(high.col, cell.col))
            }
            (first, last) = (low, high)
        }

        func contains(_ cell: SheetCell) -> Bool {
            cell.row >= first.row && cell.row <= last.row && cell.col >= first.col && cell.col <= last.col
        }
    }
}

private extension SheetCell {
    /// 上下左右
    var neighbors: [SheetCell] {
        [SheetCell(row: row - 1, col: col), SheetCell(row: row + 1, col: col),
         SheetCell(row: row, col: col - 1), SheetCell(row: row, col: col + 1)]
    }

    var corners: [SheetCell] {
        [SheetCell(row: row - 1, col: col - 1), SheetCell(row: row - 1, col: col + 1),
         SheetCell(row: row + 1, col: col - 1), SheetCell(row: row + 1, col: col + 1)]
    }
}
