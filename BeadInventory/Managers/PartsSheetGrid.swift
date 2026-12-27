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
//  - 颜色跟附近的底色明显不同，而且四边有格线；或者整格是黑的（黑豆子跟黑描边分不出格线）；
//  - 颜色跟底色一样，但四边都有线、里面印着色号字（白纸上的白豆子）。
//
//  每个画手的图纸都不一样，**不要拿一张图去调死数值**：格线有黑的、灰的，每五格还常画一条红的；
//  底色有渐变的、垫着插画的。所以底色跟附近比，格线多深由这张图自己的豆子来定。
//
//  - 底色变暗不算「颜色不同」：阴影和半透明水印都只是把底色压暗；
//  - 水印压在底色上也会变色，但那一格里还露着底色，豆子格里没有；
//  - 单格的镂空四边也有线，靠里面没有字、颜色跟底色一模一样认出来。
//
//  剩下拿不准的（线偏淡、少一条边），挨着认定的豆子才算，不挨着的记在 `PartsSheetCells.maybe` 里。
//  再怎么改也会有认错的，用户在零件清单里按格子改，见 `PartsCellEdit`。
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

/// 一个区逐格看过的结果。零件清单里改零件时也用它，格子不用再对一次。
struct PartsSheetCells: Sendable {
    let calibration: PartsGridCalibration
    /// 第 0 行第 0 列是网格上的哪一格
    let first: SheetCell
    let rows: Int
    let cols: Int
    /// 认定有豆子的，一行接一行
    let beads: [Bool]
    /// 有点像豆子，但拿不准，也不挨着认定的豆子
    let maybe: [Bool]
    /// 有的零件没压在这张网格上，整体错开了小半格（占一格的几分之几）。第 0 个是没错开的
    fileprivate let drifts: [Drift]
    /// 每一格是按哪个位置读的，`drifts` 的下标
    fileprivate let drift: [UInt8]
    /// 有豆子或者四边有线的格子有几个，其中四边都有线的有几个。格线压准了，两个数差不多
    fileprivate let solid: Int
    fileprivate let framed: Int

    func cell(_ i: Int) -> SheetCell { SheetCell(row: first.row + i / cols, col: first.col + i % cols) }

    /// 网格上这一格在不在读过的范围里，在的话排第几
    func index(of cell: SheetCell) -> Int? {
        let r = cell.row - first.row, c = cell.col - first.col
        return r >= 0 && c >= 0 && r < rows && c < cols ? r * cols + c : nil
    }

    /// 这批格子实际压在哪张网格上：编号跟 `calibration` 一样，起点可能错开小半格
    func grid(for cells: Set<SheetCell>) -> PartsGridCalibration {
        var votes: [UInt8: Int] = [:]
        for cell in cells { if let i = index(of: cell) { votes[drift[i], default: 0] += 1 } }
        return grid(votes.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? 0)
    }

    fileprivate func grid(_ drift: UInt8) -> PartsGridCalibration {
        var moved = calibration
        moved.originX += drifts[Int(drift)].x * calibration.cellWidth
        moved.originY += drifts[Int(drift)].y * calibration.cellHeight
        return moved
    }

    fileprivate struct Drift: Sendable {
        var x = 0.0, y = 0.0
        func distance(to other: Drift) -> Double { max(abs(x - other.x), abs(y - other.y)) }
    }

