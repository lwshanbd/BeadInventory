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
//  判过色的零件，颜色跟着格子走：用户核对过的色号不会因为改了形状就作废。新添的格子现判，
//  判不了的（图纸不在这台设备上）整个零件等下次重判。
//
//  ## 错开的零件
//
//  同一个区里格子大小一样，但画手一排一排贴上去，有的整排错开了小半格。这种零件压在自己的网格上
//  （`grid(of:in:)`），格子的编号仍然按区的网格取最近的。
//
//  往下错开将近半格的第 21 行，跟往上错开将近半格的第 22 行，其实是同一排。所以几个零件的格子要放到一起时
//  （合并、拿走别人的格子、标哪几格是别人的），得先换成按同一张网格编号，见 `renumbered`。
//
//  下面的 `grid` 参数都是**区的**网格，只有 `split` 的 `ownGrid` 是零件自己的。零件的框按它自己的那张画。
//  除了 `assign` 会自己筛，`parts` 都只传同一张图纸上的。
//

import CoreGraphics
import Foundation

enum PartsCellEdit {

    // MARK: - 占哪几格

    /// 零件自己压着的那张网格：编号跟区的一样，起点可能错开小半格。
    /// 格子大小跟这个区不一样的返回 nil：那是单独对过格子的，或者别的区的。
    static func grid(of part: BeadPart, in zone: PartsGridCalibration) -> PartsGridCalibration? {
        guard let rect = part.gridRect, part.rows > 0, part.cols > 0, zone.isUsable,
              // 从头铺到尾差不到五分之一格，才算一样大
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
    /// - Parameter place: 按哪张网格编号。不给就按它自己的
    static func cells(of part: BeadPart, on grid: PartsGridCalibration, numberedOn place: PartsGridCalibration? = nil) -> Set<SheetCell>? {
        guard let corner = corner(of: part, on: grid), let own = part.ownCells, let home = Self.grid(of: part, in: grid) else { return nil }
        var cells: Set<SheetCell> = []
        for (r, row) in own.enumerated() {
            for (c, mine) in row.enumerated() where mine { cells.insert(SheetCell(row: corner.row + r, col: corner.col + c)) }
        }
        return cells.isEmpty ? nil : Set(cells.map { renumbered($0, from: home, to: place ?? home) })
    }

    /// 同一个地方，换成按另一张网格编号。两张网格的格子一样大，起点差不到半格的编号不变，差到半格以上的差一格。
    private static func renumbered(_ cell: SheetCell, from own: PartsGridCalibration, to place: PartsGridCalibration) -> SheetCell {
        SheetCell(row: cell.row + Int(((own.originY - place.originY) / place.cellHeight).rounded()),
                  col: cell.col + Int(((own.originX - place.originX) / place.cellWidth).rounded()))
    }

    /// 一圈里有哪几格，看格子的中心。
    /// - Parameter outline: 手指画的那一圈（归一化），首尾自动连上
    static func cells(inside outline: [CGPoint], on grid: PartsGridCalibration) -> Set<SheetCell> {
        guard outline.count > 2, grid.isUsable else { return [] }
        let points = outline.map { units($0, on: grid) }
        let ys = points.map(\.y)
        var cells: Set<SheetCell> = []
        // 一行一行扫：从左往右碰到这一圈几次，每次是往上穿还是往下穿。两个方向的次数不一样多，就在圈里。
        // 一笔绕了两圈也照样算在里面
        for row in Int(ys.min()!.rounded(.down))...Int(ys.max()!.rounded(.down)) {
            let y = Double(row) + 0.5
            var crossings: [(x: Double, turn: Int)] = []
            for (i, a) in points.enumerated() {
                let b = points[(i + 1) % points.count]
                if (a.y > y) != (b.y > y) { crossings.append((a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x), a.y > y ? 1 : -1)) }
            }
            crossings.sort { $0.x < $1.x }
            var turns = 0
            for (from, to) in zip(crossings, crossings.dropFirst()) {
                turns += from.turn
                let first = Int((from.x - 0.5).rounded(.up)), last = Int((to.x - 0.5).rounded(.down))
                guard turns != 0, first <= last else { continue }
                for col in first...last { cells.insert(SheetCell(row: row, col: col)) }
            }
        }
        return cells
    }

