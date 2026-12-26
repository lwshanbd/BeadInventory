//
//  PartsSheetGrid.swift
//  BeadInventory
//
//  分区对齐模式 - 一个区对准一次格子，再按连通区切出零件
//
//  很多画手把一片零件画在同一张网格上：可能整张图就是一片，也可能分成几个区，
//  区内对齐、区和区之间错开。怎么分的每个画手都不一样，算法猜不准，所以**分区由用户圈**。
//
//  ## 先对格子，再切零件
//
//  多零件模式是反过来的：先按前景像素切零件，再一个一个对格子。零件之间只隔一格、
//  又画了阴影时，那样切会把好几个零件粘成一块；零件套在另一个零件的圆环里也分不开。
//  这里先把一个区的网格对准，再逐格判断有没有豆子，上下左右连着的豆子就是一个零件。
//
//  ## 一格算不算豆子
//
//  - 颜色跟底色明显不同，而且四边有格线；或者整格是黑的（黑豆子跟黑描边分不出格线）；
//  - 颜色跟底色一样，但四边是黑线、里面印着色号字（白纸上的白豆子）。
//
//  底色变暗不算「颜色不同」：阴影和半透明水印都只是把底色压暗。水印笔画也会凑出四条边，
//  但它是灰的，真格线和色号字是黑的。单格的镂空四边也是黑线，靠里面没有字认出来。
//

import CoreGraphics
import Foundation

/// 用户在图纸上圈的一个区，里面的零件共用一张网格。存在 `BeadPartsSheet.sheetZones` 里。
struct PartsGridBlock: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    /// 归一化，相对整张图纸
    var rect: CGRect
    /// nil = 还没量，或者量不出来
    var calibration: PartsGridCalibration?

    /// 零件算不算在这个区里：看中心点
    func contains(_ part: BeadPart) -> Bool {
        rect.contains(CGPoint(x: part.bounds.midX, y: part.bounds.midY))
    }
}

enum PartsSheetGrid {

    /// 图纸整张有多少像素
    static func sheetPixels(of work: PartsWorkImage) -> CGSize {
        guard work.region.width > 0, work.region.height > 0 else { return .zero }
        return CGSize(width: work.image.size.width / work.region.width,
                      height: work.image.size.height / work.region.height)
    }

    // MARK: - 量网格

    /// 给一个区量网格。量不出来返回 nil。
    static func fit(work: PartsWorkImage, rect: CGRect) -> PartsGridCalibration? {
        guard let seed = PartsPitchEstimator.estimateLattice(work: work, parts: [BeadPart(rowBand: 0, bounds: rect)]),
              let bitmap = PartsBitmap.make(from: work, roi: rect, maxPixels: 6_000_000) else { return nil }
        return refine(seed, bitmap: bitmap)
    }