    /// 像是有豆子的格子，拿不准的也算。用户圈了、框了这一片，说明这里就是有东西
    func looksFilled(_ cell: SheetCell) -> Bool {
        index(of: cell).map { beads[$0] || maybe[$0] } ?? false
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
    ///
    /// 用户随手一框，框大一点小一点、带没带进别的东西，量出来都得一样。所以不从一个初值附近找
    /// （初值偏了就再也找不回来），而是把所有可能的格距扫一遍，挑跟图上的线最合拍的。
    static func fit(work: PartsWorkImage, rect: CGRect) -> PartsGridCalibration? {
        guard let bitmap = PartsBitmap.make(from: work, roi: rect, maxPixels: 6_000_000) else { return nil }
        let w = bitmap.width, h = bitmap.height
        guard min(w, h) >= 24 else { return nil }
        let across = spectrum(lines(bitmap.quantized, from: 0, length: w, depth: h, step: 1, stride: w))
        let down = spectrum(lines(bitmap.quantized, from: 0, length: h, depth: w, step: w, stride: 1))
        func lattice(_ pitch: Double) -> Lattice { Lattice(pitch: pitch, x: across(pitch), y: down(pitch)) }

        // 铺过的格子越多，格距差一点就越不合拍，所以越小的格距步子要越细
        let longest = Double(min(w, h)) / 3, fineness = 0.3 / Double(max(w, h))
        var tried: [Lattice] = [], pitch = 4.5
        while pitch < longest {
            tried.append(lattice(pitch))
            pitch += pitch * pitch * fineness
        }
        guard let strongest = tried.map(\.score).max(), strongest > 0 else { return nil }
        // 真格距的一半、三分之一处也有线，几乎一样合拍；它的两倍、五倍（每五格一条粗线）差得远。取最大的那个峰。
        let peaks = tried.indices.filter { i in
            tried[i].score > strongest * 0.75 && tried[max(0, i - 1)...min(tried.count - 1, i + 1)].allSatisfy { $0.score <= tried[i].score }
        }
        guard let rough = peaks.last.map({ tried[$0] }) else { return nil }
        let step = rough.pitch * rough.pitch * fineness
        guard let best = (-40...40).map({ lattice(rough.pitch + step * 2 * Double($0) / 40) }).max(by: { $0.score < $1.score })
        else { return nil }
        let perX = Double(w) / Double(bitmap.roi.width), perY = Double(h) / Double(bitmap.roi.height)
        return PartsGridCalibration(
            cellWidth: best.pitch / perX, cellHeight: best.pitch / perY,
            originX: Double(bitmap.roi.minX) + best.x.phase / perX,
            originY: Double(bitmap.roi.minY) + best.y.phase / perY
        )
    }

    /// 每一列（或每一行）上有多少格线。
    ///
    /// 只看「比两边都暗的细线」：阴影是渐变，色块的边只有一侧暗，都不算。
    /// 色号字一格印一个，竖笔画跟格线一样有规律，但笔画短、格线长，所以连得越长算得越重。
    /// - Parameters:
    ///   - from: 左上角那个像素的下标
    ///   - length: 有几列；`step` = 往右一列，下标加多少
    ///   - depth: 一列多长；`stride` = 往下一个像素，下标加多少
    private static func lines(_ pixels: [Int32], from: Int, length: Int, depth: Int, step: Int, stride: Int) -> [Double] {
        let ink = Pixel.inks
        let reach = 3
        // 竖线跟横线交叉的地方两边也是暗的，断这么几个像素不算断
        let gap = 3
        // 再长也只算这么长：一条边框线不能压过几百条格线
        let longest = 60
        var total = [Double](repeating: 0, count: length)
        guard length > reach * 2 else { return total }
        for column in reach..<(length - reach) {
            var run = 0, blank = 0, sum = 0.0
            func close() {
                if run > 0 { sum += Double(min(run, longest) * min(run, longest)) }
                run = 0
            }
            for row in 0..<depth {
                let i = from + row * stride + column * step
                if min(ink[Int(pixels[i - reach * step])], ink[Int(pixels[i + reach * step])]) - ink[Int(pixels[i])] > 14 {
                    run += 1 + blank
                    blank = 0
                } else if run > 0 {
                    blank += 1
                    if blank > gap {
                        close()
                        blank = 0
                    }
                }
            }
            close()
            total[column] = sum
        }
        return total
    }

    private struct Lattice {
        var pitch: Double
        var x: (strength: Double, phase: Double)
        var y: (strength: Double, phase: Double)
        var score: Double { x.strength + y.strength }
    }

    /// 给定周期，这条曲线有多合拍、第一条线在哪（像素中心）。
    ///
    /// 分成几段各看各的，再把合拍的程度加起来：一个区里常有几排零件错开小半格，
    /// 整条一起看的话，格距会被带偏一点去迁就它们，铺过一百格就差出去了。一段太短又量不准，小的区少分几段。
    private static func spectrum(_ values: [Double]) -> (Double) -> (strength: Double, phase: Double) {
        let segments = min(4, max(1, values.count / 500))
        let total = max(values.reduce(0, +), 1e-9), mean = total / Double(values.count)
        let length = (values.count + segments - 1) / segments
        return { pitch in
            // 逐个乘上去转角度，比每个点都算一遍正弦余弦快得多
            let turn = 2 * Double.pi / pitch, c = cos(turn), s = sin(turn)
            var sums = [SIMD2<Double>](repeating: .zero, count: segments), x = 1.0, y = 0.0
            values.withUnsafeBufferPointer { values in
                for segment in 0..<segments {
                    var re = 0.0, im = 0.0
                    for i in segment * length..<min(values.count, (segment + 1) * length) {
                        re += (values[i] - mean) * x
                        im += (values[i] - mean) * y
                        (x, y) = (x * c - y * s, x * s + y * c)
                    }
                    sums[segment] = SIMD2(re, im)
                }
            }
            func size(_ v: SIMD2<Double>) -> Double { (v * v).sum().squareRoot() }
            // 线在哪儿听多数的：挑跟别的几段最一致的那一段，把跟它差不多的合起来
            let lead = sums.max { a, b in
                sums.reduce(0) { $0 + max(0, ($1 * a).sum()) } / max(size(a), 1e-9) < sums.reduce(0) { $0 + max(0, ($1 * b).sum()) } / max(size(b), 1e-9)
            } ?? .zero
            let agreed = sums.filter { ($0 * lead).sum() > 0.7 * size($0) * size(lead) }.reduce(.zero, +)
            var phase = atan2(agreed.y, agreed.x) / (2 * Double.pi) * pitch
            if phase < 0 { phase += pitch }
            return (sums.map(size).reduce(0, +) / total, phase + 0.5)
        }
    }

    // MARK: - 切零件

    struct Extraction: Sendable {
        var parts: [BeadPart] = []
        /// 只有孤零零一格的不当零件。画手常在每个区的角上放一颗当分区标记（图例里写「不用拼」）。
        var singles = 0
        /// 逐格看过的结果，零件清单里改零件时接着用
        var cells: PartsSheetCells?
    }

    /// 逐格看一个区。圈的时候难免切到边上的零件，所以往外多看一圈。
    static func survey(work: PartsWorkImage, block: PartsGridBlock, within limit: CGRect) -> PartsSheetCells? {
        guard let calibration = block.calibration, calibration.isUsable else { return nil }
        let margin = 40.0
        let area = block.rect.insetBy(dx: -calibration.cellWidth * margin, dy: -calibration.cellHeight * margin)
            .intersection(limit.union(block.rect))
        return survey(work: work, area: area, calibration: calibration, seeksDrift: true)
    }

    /// 把一个区切成零件。零件大半在这个区里就整个算进来。
    static func extract(work: PartsWorkImage, block: PartsGridBlock, within limit: CGRect, page: Int) -> Extraction {
        guard let grid = survey(work: work, block: block, within: limit) else { return Extraction() }

        // 上下左右连通。错开的量不一样的不算连着：那是挨得近的两个零件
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
                    if grid.beads[n], label[n] < 0,
                       grid.drift[n] == grid.drift[i] || grid.drifts[Int(grid.drift[n])].distance(to: grid.drifts[Int(grid.drift[i])]) < 0.25 {
                        label[n] = pieces.count
                        stack.append(n)
                    }
                }
            }
            pieces.append(cells)
        }

        var result = Extraction(cells: grid)
        for (index, cells) in pieces.enumerated() {
            let inside = cells.filter { block.rect.contains(grid.calibration.center(of: grid.cell($0))) }.count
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
            let rect = grid.grid(for: Set(cells.map(grid.cell))).rect(from: grid.cell(r0 * grid.cols + c0), to: grid.cell(r1 * grid.cols + c1))
            result.parts.append(part(rect, mask: mask, page: page))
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
        guard let grid = survey(work: work, area: area, calibration: calibration, partial: true) else { return updated }
        let corner = calibration.cell(at: CGPoint(x: covering.rect.minX + calibration.cellWidth / 2,
                                                  y: covering.rect.minY + calibration.cellHeight / 2))
        let mask = (0..<covering.rows).map { r in
            String((0..<covering.cols).map { c -> Character in
                let cell = SheetCell(row: corner.row + r, col: corner.col + c)
                guard let index = grid.index(of: cell), grid.beads[index] else { return BeadPart.maskBlank }
                let center = calibration.center(of: cell)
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
            guard let grid = survey(work: work, area: area, calibration: calibration, partial: true), grid.solid > 0 else { continue }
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
        /// 最暗的那个通道
        var ink: Float { min(r, g, b) }
        func distance(_ other: Pixel) -> Float {
            ((r - other.r) * (r - other.r) + (g - other.g) * (g - other.g) + (b - other.b) * (b - other.b)).squareRoot()
        }
        static let table: [Pixel] = (0..<QuantizedRGB.count).map {
            let c = QuantizedRGB.center(of: $0)
            return Pixel(r: Float(c.r), g: Float(c.g), b: Float(c.b))
        }
        static let inks: [Float] = table.map(\.ink)
    }

    private struct Cell {
        var color = Pixel(r: 0, g: 0, b: 0)
        /// 左、右、上、下四条边上的线有多亮
        var edges: [Float] = []
        /// 同上，只看最暗的那个颜色通道：红色格线不算暗，绿和蓝却很低
        var inks: [Float] = []
        /// 中间那块像素（量化索引），从暗到亮排好
        var inner: [UInt16] = []

        /// 几条边比格子本身暗
        var framed: Int { edges.filter { color.sum / 3 - $0 > 18 }.count }
        /// 里面有没有印字：最暗的那几个像素比格子本身暗得多
        var hasText: Bool { !inner.isEmpty && Pixel.table[Int(inner[inner.count / 25])].sum < color.sum * 0.77 }
    }

    /// 从图上读一片格子，每格有没有豆子。`area` 里装得下的整格才读。
    /// - Parameters:
    ///   - partial: 被 `area` 的边切掉一点、中心还在里面的格子也读
    ///   - seeksDrift: 有的零件整体错开了小半格，找出来按它自己的位置读。画手一排一排贴上去，
    ///     格子大小一样，起点常常没对齐
    private static func survey(work: PartsWorkImage, area: CGRect, calibration: PartsGridCalibration,
                               partial: Bool = false, seeksDrift: Bool = false) -> PartsSheetCells? {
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
        let table = Pixel.table, inks = Pixel.inks
        let reach = max(1, Int((px * 0.1).rounded()))

        func pixel(_ x: Int, _ y: Int) -> Pixel {
            table[Int(bitmap.quantized[min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)])]
        }
        func percentile75(_ values: [Float]) -> Float {
            values.isEmpty ? 0 : values.sorted()[(values.count - 1) * 3 / 4]
        }

        /// 读一格。`drift` = 这一格实际错开了多少
        func read(_ r: Int, _ c: Int, _ drift: PartsSheetCells.Drift = .init()) -> Cell {
            let x = ox + (Double(c) + drift.x) * px, y = oy + (Double(r) + drift.y) * py
            var inner: [UInt16] = []
            for yy in Int(y + 0.2 * py)..<max(Int(y + 0.8 * py), Int(y + 0.2 * py) + 1) {
                for xx in Int(x + 0.2 * px)..<max(Int(x + 0.8 * px), Int(x + 0.2 * px) + 1)
                where xx >= 0 && yy >= 0 && xx < w && yy < h {
                    inner.append(UInt16(bitmap.quantized[yy * w + xx]))
                }
            }
            inner.sort { table[Int($0)].sum < table[Int($1)].sum }
            var cell = Cell()
            cell.inner = inner
            // 亮的那一半取中位：色号字是黑的，占不到一半
            let bright = inner[(inner.count / 2)...].map { table[Int($0)] }
            if !bright.isEmpty {
                let mid = bright.count / 2
                cell.color = Pixel(r: bright.map(\.r).sorted()[mid], g: bright.map(\.g).sorted()[mid],
                                   b: bright.map(\.b).sorted()[mid])
            }
            let alongX = Int(x + 0.25 * px)..<max(Int(x + 0.75 * px), Int(x + 0.25 * px) + 1)
            let alongY = Int(y + 0.25 * py)..<max(Int(y + 0.75 * py), Int(y + 0.25 * py) + 1)
            /// 一条边：沿着它每走一步，在线的附近找最暗的那一点
            func edge(_ at: Double, along: Range<Int>, _ sample: (_ across: Int, _ along: Int) -> Pixel) {
                let near = (Int(at) - reach)...(Int(at) + reach)
                let line = along.map { step in near.map { sample($0, step) } }
                cell.edges.append(percentile75(line.map { $0.map { $0.sum / 3 }.min()! }))
                cell.inks.append(percentile75(line.map { $0.map(\.ink).min()! }))
            }
            edge(x, along: alongY) { pixel($0, $1) }
            edge(x + px, along: alongY) { pixel($0, $1) }
            edge(y, along: alongX) { pixel($1, $0) }
            edge(y + py, along: alongX) { pixel($1, $0) }
            return cell
        }
        var cells: [Cell] = []
        cells.reserveCapacity(rows * cols)
        for r in 0..<rows { for c in 0..<cols { cells.append(read(r, c)) } }

        /// 有没有横竖两条线从这一格里穿过去，不管在格子的什么位置。零件里的格子都有，网格错开多少都看得出来；
        /// 水印、插画没有。
        func isCrossed(_ r: Int, _ c: Int) -> Bool {
            let x0 = max(3, Int(ox + Double(c) * px)), x1 = min(w - 3, Int(ox + Double(c + 1) * px))
            let y0 = max(3, Int(oy + Double(r) * py)), y1 = min(h - 3, Int(oy + Double(r + 1) * py))
            guard x0 < x1, y0 < y1 else { return false }
            /// 这一列（行）从头到尾六成以上比两边都暗。隔一个像素看一次就够
            func isLine(_ start: Int, _ count: Int, _ stride: Int, _ side: Int) -> Bool {
                var dark = 0
                for k in Swift.stride(from: 0, to: count, by: 2) {
                    let i = start + k * stride
                    if min(inks[Int(bitmap.quantized[i - side])], inks[Int(bitmap.quantized[i + side])]) - inks[Int(bitmap.quantized[i])] > 14 { dark += 1 }
                }
                return dark * 10 > count * 3
            }
            return (x0..<x1).contains { isLine(y0 * w + $0, y1 - y0, w, 3) }
                && (y0..<y1).contains { isLine($0 * w + x0, x1 - x0, 1, 3 * w) }
        }
        /// 这一片的格线跟现在的网格差多少
        func measure(rows r: ClosedRange<Int>, cols c: ClosedRange<Int>) -> PartsSheetCells.Drift? {
            let x0 = max(0, Int(ox + Double(c.lowerBound) * px)), x1 = min(w, Int(ox + Double(c.upperBound + 1) * px))
            let y0 = max(0, Int(oy + Double(r.lowerBound) * py)), y1 = min(h, Int(oy + Double(r.upperBound + 1) * py))
            guard x1 - x0 > 12, y1 - y0 > 12 else { return nil }
            let across = spectrum(lines(bitmap.quantized, from: y0 * w + x0, length: x1 - x0, depth: y1 - y0, step: 1, stride: w))(px)
            let down = spectrum(lines(bitmap.quantized, from: y0 * w + x0, length: y1 - y0, depth: x1 - x0, step: w, stride: 1))(py)
            func off(_ line: Double, _ origin: Double, _ pitch: Double) -> Double {
                let d = (line - origin) / pitch
                return d - d.rounded()
            }
            return .init(x: off(Double(x0) + across.phase, ox, px), y: off(Double(y0) + down.phase, oy, py))
        }
        var drifts = [PartsSheetCells.Drift()], drift = [UInt8](repeating: 0, count: cells.count)
        if seeksDrift {
            let islands = islands(cells.indices.map { isCrossed($0 / cols, $0 % cols) }, cols: cols), taken = Set(islands.joined())
            // 先看大的：小块自己量不准，要看旁边的大块错开了多少
            for island in islands.sorted(by: { $0.count > $1.count }) where drifts.count < 250 {
                let r = island.map { $0 / cols }, c = island.map { $0 % cols }
                // 错开之后边上可能还有一格，白豆子也可能没算进来，四周多带两格
                let rs = max(0, r.min()! - 2)...min(rows - 1, r.max()! + 2), cs = max(0, c.min()! - 2)...min(cols - 1, c.max()! + 2)
                let around = rs.flatMap { r in cs.map { r * cols + $0 } }, members = Set(island)
                let area = around.filter { members.contains($0) || (drift[$0] == 0 && !taken.contains($0)) }
                // 四边都有线的格子有几个。真错开了的话，挪过去会多出一大截；没多就是量错了，照旧
                let before = area.filter { cells[$0].framed == 4 }.count
                var best: (cells: [Cell], framed: Int, drift: UInt8, isNew: PartsSheetCells.Drift?)?
                func attempt(_ off: PartsSheetCells.Drift, _ index: UInt8, isNew: Bool, atLeast: Int) {
                    let moved = area.map { read($0 / cols, $0 % cols, off) }, framed = moved.filter { $0.framed == 4 }.count
                    if framed >= atLeast, framed > best?.framed ?? 0 { best = (moved, framed, index, isNew ? off : nil) }
                }
                if island.count < 30 {
                    for index in Set(around.map { drift[$0] }) where index != 0 {
                        attempt(drifts[Int(index)], index, isNew: false, atLeast: before + 1)
                    }
                }
                if let measured = measure(rows: rs, cols: cs) {
                    // 量的时候总有一点误差，差得很少的就是同一张网格
                    let known = drifts.firstIndex { $0.distance(to: measured) < 0.06 }
                    if known != 0 {
                        attempt(known.map { drifts[$0] } ?? measured, UInt8(known ?? drifts.count), isNew: known == nil,
                                atLeast: Int(Double(before) * 1.1) + 3)
                    }
                }
                guard let best else { continue }
                for (i, cell) in zip(area, best.cells) {
                    cells[i] = cell
                    drift[i] = best.drift
                }
                if let new = best.isNew { drifts.append(new) }
            }
        }
        let judged = judge(cells, cols: cols)
        return PartsSheetCells(
            calibration: calibration, first: SheetCell(row: Int(r0), col: Int(c0)), rows: rows, cols: cols,
            beads: judged.beads, maybe: judged.maybe, drifts: drifts, drift: drift,
            solid: zip(cells, judged.inked).filter { $0.framed == 4 || $1 }.count,
            framed: cells.filter { $0.framed == 4 }.count
        )
    }

    /// 连在一起的格子算一片。一两格的不算：太小，量不出格线
    private static func islands(_ inside: [Bool], cols: Int) -> [[Int]] {
        var left = inside, found: [[Int]] = []
        for start in left.indices where left[start] {
            left[start] = false
            var island = [start], reached = [start]
            while let i = reached.popLast() {
                for n in [i - cols, i + cols, i % cols > 0 ? i - 1 : -1, i % cols < cols - 1 ? i + 1 : -1]
                where left.indices.contains(n) && left[n] {
                    left[n] = false
                    island.append(n)
                    reached.append(n)
                }
            }
            if island.count > 2 { found.append(island) }
        }
        return found
    }

    /// - Returns: `beads` = 是不是豆子；`maybe` = 拿不准的；`inked` = 颜色跟底色不同，不管四边有没有线
    private static func judge(_ cells: [Cell], cols: Int) -> (beads: [Bool], maybe: [Bool], inked: [Bool]) {
        guard let papers = papers(of: cells, cols: cols) else {
            let none = cells.map { _ in false }
            return (none, none, none)
        }
        let paper = papers.common
        /// 除了变暗，颜色还差多少。阴影和灰色水印只是把底色压暗，差得很小
        func shade(_ i: Int) -> (scale: Float, off: Float) {
            let c = cells[i].color, p = papers.near[i]
            let k = (c.r * p.r + c.g * p.g + c.b * p.b) / (p.r * p.r + p.g * p.g + p.b * p.b)
            return (k, c.distance(Pixel(r: p.r * k, g: p.g * k, b: p.b * k)))
        }
        /// 里面还露着底色：是盖在底色上的水印，不是豆子
        func showsPaper(_ i: Int) -> Bool {
            let inner = cells[i].inner
            return inner.filter { Pixel.table[Int($0)].distance(papers.near[i]) < 16 }.count * 5 > inner.count
        }
        // 深色底的图纸上「黑线」「压暗」都无从谈起，只看颜色
        guard paper.sum > 270 else {
            let beads = cells.indices.map { cells[$0].color.distance(papers.near[$0]) > 40 && !showsPaper($0) }
            return (beads, cells.map { _ in false }, beads)
        }

        let black = cells.map { cell in
            cell.inner.prefix { Pixel.table[Int($0)].sum < 0.3 * paper.sum }.count * 2 > cell.inner.count
        }
        let shades = cells.indices.map(shade)
        let inked = cells.indices.map { i in
            black[i] || ((shades[i].scale > 1.07 || shades[i].off > 14) && !showsPaper(i))
        }
        // 不印色号的话，「没有字」就说明不了那一格是镂空。任意色常常不印，所以有一成印了就算
        let boxed = cells.indices.filter { !black[$0] && cells[$0].framed == 4 }
        let printsCodes = boxed.filter { cells[$0].hasText }.count * 10 >= boxed.count
        // 格线多深，看肯定是豆子的那些。深色豆子的边本来就暗，分不出线，不看它们
        let sure = boxed.filter { inked[$0] }
        let light = sure.filter { cells[$0].color.ink > paper.ink * 0.6 }
        let lines = (light.count * 20 > sure.count ? light : sure).flatMap { cells[$0].inks }.sorted()
        // 八成的格线都比它深
        let level = lines.isEmpty ? paper.ink * 0.5 : min(lines[lines.count * 4 / 5], paper.ink * 0.75)

        /// 颜色跟底色一样的格子是不是豆子。`slack` = 线可以比这张图的格线淡多少
        func isPaleBead(_ i: Int, slack: Float) -> Bool {
            cells[i].inks.allSatisfy { $0 < level + (paper.ink - level) * slack }
                && (!printsCodes || cells[i].hasText || shades[i].off > 8)
        }
        var beads = cells.indices.map { i in
            black[i] || (inked[i] ? cells[i].framed >= 3 : isPaleBead(i, slack: 0.35))
        }
        var maybe = cells.indices.map { i in
            !beads[i] && (inked[i] ? cells[i].framed == 2 : isPaleBead(i, slack: 0.6))
        }
        // 拿不准的，挨着认定的豆子就算
        var reached = beads.indices.filter { beads[$0] }
        while let i = reached.popLast() {
            for n in [i - cols, i + cols, i % cols > 0 ? i - 1 : -1, i % cols < cols - 1 ? i + 1 : -1]
            where maybe.indices.contains(n) && maybe[n] {
                maybe[n] = false
                beads[n] = true
                reached.append(n)
            }
        }
        return (beads, maybe, inked)
    }

    /// 底色：四周没有格线的格子里最常见的颜色。不能直接取全区最常见的，零件密的时候那是豆子。
    /// - Returns: `common` = 整个区的；`near` = 每一格附近的。底常常是渐变的，或者垫着插画
    private static func papers(of cells: [Cell], cols: Int) -> (common: Pixel, near: [Pixel])? {
        func mostCommon(_ counts: [UInt32: Int]) -> Pixel? {
            counts.max { ($0.value, $1.key) < ($1.value, $0.key) }.map {
                Pixel(r: Float($0.key >> 16 & 255), g: Float($0.key >> 8 & 255), b: Float($0.key & 255))
            }
        }
        func key(_ c: Pixel) -> UInt32 { UInt32(c.r) << 16 | UInt32(c.g) << 8 | UInt32(c.b) }
        let open = cells.indices.filter { cells[$0].framed <= 1 }
        var all: [UInt32: Int] = [:]
        for i in open.isEmpty ? Array(cells.indices) : open { all[key(cells[i].color), default: 0] += 1 }
        guard let common = mostCommon(all) else { return nil }

        // 每 10 格一块，连同周围一圈一起数。黑豆子连成片时也没有格线，跟整个区的底色差太多的不数
        let side = 10, across = (cols - 1) / side + 1, down = (cells.count / cols - 1) / side + 1
        var tiles = [[UInt32: Int]](repeating: [:], count: across * down)
        for i in open where cells[i].color.distance(common) < 60 {
            tiles[i / cols / side * across + i % cols / side][key(cells[i].color), default: 0] += 1
        }
        let nearby = tiles.indices.map { tile -> Pixel in
            var counts: [UInt32: Int] = [:]
            for r in max(0, tile / across - 1)...min(down - 1, tile / across + 1) {
                for c in max(0, tile % across - 1)...min(across - 1, tile % across + 1) {
                    counts.merge(tiles[r * across + c], uniquingKeysWith: +)
                }
            }
            return counts.values.reduce(0, +) < 12 ? common : mostCommon(counts) ?? common
        }
        return (common, cells.indices.map { nearby[$0 / cols / side * across + $0 % cols / side] })
    }
}