    /// 框住了哪几格，看格子的中心。顺着一颗豆高的零件拖出来的框很扁，一格的中心都没碰到，就算它压着的那一排。
    static func cells(in rect: CGRect, on grid: PartsGridCalibration) -> Set<SheetCell> {
        guard grid.isUsable else { return [] }
        let a = units(CGPoint(x: rect.minX, y: rect.minY), on: grid), b = units(CGPoint(x: rect.maxX, y: rect.maxY), on: grid)
        func covered(_ from: Double, _ to: Double) -> ClosedRange<Int> {
            let first = Int((from - 0.5).rounded(.up)), last = Int((to - 0.5).rounded(.down)), middle = Int(((from + to) / 2).rounded(.down))
            return first <= last ? first...last : middle...middle
        }
        return Set(covered(a.y, b.y).flatMap { row in covered(a.x, b.x).map { SheetCell(row: row, col: $0) } })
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

    /// 「补一个零件」拖的框，去掉蹭到的旁边零件。补的是漏认的，框边压到邻居一两列是手没画准，
    /// 不是要从它身上分一块。框里大半都是别的零件的格子，才是要把这一块分出来，那就原样返回。
    /// - Parameter covered: 框住大半的零件，它们整个算进来
    static func framed(_ box: Set<SheetCell>, covering covered: Set<UUID>, in parts: [BeadPart], on grid: PartsGridCalibration) -> Set<SheetCell> {
        let touched = union(of: parts.filter { !covered.contains($0.id) }, on: grid).intersection(box)
        return touched.count * 2 < box.count ? box.subtracting(touched) : box
    }

    /// 选中的零件和圈住的格子合成一个零件，该占哪几格。
    ///
    /// - 选了零件：它们整个算进来，再加上圈里漏认的。旁边的零件只被圈进来一点，不动它，多半是手画歪了。
    ///   用户擦掉、删掉的格子不算漏认的；
    /// - 一个零件都没选上：圈的是漏认的零件，就取漏认的那些；圈的是某个零件的一部分，就把那一部分分出来；
    /// - 圈里什么都没认出来：用户说这里是零件，那就整圈都算。
    static func combined(_ selected: Set<UUID>, circled: Set<SheetCell>, in parts: [BeadPart],
                         on grid: PartsGridCalibration, sheet: PartsSheetCells?) -> Combined {
        let chosen = parts.filter { selected.contains($0.id) }, others = parts.filter { !selected.contains($0.id) }
        // 几块的起点可能错开得不一样，都压到最大的那块的网格上
        let sizes = chosen.map { ($0, cells(of: $0, on: grid)?.count ?? 0) }
        if let largest = sizes.max(by: { $0.1 < $1.1 }), largest.1 > 0, let place = Self.grid(of: largest.0, in: grid) {
            let own = union(of: chosen, on: grid, numberedOn: place), taken = union(of: others, on: grid, numberedOn: place)
            /// 逐格看的结果里漏认的，也换成按这张网格编号
            func missed(_ candidates: Set<SheetCell>) -> Set<SheetCell> {
                Set(candidates.filter { sheet?.looksMissed($0) == true }.map { renumbered($0, from: sheet?.grid(at: $0) ?? grid, to: place) })
                    .subtracting(taken)
            }
            let whole = bridged(own.union(missed(circled)), missed: missed)
            return Combined(cells: whole, grid: place, added: whole.subtracting(own))
        }
        let taken = union(of: others, on: grid), missed = circled.filter { sheet?.looksFilled($0) == true }.subtracting(taken)
        let inside = circled.intersection(taken)
        let whole = missed.isEmpty && inside.isEmpty ? circled : missed.count >= inside.count ? missed : missed.union(inside)
        return Combined(cells: whole, grid: sheet?.grid(for: whole) ?? grid, added: whole)
    }

    struct Combined {
        /// 占哪几格，按 `grid` 编号
        let cells: Set<SheetCell>
        /// 压在哪张网格上
        let grid: PartsGridCalibration
        /// 其中不是选中的零件本来就有的
        let added: Set<SheetCell>
    }

    private static func union(of parts: [BeadPart], on grid: PartsGridCalibration, numberedOn place: PartsGridCalibration? = nil) -> Set<SheetCell> {
        parts.reduce(into: []) { $0.formUnion(cells(of: $1, on: grid, numberedOn: place) ?? []) }
    }

    /// 选中的几块之间还夹着漏认的格子时一起补上，不然合起来还是断的
    private static func bridged(_ cells: Set<SheetCell>, missed: (Set<SheetCell>) -> Set<SheetCell>) -> Set<SheetCell> {
        guard let box = Box(cells) else { return cells }
        let between = missed(Set((box.first.row...box.last.row).flatMap { r in (box.first.col...box.last.col).map { SheetCell(row: r, col: $0) } }))
        var result = cells, reached = Array(cells)
        while let cell = reached.popLast() {
            for next in cell.neighbors where box.contains(next) && between.contains(next) && result.insert(next).inserted { reached.append(next) }
        }
        return result
    }

    /// 圈住的格子离零件近不近，中间最多隔三格。隔得远的不会是同一个零件。
    static func isNear(_ a: Set<SheetCell>, _ b: Set<SheetCell>) -> Bool {
        guard let a = Box(a), let b = Box(b) else { return false }
        return a.first.row - 4 <= b.last.row && b.first.row - 4 <= a.last.row
            && a.first.col - 4 <= b.last.col && b.first.col - 4 <= a.last.col
    }

    /// 拿不准的格子里不归任何零件的，挨着的算一处，斜着挨也算。只有一两格的多半是水印或者插图的边，不提。
    /// 认定是豆子的不用列：切零件时都归了零件，现在不归谁，是用户自己擦掉、删掉的。
    /// - Parameter area: 只看这个区里的。逐格看的时候往外多看了 40 格，那里可能是别的区，格子对不上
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
    ///   - ownGrid: 零件自己的网格（见 `grid(of:in:)`），错开的也得切得准
    /// - Returns: 从大到小
    static func split(_ cells: Set<SheetCell>, along line: [CGPoint], ownGrid: PartsGridCalibration) -> [Set<SheetCell>]? {
        var points = line.map { units($0, on: ownGrid) }
        guard points.count > 1, ownGrid.isUsable else { return nil }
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
        // 合并过的零件，几块之间常常本来就隔着一道缝。只看这条线切开了哪几块
        let blocks = pieces(of: cells).map { pieces(of: $0, cut: cut) }
        var found = blocks.filter { $0.count > 1 }.flatMap { $0 }.sorted { $0.count > $1.count }
        guard !found.isEmpty else { return nil }
        // 线画得抖，会在边上蹭下来一两格：还给挨着的那块
        while found.count > 2, let crumb = found.last, crumb.count < 3,
              let host = found.indices.dropLast().max(by: { contacts(crumb, found[$0]) < contacts(crumb, found[$1]) }),
              contacts(crumb, found[host]) > 0 {
            found[host].formUnion(crumb)
            found.removeLast()
        }
        found.sort { $0.count > $1.count }
        // 没被切到的还跟着最大的那份，它还是原来的零件
        blocks.filter { $0.count == 1 }.forEach { found[0].formUnion($0[0]) }
        return found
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

    /// 让 `part` 正好占住 `cells`，放进清单（原来没有就加在最后）。`cells` 按 `part` 自己压着的网格编号。
    /// 别的零件占着的格子拿过来，一格都不剩的零件去掉。
    /// - Parameters:
    ///   - place: 新零件压在哪张网格上（见 `PartsSheetCells.grid(for:)`）。清单里已有的零件用它自己的
    ///   - judge: 判过色的零件添了新格子，给它们判颜色。判不了时返回 nil：这个零件的颜色全部清掉，
    ///     核对过的也在内，等下次整个重判
    static func assign(_ cells: Set<SheetCell>, to part: BeadPart, in parts: [BeadPart], on grid: PartsGridCalibration,
                       place: PartsGridCalibration? = nil, judge: (BeadPart) -> BeadPart? = { _ in nil }) -> [BeadPart] {
        guard !cells.isEmpty else { return parts.filter { $0.id != part.id } }
        let home = Self.grid(of: part, in: grid) ?? place ?? grid
        var known = colors(of: part, on: grid)
        var changed = part.gridRect ?? .null
        var result: [BeadPart] = []
        for other in parts where other.id != part.id {
            guard other.pageIndex == part.pageIndex, let own = Self.cells(of: other, on: grid), let theirHome = Self.grid(of: other, in: grid) else {
                result.append(other)
                continue
            }
            let taken = own.filter { cells.contains(renumbered($0, from: theirHome, to: home)) }
            guard !taken.isEmpty else {
                result.append(other)
                continue
            }
            let theirs = colors(of: other, on: grid)
            for cell in taken {
                let here = renumbered(cell, from: theirHome, to: home)
                if let color = theirs[cell], known[here] == nil || known[here] == .deleted { known[here] = color }
            }
            changed = changed.union(other.bounds)
            let left = own.subtracting(taken)
            guard !left.isEmpty else { continue }
            result.append(shaped(other, as: left, known: theirs, on: theirHome, judge: judge))
        }
        let updated = shaped(part, as: cells, known: known, on: home, judge: judge)
        // 在清单里的位置不变。前面的零件可能被拿空、去掉，下标会变，所以插到它后面第一个还在的零件前面
        let after = parts.firstIndex { $0.id == part.id }.map { parts[($0 + 1)...].map(\.id) } ?? []
        let live = Set(result.map(\.id))
        let index = after.first(where: live.contains).flatMap { id in result.firstIndex { $0.id == id } } ?? result.count
        result.insert(updated, at: index)
        return marked(result, page: part.pageIndex, around: changed.union(updated.bounds), on: grid)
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
        // 去掉的格子在图上有颜色，不记下来的话核对页的「空」里会列着它，看着像判错了
        for cell in known.keys where box.contains(cell) && !cells.contains(cell) {
            shaped.setDeleted(true, row: cell.row - box.first.row, col: cell.col - box.first.col)
        }
        return shaped
    }

    /// 框套着框的零件，互相标清楚哪几格是别人的：判色时要跳过，核对颜色的「空」里也不列。
    /// 一格有主了就按主人标。核对颜色那屏擦格子不改 `beadMask`，照原来的标记算，同一颗豆子重新判色时两边都会算。
    private static func marked(_ parts: [BeadPart], page: Int, around changed: CGRect, on grid: PartsGridCalibration) -> [BeadPart] {
        let onPage = parts.indices.filter { parts[$0].pageIndex == page }
        var result = parts
        for index in onPage where parts[index].bounds.intersects(changed) {
            let part = parts[index]
            guard let corner = corner(of: part, on: grid), let home = Self.grid(of: part, in: grid), let mask = part.maskCells else { continue }
            let mine = cells(of: part, on: grid) ?? []
            let theirs = union(of: onPage.filter { $0 != index && parts[$0].bounds.intersects(part.bounds) }.map { parts[$0] }, on: grid, numberedOn: home)
            result[index].beadMask = mask.enumerated().map { r, row in
                String(row.enumerated().map { c, mark -> Character in
                    let cell = SheetCell(row: corner.row + r, col: corner.col + c)
                    if mine.contains(cell) { return BeadPart.maskBead }
                    if theirs.contains(cell) { return BeadPart.maskOther }
                    return mark == BeadPart.maskBead ? mark : BeadPart.maskBlank
                })
            }
            guard part.hasCells else { continue }
            for i in result[index].cellsOfOtherParts ?? [] {
                result[index].setDeleted(true, row: i / part.cols, col: i % part.cols)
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