    /// 量出来的格距可能差千分之几，铺过一百多格就是小半格。在更清楚的图上收准。
    ///
    /// 只看「比两边都暗的细线」：阴影是渐变，色块的边只有一侧暗，都不算。横竖共用一个格距。
    private static func refine(_ seed: PartsGridCalibration, bitmap: PartsBitmap) -> PartsGridCalibration {
        let w = bitmap.width, h = bitmap.height
        let perX = Double(w) / Double(bitmap.roi.width), perY = Double(h) / Double(bitmap.roi.height)
        let pitch = seed.cellWidth * perX
        // 至少 3 像素：初值可能只有真格距的三分之一，照它算会窄到认不出粗一点的格线
        let reach = max(3, Int((pitch * 0.12).rounded()))
        guard pitch > 4, w > reach * 4, h > reach * 4 else { return seed }

        let lum = bitmap.quantized.map { Pixel.table[Int($0)].sum / 3 }
        var columns = [Double](repeating: 0, count: w), rows = [Double](repeating: 0, count: h)
        for y in reach..<(h - reach) {
            for x in reach..<(w - reach) {
                let i = y * w + x, v = lum[i]
                let dx = min(lum[i - reach], lum[i + reach]) - v
                if dx > 0 { columns[x] += Double(min(dx, 60)) }
                let dy = min(lum[i - reach * w], lum[i + reach * w]) - v
                if dy > 0 { rows[y] += Double(min(dy, 60)) }
            }
        }
        let px = spectrum(columns), py = spectrum(rows)
        // `estimateLattice` 量出来的可能是两格、三格，也可能只有半格、三分之一格（字的笔画、
        // 描边的两侧也会凑出周期），往哪边错都有。所以各种倍数都试，先找最合拍的那个。
        let longest = Double(min(w, h)) / 5
        func tuned(_ pitch: Double) -> Lattice {
            (-40...40).map { step -> Lattice in
                let p = pitch * (1 + Double(step) * 0.0003)
                return Lattice(pitch: p, x: px(p), y: py(p))
            }.max { $0.score < $1.score }!
        }
        var tried: [Double] = []
        for multiple in 1...3 {
            for divisor in 1...5 {
                let p = pitch * Double(multiple) / Double(divisor)
                if p > 4, p < longest, !tried.contains(where: { abs($0 - p) < p * 0.01 }) { tried.append(p) }
            }
        }
        guard let strongest = tried.map(tuned).max(by: { $0.score < $1.score }) else { return seed }
        // 最合拍的可能是真格距的一半或三分之一。真格距在横竖两个方向上都明显合拍（实测至少四成），
        // 而真格距的两倍、三倍几乎完全不合拍（实测不到一成），中间的线会互相抵消。
        var best = strongest
        for multiple in [2.0, 3.0] where strongest.pitch * multiple < longest {
            let p = strongest.pitch * multiple
            let wider = Lattice(pitch: p, x: px(p), y: py(p))
            if min(wider.x.strength / strongest.x.strength, wider.y.strength / strongest.y.strength) > 0.25 { best = wider }
        }
        return PartsGridCalibration(
            cellWidth: best.pitch / perX, cellHeight: best.pitch / perY,
            originX: Double(bitmap.roi.minX) + best.x.phase / perX,
            originY: Double(bitmap.roi.minY) + best.y.phase / perY
        )
    }

    private struct Lattice {
        var pitch: Double
        var x: (strength: Double, phase: Double)
        var y: (strength: Double, phase: Double)
        var score: Double { x.strength + y.strength }
    }

    /// 给定周期，这条曲线有多合拍、第一条线在哪（像素中心）
    private static func spectrum(_ values: [Double]) -> (Double) -> (strength: Double, phase: Double) {
        let total = max(values.reduce(0, +), 1e-9), mean = total / Double(values.count)
        return { pitch in
            var re = 0.0, im = 0.0
            for (t, v) in values.enumerated() {
                let a = 2 * Double.pi * Double(t) / pitch
                re += (v - mean) * cos(a)
                im += (v - mean) * sin(a)
            }
            var phase = atan2(im, re) / (2 * Double.pi) * pitch
            if phase < 0 { phase += pitch }
            return ((re * re + im * im).squareRoot() / total, phase + 0.5)
        }
    }

    // MARK: - 切零件

    struct Extraction: Sendable {
        var parts: [BeadPart] = []
        /// 只有孤零零一格的不当零件。画手常在每个区的角上放一颗当分区标记（图例里写「不用拼」）。
        var singles = 0
    }

