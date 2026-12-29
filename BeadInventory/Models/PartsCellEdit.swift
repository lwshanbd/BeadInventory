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

    /// 框住的几行几列
    struct Span {
        let rows: ClosedRange<Int>
        let cols: ClosedRange<Int>
        func contains(_ cell: SheetCell) -> Bool { rows.contains(cell.row) && cols.contains(cell.col) }
    }

    /// 框住了哪几行哪几列，看格子的中心。顺着一颗豆高的零件拖出来的框很扁，一格的中心都没碰到，就算它压着的那一排。
    static func span(of rect: CGRect, on grid: PartsGridCalibration) -> Span? {
        guard grid.isUsable, !rect.isNull, !rect.isInfinite else { return nil }
        let a = units(CGPoint(x: rect.minX, y: rect.minY), on: grid), b = units(CGPoint(x: rect.maxX, y: rect.maxY), on: grid)
        func covered(_ from: Double, _ to: Double) -> ClosedRange<Int> {
            let first = Int((from - 0.5).rounded(.up)), last = Int((to - 0.5).rounded(.down)), middle = Int(((from + to) / 2).rounded(.down))
            return first <= last ? first...last : middle...middle
        }
        return Span(rows: covered(a.y, b.y), cols: covered(a.x, b.x))
    }

    static func cells(in rect: CGRect, on grid: PartsGridCalibration) -> Set<SheetCell> {
        guard let span = span(of: rect, on: grid) else { return [] }
        return Set(span.rows.flatMap { row in span.cols.map { SheetCell(row: row, col: $0) } })
    }

    /// 归一化坐标换成以格为单位
    private static func units(_ point: CGPoint, on grid: PartsGridCalibration) -> (x: Double, y: Double) {
        ((Double(point.x) - grid.originX) / grid.cellWidth, (Double(point.y) - grid.originY) / grid.cellHeight)
    }

    // MARK: - 框选

    /// 框住了大半的零件，「补零件」用。框选是清单页自己按画好的轮廓算的（`partsBoxed`），也是一半以上，要改一起改。
    static func covered(by boxed: Set<SheetCell>, in parts: [BeadPart], on grid: PartsGridCalibration) -> Set<UUID> {
        Set(parts.filter { part in
            guard let own = cells(of: part, on: grid) else { return false }
            return own.filter(boxed.contains).count * 2 >= own.count
        }.map(\.id))
    }

    /// 「补零件」拖的框，去掉蹭到的旁边零件。补的是漏认的，框边压到邻居一两列是手没画准，
    /// 不是要从它身上分一块。框里大半都是别的零件的格子，才是要把这一块分出来，那就原样返回。
    /// - Parameter covered: 框住大半的零件，它们整个算进来
    static func framed(_ box: Set<SheetCell>, covering covered: Set<UUID>, in parts: [BeadPart], on grid: PartsGridCalibration) -> Set<SheetCell> {
        let touched = union(of: parts.filter { !covered.contains($0.id) }, on: grid).intersection(box)
        return touched.count * 2 < box.count ? box.subtracting(touched) : box
    }

    /// 选中的零件和框住的格子合成一个零件，该占哪几格。
    ///
    /// - 选了几个零件：外框里的格子全部算进来，不只是认出来的那些。空着的可能是镂空，也可能是没认出来的豆子，
    ///   这里不猜，判色时再逐格看颜色。以前只收认出来的，漏掉的那几格用户很难补回去；
    /// - 选了零件：它们整个算进来，再加上框里漏认的。旁边的零件只被框进来一点，不动它：方框绕不开旁边的零件。
    ///   用户擦掉、删掉的格子不算漏认的；
    /// - 一个零件都没选上：框的是漏认的零件，就取漏认的那些；框的是某个零件的一部分，就把那一部分分出来；
    /// - 框里什么都没认出来：用户说这里是零件，那就整框都算。
    /// - Parameter drawn: `boxed` 是用户亲手画的框（「补零件」）。里面没有漏认的，也要把框里的格子算进来，不能没反应
    static func combined(_ selected: Set<UUID>, boxed: Set<SheetCell>, in parts: [BeadPart],
                         on grid: PartsGridCalibration, sheet: PartsSheetCells?, drawn: Bool = false) -> Combined {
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
            func moved(_ cells: Set<SheetCell>) -> Set<SheetCell> {
                Set(cells.map { renumbered($0, from: sheet?.grid(at: $0) ?? grid, to: place) })
            }
            let known = bridged(own.union(clumps(missed(boxed), around: own)), missed: missed)
            var open = chosen.count > 1 ? framed(known) : []
            if drawn, open.isEmpty, known == own { open = moved(boxed) }
            // 没选中的零件不动。擦掉过的照样收：用户要的是整片，收多了在判色时会认成空白，收漏了很难补
            open.subtract(known.union(taken))
            let whole = known.union(open)
            return Combined(cells: whole, grid: place, added: whole.subtracting(own), open: open)
        }
        let taken = union(of: others, on: grid), missed = boxed.filter { sheet?.looksFilled($0) == true }.subtracting(taken)
        let inside = boxed.intersection(taken)
        // 框漏认的零件时难免蹭到旁边的，那不是要从它们身上分。只有一两格的漏认多半是水印，不算
        let grazed = missed.count > 2 && inside.count * 2 < boxed.count
        let whole = missed.isEmpty && inside.isEmpty ? boxed : grazed || missed.count >= inside.count ? missed : missed.union(inside)
        return Combined(cells: whole, grid: sheet?.grid(for: whole) ?? grid, added: whole)
    }

    struct Combined {
        /// 占哪几格，按 `grid` 编号
        let cells: Set<SheetCell>
        /// 压在哪张网格上
        let grid: PartsGridCalibration
        /// 其中不是选中的零件本来就有的
        let added: Set<SheetCell>
        /// `added` 里还不知道有没有豆子的，见 `BeadPart.maskOpen`
        var open: Set<SheetCell> = []
    }

    private static func union(of parts: [BeadPart], on grid: PartsGridCalibration, numberedOn place: PartsGridCalibration? = nil) -> Set<SheetCell> {
        parts.reduce(into: []) { $0.formUnion(cells(of: $1, on: grid, numberedOn: place) ?? []) }
    }

    /// 去掉孤零零一两格的：多半是水印，或者画手放的分区标记。挨着 `own` 的留着，那是它漏认的边角。
    static func clumps(_ missed: Set<SheetCell>, around own: Set<SheetCell>) -> Set<SheetCell> {
        pieces(of: missed, diagonal: true).filter { piece in
            piece.count > 2 || piece.contains { !own.isDisjoint(with: $0.neighbors + $0.corners) }
        }.reduce(into: []) { $0.formUnion($1) }
    }

    /// 外框里的每一格
    private static func framed(_ cells: Set<SheetCell>) -> Set<SheetCell> {
        guard let box = Box(cells) else { return [] }
        return Set((box.first.row...box.last.row).flatMap { r in (box.first.col...box.last.col).map { SheetCell(row: r, col: $0) } })
    }

    /// 选中的几块之间还夹着漏认的格子时一起补上，不然合起来还是断的
    private static func bridged(_ cells: Set<SheetCell>, missed: (Set<SheetCell>) -> Set<SheetCell>) -> Set<SheetCell> {
        guard let box = Box(cells) else { return cells }
        let between = missed(framed(cells))
        var result = cells, reached = Array(cells)
        while let cell = reached.popLast() {
            for next in cell.neighbors where box.contains(next) && between.contains(next) && result.insert(next).inserted { reached.append(next) }
        }
        return result
    }

    /// 框住的格子离零件近不近，中间最多隔三格。隔得远的不会是同一个零件。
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

    /// 沿手指画的线切开。划在本来就有的缝里，就从缝那里分开（见 `apart`）。两样都不是时返回 nil。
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
        // 有的零件几块之间本来就隔着一道缝：合并过的，或者擦掉了中间连着的格子。先看这条线切开了哪几块
        let whole = pieces(of: cells), blocks = whole.map { pieces(of: $0, cut: cut) }
        // 沿着缝划，手一抖就会从边上蹭下来几格。穿过缝的地方比蹭下来的多，要分开的就是缝两边的
        let grazed = blocks.joined().reduce(0) { $0 + $1.count } - blocks.reduce(0) { $0 + $1[0].count }
        if let (sides, crossings) = apart(whole, by: points), crossings * 2 > grazed { return sides }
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

    /// 线划在本来就不连着的两块之间，就从那里分开。没有穿过哪道缝时返回 nil。
    /// - Returns: 分成的几份，从大到小；线在几处穿过了缝
    private static func apart(_ blocks: [Set<SheetCell>],
                              by line: [(x: Double, y: Double)]) -> (sides: [Set<SheetCell>], crossings: Int)? {
        guard blocks.count > 1 else { return nil }
        let strokes = Array(zip(line, line.dropFirst()))
        var owner: [SheetCell: Int] = [:]
        for (i, block) in blocks.enumerated() { block.forEach { owner[$0] = i } }

        // 每两块之间，线有没有穿过去。来回穿了两次的等于没穿
        var between: [Int: [Int: Bool]] = [:], crossings = 0
        func compare(_ p: SheetCell, _ q: SheetCell) {
            guard let i = owner[p], let j = owner[q], i != j else { return }
            let from = (x: Double(p.col) + 0.5, y: Double(p.row) + 0.5), to = (x: Double(q.col) + 0.5, y: Double(q.row) + 0.5)
            let crossed = strokes.filter { crosses($0, $1, from, to) }.count % 2 == 1
            if crossed { crossings += 1 }
            if crossed || between[i]?[j] == nil {
                between[i, default: [:]][j] = crossed
                between[j, default: [:]][i] = crossed
            }
        }
        // 只比隔着缝正对着的两格，和斜着挨上的两格：中间没有别的格子，划在零件里面的线碰不到
        let byRow = owner.keys.sorted { ($0.row, $0.col) < ($1.row, $1.col) }
        let byCol = owner.keys.sorted { ($0.col, $0.row) < ($1.col, $1.row) }
        for (p, q) in zip(byRow, byRow.dropFirst()) where p.row == q.row { compare(p, q) }
        for (p, q) in zip(byCol, byCol.dropFirst()) where p.col == q.col { compare(p, q) }
        for p in byRow { p.corners.filter { $0.row > p.row }.forEach { compare(p, $0) } }

        // 线穿过去的两块分在两边，没穿过去的在同一边
        var side = [0: false], reached = [0]
        while true {
            while let i = reached.popLast() {
                for (j, crossed) in between[i] ?? [:] where side[j] == nil {
                    side[j] = side[i] != crossed
                    reached.append(j)
                }
            }
            // 跟谁都没正对着的，拿离得最近的两格比
            let near = byRow.filter { side[owner[$0]!] != nil }, far = byRow.filter { side[owner[$0]!] == nil }
            var closest: (p: SheetCell, q: SheetCell)?, gap = Double.infinity
            for p in near {
                for q in far where hypot(Double(p.row - q.row), Double(p.col - q.col)) < gap {
                    (closest, gap) = ((p, q), hypot(Double(p.row - q.row), Double(p.col - q.col)))
                }
            }
            guard let closest else { break }
            compare(closest.p, closest.q)
            reached = [owner[closest.p]!]
        }
        guard crossings > 0 else { return nil }

        func joined(_ picked: [Int]) -> Set<SheetCell> { picked.reduce(into: []) { $0.formUnion(blocks[$1]) } }
        let settled = between.allSatisfy { i, others in others.allSatisfy { (side[i] != side[$0]) == $1 } }
        if settled {
            let sides = [true, false].map { which in joined(blocks.indices.filter { side[$0] == which }) }
            return (sides.sorted { $0.count > $1.count }, crossings)
        }
        // 只划开了几块中的一段，说不清谁跟谁在一边：碰到的一块一份，没碰到的跟着最大的那份
        let touched = blocks.indices.filter { between[$0]?.values.contains(true) == true }
        var found = touched.map { blocks[$0] }
        found[0].formUnion(joined(blocks.indices.filter { !touched.contains($0) }))
        return (found, crossings)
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

    /// 上下左右四格
    static func around(_ cell: SheetCell) -> Set<SheetCell> { Set(cell.neighbors) }

    /// 连在一起的算一块，从大到小
    static func pieces(of cells: Set<SheetCell>) -> [Set<SheetCell>] { pieces(of: cells, cut: []) }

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
    ///   - open: `cells` 里还不知道有没有豆子的，见 `BeadPart.maskOpen`
    ///   - judge: 判过色的零件添了新格子，给它们判颜色。判不了时返回 nil：这个零件的颜色全部清掉，
    ///     核对过的也在内，等下次整个重判
    static func assign(_ cells: Set<SheetCell>, to part: BeadPart, in parts: [BeadPart], on grid: PartsGridCalibration,
                       place: PartsGridCalibration? = nil, open: Set<SheetCell> = [],
                       judge: (BeadPart) -> BeadPart? = { _ in nil }) -> [BeadPart] {
        guard !cells.isEmpty else { return parts.filter { $0.id != part.id } }
        let home = Self.grid(of: part, in: grid) ?? place ?? grid
        var known = colors(of: part, on: grid), open = open.union(undecided(in: part, on: grid))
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
            let theirs = colors(of: other, on: grid), theirOpen = undecided(in: other, on: grid)
            for cell in taken {
                let here = renumbered(cell, from: theirHome, to: home)
                if let color = theirs[cell], known[here] == nil || known[here] == .deleted { known[here] = color }
                if theirOpen.contains(cell) { open.insert(here) }
            }
            changed = changed.union(other.bounds)
            let left = own.subtracting(taken)
            guard !left.isEmpty else { continue }
            result.append(shaped(other, as: left, open: theirOpen, known: theirs, on: theirHome, judge: judge))
        }
        let updated = shaped(part, as: cells, open: open, known: known, on: home, judge: judge)
        // 在清单里的位置不变。前面的零件可能被拿空、去掉，下标会变，所以插到它后面第一个还在的零件前面
        let after = parts.firstIndex { $0.id == part.id }.map { parts[($0 + 1)...].map(\.id) } ?? []
        let live = Set(result.map(\.id))
        let index = after.first(where: live.contains).flatMap { id in result.firstIndex { $0.id == id } } ?? result.count
        result.insert(updated, at: index)
        return marked(result, page: part.pageIndex, around: changed.union(updated.bounds), on: grid)
    }

    /// 零件的格子里，还不知道有没有豆子的。判过色、判成空的不算它的格子，用户再补上就是认定的豆子
    private static func undecided(in part: BeadPart, on grid: PartsGridCalibration) -> Set<SheetCell> {
        guard let corner = corner(of: part, on: grid), let mask = part.maskCells, let own = cells(of: part, on: grid) else { return [] }
        return own.filter { cell in
            let r = cell.row - corner.row, c = cell.col - corner.col
            return mask.indices.contains(r) && mask[r].indices.contains(c) && mask[r][c] == BeadPart.maskOpen
        }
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
    private static func shaped(_ part: BeadPart, as cells: Set<SheetCell>, open: Set<SheetCell>, known: [SheetCell: Known],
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
        shaped.beadMask = table { !cells.contains($0) ? BeadPart.maskBlank : open.contains($0) ? BeadPart.maskOpen : BeadPart.maskBead }.map { String($0) }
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
                    if mine.contains(cell) { return mark == BeadPart.maskOpen ? mark : BeadPart.maskBead }
                    if theirs.contains(cell) { return BeadPart.maskOther }
                    return BeadPart.isOwn(mark) ? mark : BeadPart.maskBlank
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