    /// 把一个区切成零件。
    ///
    /// 圈的时候难免切到边上的零件，所以往外多看一圈：零件大半在这个区里就整个算进来。
    static func extract(work: PartsWorkImage, block: PartsGridBlock, within limit: CGRect, page: Int) -> Extraction {
        guard let calibration = block.calibration, calibration.isUsable else { return Extraction() }
        let margin = 40.0
        let area = block.rect.insetBy(dx: -calibration.cellWidth * margin, dy: -calibration.cellHeight * margin)
            .intersection(limit.union(block.rect))
        guard let grid = readCells(work: work, area: area, calibration: calibration) else { return Extraction() }

        // 上下左右连通
        var label = [Int](repeating: -1, count: grid.beads.count)
        var pieces: [[Int]] = []
        for start in grid.beads.indices where grid.beads[start] && label[start] < 0 {
            var cells: [Int] = [], stack = [start]
            label[start] = pieces.count
            while let i = stack.popLast() {
                cells.append(i)
                let r = i / grid.cols, c = i % grid.cols
                for (nr, nc) in [(r - 1, c), (r + 1, c), (r, c - 1), (r, c + 1)]
                where nr >= 0 && nc >= 0 && nr < grid.rows && nc < grid.cols {
                    let n = nr * grid.cols + nc
                    if grid.beads[n], label[n] < 0 {
                        label[n] = pieces.count
                        stack.append(n)
                    }
                }
            }
            pieces.append(cells)
        }

        var result = Extraction()
        for (index, cells) in pieces.enumerated() {
            let inside = cells.filter { block.rect.contains(grid.center($0)) }.count
            guard inside * 2 > cells.count else { continue }
            guard cells.count > 1 else {
                result.singles += 1
                continue
            }
            let rs = cells.map { $0 / grid.cols }, cs = cells.map { $0 % grid.cols }
            let r0 = rs.min()!, r1 = rs.max()!, c0 = cs.min()!, c1 = cs.max()!
            let mask = (r0...r1).map { r in
                String((c0...c1).map { c -> Character in
                    let l = label[r * grid.cols + c]
                    return l == index ? BeadPart.maskBead : (l >= 0 ? BeadPart.maskOther : BeadPart.maskBlank)
                })
            }
            result.parts.append(part(grid.rect(rows: r0...r1, cols: c0...c1), mask: mask, page: page))
        }
        return result
    }

    /// 用户自己补的框、合并出来的框：按所在区的网格定好格子，框里的豆子都算它的，
    /// 已经属于别的零件的除外。
    ///
    /// 一颗豆子都没认出来时 `beadMask` 留空，判色时按颜色判：这种框多半是切零件时漏掉、用户亲手补的，
    /// 不能反过来当成整块都是空的。
    static func fill(_ target: BeadPart, others: [BeadPart], work: PartsWorkImage,
                     calibration: PartsGridCalibration) -> BeadPart {
        let covering = PartsGrid(covering: target.bounds, calibration: calibration)
        var updated = target
        updated.gridRect = covering.rect
        updated.rows = covering.rows
        updated.cols = covering.cols
        updated.gridConfirmed = true
        updated.beadMask = nil
        // 往外多看几格才找得到底色：框得正好时，框里可能整块都是豆子
        let area = covering.rect.insetBy(dx: -calibration.cellWidth * 6, dy: -calibration.cellHeight * 6)
            .intersection(work.region)
        guard let grid = readCells(work: work, area: area, calibration: calibration, partial: true) else { return updated }
        let r0 = Int(((covering.rect.minY - grid.origin.y) / grid.cell.height).rounded())
        let c0 = Int(((covering.rect.minX - grid.origin.x) / grid.cell.width).rounded())
        let mask = (0..<covering.rows).map { r in
            String((0..<covering.cols).map { c -> Character in
                let row = r + r0, col = c + c0
                guard row >= 0, col >= 0, row < grid.rows, col < grid.cols,
                      grid.beads[row * grid.cols + col] else { return BeadPart.maskBlank }
                let center = grid.center(row * grid.cols + col)
                return others.contains { $0.hasMaskedBead(at: center) } ? BeadPart.maskOther : BeadPart.maskBead
            })
        }
        if mask.contains(where: { $0.contains { $0 != BeadPart.maskBlank } }) { updated.beadMask = mask }
        return updated
    }

    /// 不在任何区里的零件用哪张网格：几张候选里挑格线压得最准的。都压不准返回 nil，由用户手动对。
    ///
    /// 单看明暗变化找格线会被色号字带偏（全黑的零件上，白字比格线显眼得多），偏了三分之一格，
    /// 边上就会多认、漏认豆子，所以要验一遍：格子四边都得有线。
    static func align(_ bounds: CGRect, candidates: [PartsGridCalibration], work: PartsWorkImage) -> PartsGridCalibration? {
        var best: (calibration: PartsGridCalibration, share: Double)?
        for calibration in candidates where calibration.isUsable {
            let area = bounds.insetBy(dx: -calibration.cellWidth * 2, dy: -calibration.cellHeight * 2).intersection(work.region)
            guard let grid = readCells(work: work, area: area, calibration: calibration, partial: true), grid.solid > 0 else { continue }
            let share = Double(grid.framed) / Double(grid.solid)
            if share > best?.share ?? 0 { best = (calibration, share) }
        }
        guard let best, best.share > 0.7 else { return nil }
        return best.calibration
    }

    /// 一次填好几个。框叠在一起时一颗豆子只能算给一个零件：从小框填起，填好的马上算「别的零件」，
    /// 套在圆环里的小零件就不会被圆环再算一遍。
    /// - Parameter fillOne: 填一个，第二个参数是同一张图纸上已经认好豆子的别的零件。返回 nil = 这个不用填
    /// - Returns: 填过的那些，次序不保证
    static func fillAll(_ targets: [BeadPart], all: [BeadPart],
                        _ fillOne: (BeadPart, [BeadPart]) -> BeadPart?) -> [BeadPart] {
        var known = all.filter { $0.maskCells != nil }
        return targets.sorted { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }.compactMap { target in
            let others = known.filter { $0.id != target.id && $0.pageIndex == target.pageIndex }
            guard let filled = fillOne(target, others) else { return nil }
            if filled.maskCells != nil {
                known.removeAll { $0.id == filled.id }
                known.append(filled)
            }
            return filled
        }
    }

    /// 判色之前调用：格子定好了、却还不知道哪几格是豆子的零件，按它自己的格子补上。
    /// 单独对过格子的、推过格线或改过格子大小的都是这样。不补的话，零件中间的底色和水印会被判成豆子。
    static func fillMissingMasks(_ targets: [BeadPart], all: [BeadPart], pages: PartsPages) -> [BeadPart] {
        let filled = fillAll(targets, all: all) { part, others in
            guard part.maskCells == nil, let rect = part.gridRect, part.rows > 0, part.cols > 0,
                  let work = pages.work(for: part) else { return nil }
            let own = PartsGridCalibration(
                cellWidth: Double(rect.width) / Double(part.cols), cellHeight: Double(rect.height) / Double(part.rows),
                originX: Double(rect.minX), originY: Double(rect.minY)
            )
            var target = part
            target.bounds = rect
            var filled = fill(target, others: others, work: work, calibration: own)
            filled.bounds = part.bounds
            // 只是补豆子的位置，不能替用户确认格子
            filled.gridConfirmed = part.gridConfirmed
            return filled
        }
        let byId = Dictionary(filled.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        return targets.map { byId[$0.id] ?? $0 }
    }

    private static func part(_ rect: CGRect, mask: [String], page: Int) -> BeadPart {
        var part = BeadPart(rowBand: 0, bounds: rect, gridRect: rect,
                            rows: mask.count, cols: mask[0].count,
                            gridConfirmed: true, page: page == 0 ? nil : page)
        part.beadMask = mask
        return part
    }

    // MARK: - 逐格判断

    private struct Pixel {
        var r: Float, g: Float, b: Float
        var sum: Float { r + g + b }
        static let table: [Pixel] = (0..<QuantizedRGB.count).map {
            let c = QuantizedRGB.center(of: $0)
            return Pixel(r: Float(c.r), g: Float(c.g), b: Float(c.b))
        }
    }

    private struct CellGrid {
        var rows: Int
        var cols: Int
        /// 第 0 行第 0 列的左上角（归一化）
        var origin: CGPoint
        var cell: CGSize
        var beads: [Bool]
        /// 有豆子或者四边有线的格子有几个，其中四边都有线的有几个。格线压准了，两个数差不多
        var solid = 0
        var framed = 0

        func center(_ i: Int) -> CGPoint {
            CGPoint(x: origin.x + (CGFloat(i % cols) + 0.5) * cell.width,
                    y: origin.y + (CGFloat(i / cols) + 0.5) * cell.height)
        }

        func rect(rows r: ClosedRange<Int>, cols c: ClosedRange<Int>) -> CGRect {
            CGRect(x: origin.x + CGFloat(c.lowerBound) * cell.width, y: origin.y + CGFloat(r.lowerBound) * cell.height,
                   width: CGFloat(c.count) * cell.width, height: CGFloat(r.count) * cell.height)
        }
    }

    private struct Cell {
        var color = Pixel(r: 0, g: 0, b: 0)
        /// 四条边上的线有多亮
        var edges: [Float] = []
        /// 中间那块像素从暗到亮排好，算黑色占多少用
        var sums: [Float] = []

        func share(below limit: Float) -> Float {
            sums.isEmpty ? 0 : Float(sums.prefix { $0 < limit }.count) / Float(sums.count)
        }
        /// 几条边比格子本身暗
        var framed: Int { edges.filter { color.sum / 3 - $0 > 18 }.count }
    }

    /// 从图上读一片格子，每格有没有豆子。`area` 里装得下的整格才读。
    /// - Parameter partial: 被 `area` 的边切掉一点、中心还在里面的格子也读
    private static func readCells(work: PartsWorkImage, area: CGRect, calibration: PartsGridCalibration,
                                  partial: Bool = false) -> CellGrid? {
        // 零件区缩小之后，区外的零件跟工作图可能一点不沾，`area` 是空的
        guard !area.isNull, !area.isEmpty, calibration.isUsable else { return nil }
        let cw = calibration.cellWidth, ch = calibration.cellHeight
        // 容一点误差：`area` 正好压在格线上时不能少读一行
        let slack = partial ? 0.5 : 0.01
        let c0 = ((Double(area.minX) - calibration.originX) / cw - slack).rounded(.up)
        let r0 = ((Double(area.minY) - calibration.originY) / ch - slack).rounded(.up)
        let cols = Int((Double(area.maxX) - calibration.originX) / cw + slack - c0)
        let rows = Int((Double(area.maxY) - calibration.originY) / ch + slack - r0)
        guard rows > 0, cols > 0, rows * cols < 400_000 else { return nil }
        let origin = CGPoint(x: calibration.originX + c0 * cw, y: calibration.originY + r0 * ch)
        // 一格 26 像素够看清一像素的格线，再清楚只是更慢
        guard let bitmap = PartsBitmap.make(from: work, roi: area, maxPixels: max(200_000, min(24_000_000, rows * cols * 676)))
        else { return nil }

        let w = bitmap.width, h = bitmap.height
        let px = cw / Double(bitmap.roi.width) * Double(w), py = ch / Double(bitmap.roi.height) * Double(h)
        guard px >= 6, py >= 6 else { return nil }
        let ox = (Double(origin.x) - Double(bitmap.roi.minX)) / Double(bitmap.roi.width) * Double(w)
        let oy = (Double(origin.y) - Double(bitmap.roi.minY)) / Double(bitmap.roi.height) * Double(h)
        let table = Pixel.table
        let reach = max(1, Int((px * 0.1).rounded()))

        func lum(_ x: Int, _ y: Int) -> Float {
            table[Int(bitmap.quantized[min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)])].sum / 3
        }
        func percentile75(_ values: [Float]) -> Float {
            values.isEmpty ? 0 : values.sorted()[(values.count - 1) * 3 / 4]
        }

        var cells: [Cell] = []
        cells.reserveCapacity(rows * cols)
        for r in 0..<rows {
            for c in 0..<cols {
                let x = ox + Double(c) * px, y = oy + Double(r) * py
                var inner: [Pixel] = []
                for yy in Int(y + 0.2 * py)..<max(Int(y + 0.8 * py), Int(y + 0.2 * py) + 1) {
                    for xx in Int(x + 0.2 * px)..<max(Int(x + 0.8 * px), Int(x + 0.2 * px) + 1)
                    where xx >= 0 && yy >= 0 && xx < w && yy < h {
                        inner.append(table[Int(bitmap.quantized[yy * w + xx])])
                    }
                }
                inner.sort { $0.sum < $1.sum }
                var cell = Cell()
                cell.sums = inner.map(\.sum)
                // 亮的那一半取中位：色号字是黑的，占不到一半
                let bright = Array(inner[(inner.count / 2)...])
                if !bright.isEmpty {
                    let mid = bright.count / 2
                    cell.color = Pixel(r: bright.map(\.r).sorted()[mid], g: bright.map(\.g).sorted()[mid],
                                       b: bright.map(\.b).sorted()[mid])
                }
                let alongX = Int(x + 0.25 * px)..<max(Int(x + 0.75 * px), Int(x + 0.25 * px) + 1)
                let alongY = Int(y + 0.25 * py)..<max(Int(y + 0.75 * py), Int(y + 0.25 * py) + 1)
                func vertical(_ at: Double) -> Float {
                    let m = Int(at)
                    return percentile75(alongY.map { yy in ((m - reach)...(m + reach)).map { lum($0, yy) }.min()! })
                }
                func horizontal(_ at: Double) -> Float {
                    let m = Int(at)
                    return percentile75(alongX.map { xx in ((m - reach)...(m + reach)).map { lum(xx, $0) }.min()! })
                }
                cell.edges = [vertical(x), vertical(x + px), horizontal(y), horizontal(y + py)]
                cells.append(cell)
            }
        }
        let judged = judge(cells)
        return CellGrid(rows: rows, cols: cols, origin: origin, cell: CGSize(width: cw, height: ch), beads: judged.beads,
                        solid: zip(cells, judged.inked).filter { $0.framed == 4 || $1 }.count,
                        framed: cells.filter { $0.framed == 4 }.count)
    }

    /// - Returns: `beads` = 是不是豆子；`inked` = 颜色跟底色不同，不管四边有没有线
    private static func judge(_ cells: [Cell]) -> (beads: [Bool], inked: [Bool]) {
        // 底色：四周没有格线的格子里最常见的颜色。不能直接取全区最常见的，零件密的时候那是豆子。
        var votes: [Int: (count: Int, color: Pixel)] = [:]
        let open = cells.filter { $0.framed <= 1 }
        for cell in open.isEmpty ? cells : open {
            let key = Int(cell.color.r / 8) << 16 | Int(cell.color.g / 8) << 8 | Int(cell.color.b / 8)
            votes[key, default: (0, cell.color)].count += 1
        }
        guard let paper = votes.values.max(by: { $0.count < $1.count })?.color else {
            return (cells.map { _ in false }, cells.map { _ in false })
        }
        let square = paper.r * paper.r + paper.g * paper.g + paper.b * paper.b
        func distance(_ a: Pixel, _ b: Pixel) -> Float {
            ((a.r - b.r) * (a.r - b.r) + (a.g - b.g) * (a.g - b.g) + (a.b - b.b) * (a.b - b.b)).squareRoot()
        }
        // 深色底的图纸上「黑线」「压暗」都无从谈起，只看颜色
        guard paper.sum > 270 else {
            let beads = cells.map { distance($0.color, paper) > 40 }
            return (beads, beads)
        }

        func isBlack(_ cell: Cell) -> Bool { cell.share(below: 0.3 * paper.sum) > 0.5 }
        func isColored(_ cell: Cell) -> Bool {
            let k = (cell.color.r * paper.r + cell.color.g * paper.g + cell.color.b * paper.b) / square
            return k > 1.07
                || distance(cell.color, Pixel(r: paper.r * k, g: paper.g * k, b: paper.b * k)) > 14
        }
        func hasText(_ cell: Cell) -> Bool { cell.share(below: 0.42 * paper.sum) > 0.04 }

        // 图纸的格子里印不印色号。不印的话，「没有字」就说明不了那一格是镂空
        let colored = cells.filter { $0.framed == 4 && !isBlack($0) && isColored($0) }
        let printsCodes = colored.isEmpty || colored.filter(hasText).count * 10 >= colored.count * 3

        let beads = cells.map { cell -> Bool in
            if isBlack(cell) { return true }
            if isColored(cell) { return cell.framed >= 3 }
            return cell.edges.allSatisfy { $0 < paper.sum / 6 } && (hasText(cell) || !printsCodes)
        }
        return (beads, cells.map { isBlack($0) || isColored($0) })
    }
}
