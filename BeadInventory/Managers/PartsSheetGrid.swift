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
//  区里也有整排错开小半格的零件：格子一样大，起点不一样。先按区的网格读一遍，再看每一片格子的格线
//  差了多少，错开的按它自己的位置重读。
//
//  ## 一格算不算豆子
//
//  - 颜色跟附近的底色明显不同，四条边里至少三条有格线；
//  - 深色的格子跟格线颜色差不多时，线压在上面看不出来，只看颜色：黑线图纸上的黑豆子，灰线图纸上的棕色、墨绿；
//  - 颜色跟底色一样，但四边都有线、里面印着色号字（白纸上的白豆子）。图纸不印色号的，四边有线就算。
//
//  **格线不一定比豆子暗。** 深灰线压在蓝豆子上，亮度一样，只是颜色不同；压在藏青豆子上反而更浅。只认暗线的话，
//  这些颜色会整片消失。所以深色格子认的是「夹在两格中间、跟两边都不一样的一条」。浅色格子上的线一定显得暗，
//  还是只认暗的，不然插画和水印的边会被当成线。
//
//  **空白处也可能印满格线。** 这种图纸上「有线」说明不了是豆子，得颜色不同，或者线比空白处的深；
//  两边的线差不多深，就看里面有没有印字。怎么发现的见 `papers`，怎么判见 `judge`。
//
//  每个画手的图纸都不一样，**不要拿一张图去调死数值**：格线有黑的、灰的，每五格还常画一条红的；
//  底色有渐变的、垫着插画的。所以底色跟附近比，格线多深由这张图自己来定。
//
//  - 底色变暗不算「颜色不同」：阴影和灰色水印只是把底色压暗。灰豆子的颜色也是这样，
//    靠一格里颜色是平的、格子之间有线分开；
//  - 彩色水印会让底色变色，但那一格里还露着底色，豆子格里没有；
//  - 单格的镂空四边也有线，靠里面没有字、颜色跟底色一模一样认出来。
//
//  剩下拿不准的有两种：颜色不同但只有两条边有线；颜色跟底色一样，线又偏淡。
//  挨着认定的豆子才算，不挨着的记在 `PartsSheetCells.maybe` 里。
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
    /// 有的零件没压在这张网格上，整体错开了一点。记的是错开几格，比如 0.4。第 0 个是没错开的
    fileprivate let drifts: [Drift]
    /// 每一格是按哪个位置读的，`drifts` 的下标
    fileprivate let drift: [UInt8]
    /// 有豆子或者四边有线的格子有几个，其中四边都有线的有几个。格线压准了，两个数差不多
    fileprivate let solid: Int
    fileprivate let framed: Int
    /// 用户在清单里擦掉、删掉的格子。图上看着还是像有豆子，合并时不能当成漏认的又补回来
    var removed: Set<SheetCell> = []

    func cell(_ i: Int) -> SheetCell { SheetCell(row: first.row + i / cols, col: first.col + i % cols) }

    /// 网格上这一格在不在读过的范围里，在的话排第几
    func index(of cell: SheetCell) -> Int? {
        let r = cell.row - first.row, c = cell.col - first.col
        return r >= 0 && c >= 0 && r < rows && c < cols ? r * cols + c : nil
    }

    /// 这一格是按哪张网格读的
    func grid(at cell: SheetCell) -> PartsGridCalibration { grid(index(of: cell).map { drift[$0] } ?? 0) }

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

    /// 像是有豆子的格子，拿不准的也算。用户框了这一片，说明这里就是有东西
    func looksFilled(_ cell: SheetCell) -> Bool {
        index(of: cell).map { beads[$0] || maybe[$0] } ?? false
    }

    /// 像是有豆子、多半是漏认的
    func looksMissed(_ cell: SheetCell) -> Bool { looksFilled(cell) && !removed.contains(cell) }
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
    /// （初值偏了就再也找不回来），而是把所有可能的格距扫一遍，找跟图上的线最合拍的，再看是不是只量到了半格。
    /// - Parameter picked: 用户自己框出来的一格有多宽（归一化）。给了就听他的，只在这个大小附近收准：
    ///   手框的总会差一两个像素，铺过一百格就偏出去好几格
    static func fit(work: PartsWorkImage, rect: CGRect, picked: CGFloat? = nil) -> PartsGridCalibration? {
        guard let bitmap = PartsBitmap.make(from: work, roi: rect, maxPixels: 6_000_000) else { return nil }
        let w = bitmap.width, h = bitmap.height
        guard min(w, h) >= 24 else { return nil }
        let perX = Double(w) / Double(bitmap.roi.width), perY = Double(h) / Double(bitmap.roi.height)
        func lattice(_ pitch: Double, _ spectra: (x: Spectrum, y: Spectrum)) -> Lattice {
            Lattice(pitch: pitch, x: spectra.x.at(pitch), y: spectra.y.at(pitch))
        }
        func strongest(_ tried: [Lattice]) -> Lattice? { tried.max { $0.score < $1.score } }
        // 铺过的格子越多，格距差一点就越不合拍，所以越小的格距步子要越细。
        // 一格不会只有 4 像素，但真格距的一半可能有这么小，也得扫到
        let shortest = 3.8, longest = Double(min(w, h)) / 3, fineness = 0.3 / Double(max(w, h))
        /// 大概多大，和可能差几成
        let rough: Double, reach: Double
        if let picked {
            (rough, reach) = (Double(picked) * perX, 0.1)
            guard rough >= shortest else { return nil }
        } else {
            var pitches = [shortest]
            while let last = pitches.last, last < longest { pitches.append(last + last * last * fineness) }
            let whole = spectra(bitmap, depth: max(w, h), pieces: 4)
            guard let found = strongest(pitches.map { lattice($0, whole) }) else { return nil }
            (rough, reach) = (found.pitch, 0.03)
        }

        // 一个区里常有几排零件错开小半格，整片一起看，格距会被带偏一点去迁就它们，铺过一百格就差出去了。
        // 所以在它附近一条一条地看：一条里多半只有一排。
        let strips = spectra(bitmap, depth: Int(rough * 12), pieces: 4), step = rough * rough * fineness
        guard let near = strongest(stride(from: rough * (1 - reach), through: rough * (1 + reach), by: step).map({ lattice($0, strips) })),
              let fine = strongest((-20...20).map { lattice(near.pitch + step * Double($0) / 20, strips) }) else { return nil }

        // 最合拍的可能是真格距的一半、三分之一：格子正中间印着字；或者几排零件左右错开将近半格，
        // 一排的线正好插在另一排的格子中间；或者线又细又清楚，几分之一格也一样合拍。
        // 所以再看它的几倍，也合拍就换成大的，换到没有为止。要切成小块看，才不会互相抵消。
        // 真的倍数至少有六成合拍，假的不到四成半。五倍例外：每五格常有一条粗线，假的也能有六成
        var best = fine, tiles = strips
        while true {
            tiles = spectra(bitmap, depth: Int(best.pitch * 12), pieces: nil)
            best = lattice(best.pitch, tiles)
            guard picked == nil, let bigger = [(2.0, 0.5), (3.0, 0.5), (5.0, 0.75)].map({ (lattice(best.pitch * $0, tiles), $1) })
                .last(where: { $0.pitch < longest && $0.share(of: best) > $1 })?.0 else { break }
            best = bigger
        }
        // 横着或竖着凑不成规律，就是没圈到格子。有格子的至少有两成半，插画、水印那些地方多半不到一成半
        guard min(best.x.strength, best.y.strength) > 0.2 else { return nil }

        // 最后在整片上收准。上面是一段一段看的，差万分之几看不出来，铺过三百格两头就偏出一两成，白豆子会漏。
        // 每一小块的格线各落在哪，格距对了，多数小块能连成同一张网格；错开的那几排连不上，不受它们影响。
        let width = best.pitch, finest = 0.04 * width / Double(max(w, h))
        best = stride(from: -0.004, through: 0.004, by: finest).map { lattice(width * (1 + $0), tiles) }
            .max { $0.x.joined + $0.y.joined < $1.x.joined + $1.y.joined } ?? best

        return PartsGridCalibration(
            cellWidth: best.pitch / perX, cellHeight: best.pitch / perY,
            originX: Double(bitmap.roi.minX) + best.x.phase / perX,
            originY: Double(bitmap.roi.minY) + best.y.phase / perY
        )
    }

    /// 横竖两个方向的格线。一条一条地看，每条 `depth` 宽，各看各的，再把合拍的程度加起来。
    /// - Parameter pieces: 每条顺着再切成几段。太短量不准，区小的时候少切几段。nil = 切成正方形的小块
    private static func spectra(_ bitmap: PartsBitmap, depth: Int, pieces: Int?) -> (x: Spectrum, y: Spectrum) {
        func cut(_ length: Int, into count: Int) -> [Range<Int>] {
            (0..<max(1, count)).map { length * $0 / max(1, count)..<length * ($0 + 1) / max(1, count) }
        }
        let w = bitmap.width, h = bitmap.height
        func along(_ length: Int) -> [Range<Int>] { cut(length, into: pieces.map { min($0, length / 500) } ?? length / depth) }
        return (
            Spectrum(cut(h, into: h / depth).flatMap { y in along(w).map { verticalLines(bitmap, x: $0, y: y) } }),
            Spectrum(cut(w, into: w / depth).flatMap { x in along(h).map { horizontalLines(bitmap, x: x, y: $0) } })
        )
    }

    /// 一段位置上各有多少格线
    private struct Lines {
        /// 从图上第几个像素起
        var start: Int
        var values: [Double]
    }

    private static func verticalLines(_ bitmap: PartsBitmap, x: Range<Int>, y: Range<Int>) -> Lines {
        lines(bitmap.quantized, at: x, of: bitmap.width, step: 1, along: y, stride: bitmap.width)
    }

    private static func horizontalLines(_ bitmap: PartsBitmap, x: Range<Int>, y: Range<Int>) -> Lines {
        lines(bitmap.quantized, at: y, of: bitmap.height, step: bitmap.width, along: x, stride: 1)
    }

    /// 每一列（或每一行）上有多少格线。
    ///
    /// 只看「比两边都暗的细线」：阴影是渐变，色块的边只有一侧暗，都不算。
    /// 色号字一格印一个，竖笔画跟格线一样有规律，但笔画短、格线长，所以连得越长，一个像素算得越重。
    /// - Parameters:
    ///   - columns: 看哪几列，整张图有 `size` 列；`step` = 往右一列，下标加多少
    ///   - rows: 每一列从哪看到哪；`stride` = 往下一个像素，下标加多少
    private static func lines(_ pixels: [Int32], at columns: Range<Int>, of size: Int, step: Int,
                              along rows: Range<Int>, stride: Int) -> Lines {
        let reach = 3
        // 竖线跟横线交叉的地方两边也是暗的，断这么几个像素不算断
        let gap = 3
        // 连到这么长就肯定是线了，再长不再加重：一条边框线不能压过几百条格线
        let longest = 60
        var total = [Double](repeating: 0, count: columns.count)
        for column in columns where column >= reach && column < size - reach {
            var run = 0, blank = 0, sum = 0.0
            func close() {
                if run > 0 { sum += Double(min(run, longest) * run) }
                run = 0
            }
            for row in rows {
                if Pixel.isLine(pixels, row * stride + column * step, reach * step) {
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
            total[column - columns.lowerBound] = sum
        }
        return Lines(start: columns.lowerBound, values: total)
    }

    private struct Lattice {
        var pitch: Double
        var x: Spectrum.Reading
        var y: Spectrum.Reading
        var score: Double { x.strength + y.strength }
        /// 有另一个格距的几成合拍。横竖两个方向都得合拍，按差的那个算
        func share(of other: Lattice) -> Double {
            min(x.strength / max(other.x.strength, 1e-9), y.strength / max(other.y.strength, 1e-9))
        }
    }

    private struct Spectrum {
        struct Reading {
            /// 每一段自己有多合拍，不管几段之间对不对得齐
            var strength = 0.0
            /// 能连成同一张网格的几段占几成
            var joined = 0.0
            /// 第一条线在哪（像素中心）
            var phase = 0.0
        }

        private let stretches: [(lines: Lines, mean: Double)]
        private let total: Double

        init(_ stretches: [Lines]) {
            self.stretches = stretches.map { ($0, $0.values.reduce(0, +) / Double(max(1, $0.values.count))) }
            total = stretches.reduce(0) { $0 + $1.values.reduce(0, +) }
        }

        func at(_ pitch: Double) -> Reading {
            guard total > 0 else { return Reading() }
            // 每往后一个像素，角度多转一份，乘一次就行，比每个像素都算一遍正弦余弦快得多
            let turn = 2 * Double.pi / pitch, c = cos(turn), s = sin(turn)
            let sums = stretches.map { stretch -> SIMD2<Double> in
                var x = cos(turn * Double(stretch.lines.start)), y = sin(turn * Double(stretch.lines.start)), re = 0.0, im = 0.0
                for value in stretch.lines.values {
                    re += (value - stretch.mean) * x
                    im += (value - stretch.mean) * y
                    (x, y) = (x * c - y * s, x * s + y * c)
                }
                return SIMD2(re, im)
            }
            func size(_ v: SIMD2<Double>) -> Double { (v * v).sum().squareRoot() }
            // 格线在哪，按多数段的来：一格分成 24 个位置，先找落在哪附近的最多，再把离它不到八分之一格的加在一起算
            let lead = (0..<24).map { k -> (at: SIMD2<Double>, votes: Double) in
                let at = SIMD2(cos(Double(k) * .pi / 12), sin(Double(k) * .pi / 12))
                return (at, sums.reduce(0) { $0 + max(0, ($1 * at).sum()) })
            }.max { $0.votes < $1.votes }!.at
            let joined = sums.filter { ($0 * lead).sum() > 0.7 * size($0) }.reduce(.zero, +)
            var phase = atan2(joined.y, joined.x) / (2 * Double.pi) * pitch
            if phase < 0 { phase += pitch }
            return Reading(strength: sums.map(size).reduce(0, +) / total, joined: size(joined) / total, phase: phase + 0.5)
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

    /// 逐格看一个区。圈的时候难免切到边上的零件，所以往外多看 40 格。
    static func survey(work: PartsWorkImage, block: PartsGridBlock, within limit: CGRect) -> PartsSheetCells? {
        guard let calibration = block.calibration, calibration.isUsable else { return nil }
        let margin = 40.0
        let area = block.rect.insetBy(dx: -calibration.cellWidth * margin, dy: -calibration.cellHeight * margin)
            .intersection(limit.union(block.rect))
        return survey(work: work, area: area, zone: block.rect, calibration: calibration, seeksDrift: true)
    }

    /// 把一个区切成零件。零件大半在这个区里就整个算进来。
    static func extract(work: PartsWorkImage, block: PartsGridBlock, within limit: CGRect, page: Int) -> Extraction {
        guard let grid = survey(work: work, block: block, within: limit) else { return Extraction() }

        let (pieces, label) = pieces(of: grid.beads, cols: grid.cols, drift: grid.drift, drifts: grid.drifts)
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

    /// 回「分区对齐」改过区之后，这一张图纸上该有哪些零件。
    ///
    /// - 区只是拉大拉小、格子没动：清单里的零件原样留着，合并、拆分、判好的颜色都还对得上，只添上新圈进来的；
    /// - 格子动过的区：整个用新切的。`cut` 里还是同一个 id 的，是形状没变的零件，留清单里那份。
    ///
    /// - Parameters:
    ///   - cut: 按现在的区切出来的
    ///   - current: 清单里现在的
    ///   - listed: 进过清单的。现在不在清单里，就是用户删掉、合并掉的
    static func recut(_ cut: [BeadPart], over current: [BeadPart], listed: Set<UUID>,
                      from before: [PartsGridBlock], to after: [PartsGridBlock]) -> [BeadPart] {
        let cutIds = Set(cut.map(\.id))
        let kept = current.filter { part in
            if cutIds.contains(part.id) { return true }
            let now = after.first { $0.contains(part) }
            // 区外面用户自己补的框不归这一屏管，留着
            guard let old = before.first(where: { $0.contains(part) }) else { return now == nil }
            return now?.id == old.id && now?.calibration == old.calibration
        }
        let keptIds = Set(kept.map(\.id)), dropped = current.filter { !keptIds.contains($0.id) }
        return kept + cut.filter { part in
            guard !keptIds.contains(part.id), !kept.contains(where: { $0.sharesBeads(with: part) }) else { return false }
            // 用户删掉的不让它回来。清单被删空了还回来切，就是想重新要这些零件，不拦。
            // 合并进别的零件的不算删掉：合出来的那个这次没留下，它得回来，不然豆子就少了
            return !listed.contains(part.id) || current.isEmpty || dropped.contains { $0.sharesBeads(with: part) }
        }
    }

    /// 给只有框的零件定格子：按给的网格，框里的豆子都算它的，已经属于别的零件的除外。
    /// 在清单里按格子改的不走这里，见 `PartsCellEdit`。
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

    /// 连在一起的豆子算一块，上下左右连通。错开的量差到四分之一格的不算连着：那是挨得近的两个零件
    /// - Returns: `label` = 每一格属于第几块，不是豆子的是 -1
    private static func pieces(of beads: [Bool], cols: Int, drift: [UInt8], drifts: [PartsSheetCells.Drift]) -> (pieces: [[Int]], label: [Int]) {
        var label = [Int](repeating: -1, count: beads.count), pieces: [[Int]] = []
        for start in beads.indices where beads[start] && label[start] < 0 {
            var cells: [Int] = [], stack = [start]
            label[start] = pieces.count
            while let i = stack.popLast() {
                cells.append(i)
                for n in [i - cols, i + cols, i % cols > 0 ? i - 1 : -1, i % cols < cols - 1 ? i + 1 : -1]
                where beads.indices.contains(n) && beads[n] && label[n] < 0
                    && (drift[n] == drift[i] || drifts[Int(drift[n])].distance(to: drifts[Int(drift[i])]) < 0.25) {
                    label[n] = pieces.count
                    stack.append(n)
                }
            }
            pieces.append(cells)
        }
        return (pieces, label)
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
        /// 离「从 a 渐变到 b」有多远。两块颜色交界的地方是糊的，糊出来的颜色都在这条渐变上，不算线
        func distance(from a: Pixel, to b: Pixel) -> Float {
            let whole = SIMD3(b.r - a.r, b.g - a.g, b.b - a.b), here = SIMD3(r - a.r, g - a.g, self.b - a.b)
            let off = here - whole * min(1, max(0, (here * whole).sum() / max(1, (whole * whole).sum())))
            return (off * off).sum().squareRoot()
        }
        /// 三个通道各取中位
        static func median(_ pixels: [Pixel]) -> Pixel {
            let mid = pixels.count / 2
            return Pixel(r: pixels.map(\.r).sorted()[mid], g: pixels.map(\.g).sorted()[mid], b: pixels.map(\.b).sorted()[mid])
        }
        static let table: [Pixel] = (0..<QuantizedRGB.count).map {
            let c = QuantizedRGB.center(of: $0)
            return Pixel(r: Float(c.r), g: Float(c.g), b: Float(c.b))
        }
        static let channels: [SIMD4<Float>] = table.map { SIMD4($0.r, $0.g, $0.b, 0) }

        /// 这个像素在不在一条线上：往两边各走 `side`，都比它亮。
        /// 三个颜色通道里看掉得最多的那个：灰线压在绿豆子上、黑线压在深蓝豆子上，别的通道几乎不变。
        static func isLine(_ pixels: [Int32], _ i: Int, _ side: Int) -> Bool {
            let here = channels[Int(pixels[i])], a = channels[Int(pixels[i - side])], b = channels[Int(pixels[i + side])]
            return (pointwiseMin(a, b) - here).max() > 14
        }
    }

    private struct Cell {
        var color = Pixel(r: 0, g: 0, b: 0)
        /// 左、右、上、下四条边上的线是什么颜色
        var edges: [Pixel] = []
        /// 同上，只看最暗的那个颜色通道：红色格线不算暗，绿和蓝却很低
        var inks: [Float] = []
        /// 四条边上夹在两格中间、颜色跟两边都不一样的那条线，没有就是 nil。只有深色格子才看，浅色的整个是空的
        var lines: [Pixel?] = []
        /// 中间那块像素（量化索引），从暗到亮排好
        var inner: [UInt16] = []

        /// 有一条线从格子中间直穿过去：画手圈零件的方框线。印的字不会从这头通到那头
        var hasStroke = false

        /// 线比格子暗这么多才看得出来（三个通道加起来）
        static let visible: Float = 54
        /// 几条边上有线：比格子本身暗；深色格子上的，跟两边都不一样也算
        var framed: Int {
            edges.indices.filter { color.sum - edges[$0].sum > Self.visible || (!lines.isEmpty && lines[$0] != nil) }.count
        }
        /// 里面有没有印深色的字：最暗的那几个像素比格子本身暗得多
        var hasDarkText: Bool { !inner.isEmpty && Pixel.table[Int(inner[inner.count / 25])].sum < color.sum * 0.77 }
        /// 里面有没有印浅色的字
        var hasLightText: Bool { !inner.isEmpty && Pixel.table[Int(inner[inner.count * 24 / 25])].sum > color.sum + 60 }
    }

    /// 从图上读一片格子，每格有没有豆子。`area` 里装得下的整格才读。
    /// - Parameters:
    ///   - zone: 用户圈的区，`area` 往外多看了几十格。空白处有没有印格线，只看区的边上：再往外可能是标题，
    ///     是另一种底色。不传就把整个 `area` 当成区
    ///   - partial: 被 `area` 的边切掉一点、中心还在里面的格子也读
    ///   - seeksDrift: 有的零件整体错开了小半格，找出来按它自己的位置读。画手一排一排贴上去，
    ///     格子大小一样，起点常常没对齐
    private static func survey(work: PartsWorkImage, area: CGRect, zone: CGRect? = nil, calibration: PartsGridCalibration,
                               partial: Bool = false, seeksDrift: Bool = false) -> PartsSheetCells? {
        // 零件区缩小之后，区外的零件跟工作图可能一点不沾，`area` 是空的
        guard !area.isNull, !area.isEmpty, calibration.isUsable else { return nil }
        let cw = calibration.cellWidth, ch = calibration.cellHeight
        // 容一点误差：`area` 正好压在格线上时不能少读一行。
        // 错开的零件贴着边时，它最外面那一排按区的网格算有一截在外面，也先读进来，贴准之后再看
        let slack = partial || seeksDrift ? 0.5 : 0.01
        let c0 = ((Double(area.minX) - calibration.originX) / cw - slack).rounded(.up)
        let r0 = ((Double(area.minY) - calibration.originY) / ch - slack).rounded(.up)
        let cols = Int((Double(area.maxX) - calibration.originX) / cw + slack - c0)
        let rows = Int((Double(area.maxY) - calibration.originY) / ch + slack - r0)
        guard rows > 0, cols > 0, rows * cols < 400_000 else { return nil }
        let origin = CGPoint(x: calibration.originX + c0 * cw, y: calibration.originY + r0 * ch)
        // 图纸一格多半二三十像素，按原样读。缩一点点最糟：一像素宽的格线落在两个像素中间，淡掉一半，白豆子就漏了。
        // 一格超过 32 像素的才缩，再清楚只是更慢
        guard let bitmap = PartsBitmap.make(from: work, roi: area, maxPixels: max(200_000, min(24_000_000, rows * cols * 1024)))
        else { return nil }

        let w = bitmap.width, h = bitmap.height
        let px = cw / Double(bitmap.roi.width) * Double(w), py = ch / Double(bitmap.roi.height) * Double(h)
        guard px >= 6, py >= 6 else { return nil }
        let ox = (Double(origin.x) - Double(bitmap.roi.minX)) / Double(bitmap.roi.width) * Double(w)
        let oy = (Double(origin.y) - Double(bitmap.roi.minY)) / Double(bitmap.roi.height) * Double(h)
        let table = Pixel.table
        let reach = max(1, Int((px * 0.1).rounded()))

        func pixel(_ x: Int, _ y: Int) -> Pixel {
            table[Int(bitmap.quantized[min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)])]
        }
        func percentile75(_ values: [Float]) -> Float {
            values.isEmpty ? 0 : values.sorted()[(values.count - 1) * 3 / 4]
        }

        /// 比这还暗的格子，格线不一定比它暗。读过一遍才知道这张图的格线多深
        var dark: Float = 0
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
            if !inner.isEmpty {
                // 亮的那一半取中位：色号字是黑的，占不到一半，压着水印也不怕
                let mid = inner.count / 2
                cell.color = Pixel.median(inner[mid...].map { table[Int($0)] })
                // 深色格子上的字是浅的，会把颜色带亮，反过来取暗的那一半
                if cell.color.sum < dark, cell.hasLightText { cell.color = Pixel.median(inner[...mid].map { table[Int($0)] }) }
            }
            /// 从格子的一头到另一头，这一列（行）全都不是格子的颜色。得是同一条线：要么从头到尾一个颜色，要么都是彩色的。
            /// 不然白豆子上的字、水印、上下两条格线正好接起来，也像一条线
            func isStroke(_ across: Range<Int>, _ along: Range<Int>, _ sample: (_ across: Int, _ along: Int) -> Pixel) -> Bool {
                let base = cell.color, length = max(1, (base.r * base.r + base.g * base.g + base.b * base.b).squareRoot())
                return across.contains { a in
                    let line = along.map { sample(a, $0) }
                    guard line.allSatisfy({ $0.distance(base) > 40 }) else { return false }
                    let middle = Pixel.median(line)
                    return line.allSatisfy { $0.distance(middle) < 30 } || line.allSatisfy { p in
                        let k = (p.r * base.r + p.g * base.g + p.b * base.b) / (length * length)
                        return p.distance(Pixel(r: base.r * k, g: base.g * k, b: base.b * k)) > 25
                    }
                }
            }
            let middleX = Int(x + 0.3 * px)..<max(Int(x + 0.7 * px), Int(x + 0.3 * px) + 1)
            let middleY = Int(y + 0.3 * py)..<max(Int(y + 0.7 * py), Int(y + 0.3 * py) + 1)
            cell.hasStroke = isStroke(middleX, Int(y)..<Int(y + py) + 1) { pixel($0, $1) }
                || isStroke(middleY, Int(x)..<Int(x + px) + 1) { pixel($1, $0) }
            let alongX = Int(x + 0.25 * px)..<max(Int(x + 0.75 * px), Int(x + 0.25 * px) + 1)
            let alongY = Int(y + 0.25 * py)..<max(Int(y + 0.75 * py), Int(y + 0.25 * py) + 1)
            /// 一条边：沿着它每走一步，在线的附近找最暗的那一点。`beyond` = 线外面那一格从哪取颜色
            func edge(_ at: Double, beyond: Double, along: Range<Int>, _ sample: (_ across: Int, _ along: Int) -> Pixel) {
                let near = (Int(at) - reach)...(Int(at) + reach)
                let line = along.map { step in near.map { sample($0, step) } }
                let darkest = line.map { $0.min { $0.sum < $1.sum }! }.sorted { $0.sum < $1.sum }
                cell.edges.append(darkest[(darkest.count - 1) * 3 / 4])
                cell.inks.append(percentile75(line.map { $0.map(\.ink).min()! }))
                guard cell.color.sum < dark else { return }
                let other = Pixel.median(along.map { sample(Int(beyond), $0) })
                let odd = line.map { $0.map { (pixel: $0, off: $0.distance(from: cell.color, to: other)) }.max { $0.off < $1.off }! }
                    .sorted { $0.off < $1.off }[line.count / 4]
                cell.lines.append(odd.off > 18 ? odd.pixel : nil)
            }
            edge(x, beyond: x - px / 4, along: alongY) { pixel($0, $1) }
            edge(x + px, beyond: x + px * 5 / 4, along: alongY) { pixel($0, $1) }
            edge(y, beyond: y - py / 4, along: alongX) { pixel($1, $0) }
            edge(y + py, beyond: y + py * 5 / 4, along: alongX) { pixel($1, $0) }
            return cell
        }
        var cells: [Cell] = []
        cells.reserveCapacity(rows * cols)
        for r in 0..<rows { for c in 0..<cols { cells.append(read(r, c)) } }
        // 格线是什么颜色。图大的时候抽几千格看就够了
        dark = .infinity
        let drawn = stride(from: 0, to: cells.count, by: cells.count / 4000 + 1)
            .flatMap { read($0 / cols, $0 % cols).lines.compactMap { $0 } }
        let line = drawn.isEmpty ? nil : Pixel.median(drawn)
        // 细线印糊了会淡一半，所以得比线亮出两倍「看得出来」的量，才能只看明暗
        dark = line.map { $0.sum + 2 * Cell.visible } ?? 0
        for i in cells.indices where cells[i].color.sum < dark { cells[i] = read(i / cols, i % cols) }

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
                    if Pixel.isLine(bitmap.quantized, start + k * stride, side) { dark += 1 }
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
            let across = Spectrum([verticalLines(bitmap, x: x0..<x1, y: y0..<y1)]).at(px)
            let down = Spectrum([horizontalLines(bitmap, x: x0..<x1, y: y0..<y1)]).at(py)
            func off(_ line: Double, _ origin: Double, _ pitch: Double) -> Double {
                let d = (line - origin) / pitch
                return d - d.rounded()
            }
            return .init(x: off(across.phase, ox, px), y: off(down.phase, oy, py))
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
                // 四边都有线的格子有几个。真错开了的话，挪过去会变多；没变多就是量错了，照旧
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
                                atLeast: before + 1)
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
        /// 贴准以后整格都在图里。伸出去一截的不能要：判色时是把图上那一块平均切成格子，伸出去就全切歪了
        func fits(_ i: Int) -> Bool {
            let off = drifts[Int(drift[i])], x = ox + (Double(i % cols) + off.x) * px, y = oy + (Double(i / cols) + off.y) * py
            return partial || (min(x / px, y / py) > -0.1 && x + px < Double(w) + px * 0.1 && y + py < Double(h) + py * 0.1)
        }
        /// 圈的区往外放几格，里面有哪些格子，一行一行的。圈得比一格还窄，就一格都没有
        func inside(_ margin: Double) -> [[Int]] {
            let zone = (zone ?? area).insetBy(dx: -cw * margin, dy: -ch * margin)
            let zoneRows = (0..<rows).filter { (zone.minY...zone.maxY).contains(origin.y + (CGFloat($0) + 0.5) * CGFloat(ch)) }
            let zoneCols = (0..<cols).filter { (zone.minX...zone.maxX).contains(origin.x + (CGFloat($0) + 0.5) * CGFloat(cw)) }
            return zoneCols.isEmpty ? [] : zoneRows.map { r in zoneCols.map { r * cols + $0 } }
        }
        /// 从格子中间横着、竖着切出来的一条条像素，除了最外面压着格线的
        func strips(in i: Int) -> [[Pixel]] {
            let off = drifts[Int(drift[i])], x = ox + (Double(i % cols) + off.x) * px, y = oy + (Double(i / cols) + off.y) * py
            func range(_ from: Double, _ pitch: Double, _ edge: Double) -> ClosedRange<Int> {
                Int(from + edge * pitch)...Int(from + (1 - edge) * pitch)
            }
            return range(y, py, 0.12).map { yy in range(x, px, 0.25).map { pixel($0, yy) } }
                + range(x, px, 0.12).map { xx in range(y, py, 0.25).map { pixel(xx, $0) } }
        }
        let judged = judge(cells, cols: cols, line: line, zone: inside(0), around: inside(2), strips: strips(in:))
        var beads = cells.indices.map { judged.beads[$0] && fits($0) }, maybe = cells.indices.map { judged.maybe[$0] && fits($0) }
        // 挨着的两个零件，一个往下错开将近半格、一个往上错开将近半格，夹在中间的那一排两边各读了一遍：
        // 编号差一格，其实是同一排豆子。留大的那块里的，不然豆子会多算
        if drifts.count > 1 {
            let (pieces, label) = pieces(of: beads, cols: cols, drift: drift, drifts: drifts)
            /// 占着同一个地方的另一格
            func twin(_ i: Int) -> Int? {
                let off = drifts[Int(drift[i])]
                for dr in -1...1 {
                    for dc in -1...1 where i / cols + dr >= 0 && i / cols + dr < rows && i % cols + dc >= 0 && i % cols + dc < cols {
                        let n = i + dr * cols + dc, other = drifts[Int(drift[n])]
                        if drift[n] != drift[i], label[n] >= 0,
                           max(abs(Double(dr) + other.y - off.y), abs(Double(dc) + other.x - off.x)) < 0.5 { return n }
                    }
                }
                return nil
            }
            let repeated = cells.indices.filter { i in
                guard beads[i] || maybe[i], let n = twin(i) else { return false }
                return label[i] < 0 || pieces[label[i]].count < pieces[label[n]].count || (pieces[label[i]].count == pieces[label[n]].count && i > n)
            }
            for i in repeated { (beads[i], maybe[i]) = (false, false) }
        }
        return PartsSheetCells(
            calibration: calibration, first: SheetCell(row: Int(r0), col: Int(c0)), rows: rows, cols: cols,
            beads: beads, maybe: maybe, drifts: drifts, drift: drift,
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

    /// - Parameters:
    ///   - line: 格线的颜色
    ///   - zone: 圈的区里有哪些格子，一行一行的。`cells` 可能还包括区外面的
    ///   - around: 区往外放两格，里面有哪些格子
    ///   - strips: 从一格中间横着、竖着切出来的一条条像素
    /// - Returns: `beads` = 是不是豆子；`maybe` = 拿不准的；`inked` = 颜色跟底色不同，不管四边有没有线
    private static func judge(_ cells: [Cell], cols: Int, line: Pixel?, zone: [[Int]], around: [[Int]],
                              strips: (Int) -> [[Pixel]]) -> (beads: [Bool], maybe: [Bool], inked: [Bool]) {
        guard let papers = papers(of: cells, cols: cols, zone: zone, around: around) else {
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
        /// 里面还露着底色：是盖在底色上的水印，不是豆子。方框线和水印叠在一起时，露出来的底色也被水印压暗了一点
        func showsPaper(_ i: Int) -> Bool {
            let inner = cells[i].inner, p = papers.near[i]
            let dimmed = (cells[i].hasStroke && cells[i].color.distance(p) < 45 ? [1, 0.93, 0.86] : [1]).map { (k: Float) in Pixel(r: p.r * k, g: p.g * k, b: p.b * k) }
            return inner.filter { q in dimmed.contains { Pixel.table[Int(q)].distance($0) < 16 } }.count * 5 > inner.count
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
        /// 有一整行或一整列都露着底色：方框线从格子里穿过去，剩下的是背景。被水印压暗的底色也算
        func hasPaperBand(_ i: Int) -> Bool {
            let p = papers.near[i]
            guard cells[i].hasStroke || cells[i].color.distance(p) > 45 else { return false }
            func isPaper(_ q: Pixel) -> Bool {
                let k = (q.r * p.r + q.g * p.g + q.b * p.b) / (p.r * p.r + p.g * p.g + p.b * p.b)
                return k > 0.7 && k < 1.07 && q.distance(Pixel(r: p.r * k, g: p.g * k, b: p.b * k)) < 14
            }
            return strips(i).contains { $0.allSatisfy(isPaper) }
        }
        let tinted = cells.indices.map { i in
            black[i] || ((shades[i].scale > 1.07 || shades[i].off > 14) && !showsPaper(i))
        }
        let inked = cells.indices.map { tinted[$0] && (black[$0] || !hasPaperBand($0)) }
        /// 颜色只是底色压暗，也可能是灰豆子：浅蓝底上的深灰「任意色」跟阴影分不开，又不印色号。
        /// 灰豆子一格里颜色是平的，阴影是渐变的。
        func isFlatGray(_ i: Int, within spread: Float = 80) -> Bool {
            let inner = cells[i].inner
            guard !inked[i], shades[i].scale < 0.9, !showsPaper(i), !inner.isEmpty else { return false }
            return Pixel.table[Int(inner[inner.count * 3 / 4])].sum - Pixel.table[Int(inner[inner.count / 4])].sum < spread
        }
        /// 亮的那一头也比底色暗将近一半。阴影再深，亮的那一头也没这么暗
        func isDeepGray(_ i: Int) -> Bool {
            isFlatGray(i) && Pixel.table[Int(cells[i].inner[cells[i].inner.count * 3 / 4])].sum < papers.near[i].sum * 0.6
        }
        /// 阴影是连着的一片，格子之间没有线，所以相邻两格都四边有线、颜色也一样的，就是豆子。空白处也印格线的图纸不能这么看。
        /// 深灰的单独一格也算。
        func isGrayBead(_ i: Int) -> Bool {
            guard isFlatGray(i) else { return false }
            if isDeepGray(i), cells[i].framed >= 3 || hidesLines(i) { return true }
            func isBoxed(_ n: Int) -> Bool { cells[n].framed == 4 && isFlatGray(n, within: 40) }
            return papers.ruled == nil && isBoxed(i)
                && neighbors(i).contains { isBoxed($0) && cells[$0].color.distance(cells[i].color) < 20 }
        }
        /// 上下左右
        func neighbors(_ i: Int) -> [Int] {
            [i - cols, i + cols, i % cols > 0 ? i - 1 : -1, i % cols < cols - 1 ? i + 1 : -1].filter(cells.indices.contains)
        }
        /// 里面有没有印字。深色格子上印的是浅色字；阴影没那么深，边上露出一点底色不能当成字
        func hasText(_ i: Int) -> Bool {
            cells[i].hasDarkText || (cells[i].color.sum < paper.sum * 0.55 && cells[i].hasLightText)
        }
        /// 比底色深得多。看不见线、光凭颜色就认的，只能认这样的：浅的分不清是豆子，还是水印和插画
        func isMuchDarkerThanPaper(_ i: Int) -> Bool { cells[i].color.sum < paper.sum * 0.7 }
        /// 跟格线颜色差不多，线压在上面糊一下就看不出来了。四条边都得盖满：标题的粗笔画也是这个颜色，多半盖不满一格
        func hidesLines(_ i: Int) -> Bool {
            guard let line, isMuchDarkerThanPaper(i) else { return false }
            let color = cells[i].color
            return color.distance(line) < 60 && cells[i].edges.allSatisfy { $0.sum - color.sum < Cell.visible }
        }
        // 不印色号的话，「没有字」就说明不了那一格是镂空。任意色常常不印，所以有一成印了就算
        let boxed = cells.indices.filter { !black[$0] && cells[$0].framed == 4 }
        // 空白处也有格线的图纸，四边有线的多半是空白，只看肯定是豆子的那些
        let coded = papers.ruled == nil ? boxed : cells.indices.filter { inked[$0] }
        let printsCodes = coded.filter(hasText).count * 10 >= coded.count
        // 格线多深，看肯定是豆子的那些。深色豆子的边本来就暗，分不出线，不看它们。浅色的太少时只好全看
        let sure = boxed.filter { inked[$0] }
        let light = sure.filter { cells[$0].color.ink > paper.ink * 0.6 }
        let lines = (light.count * 20 > sure.count ? light : sure).flatMap { cells[$0].inks }.sorted()
        // 八成的格线都比它深
        let level = lines.isEmpty ? paper.ink * 0.5 : min(lines[lines.count * 4 / 5], paper.ink * 0.75)
        // 空白处也有格线时，跟底色一个颜色的豆子，线得明显比空白处的深才算。两边差不多深就只能看有没有印字，
        // 图纸不印色号的，这种豆子一律不算
        var limit = Float.infinity, blind = false
        if let ruled = papers.ruled {
            blind = ruled - level < (paper.ink - level) * 0.25
            if !blind { limit = (ruled + level) / 2 }
        }

        /// 颜色跟底色一样的格子是不是豆子。`slack` = 线可以比这张图的格线淡多少
        func isPaleBead(_ i: Int, slack: Float) -> Bool {
            !cells[i].hasStroke && cells[i].inks.allSatisfy { $0 < min(level + (paper.ink - level) * slack, limit) }
                && (printsCodes ? hasText(i) || shades[i].off > 8 : !blind)
        }
        var beads = cells.indices.map { i in
            black[i] || (inked[i] ? cells[i].framed >= 3 || hidesLines(i) : isPaleBead(i, slack: 0.35) || isGrayBead(i))
        }
        var maybe = cells.indices.map { i in
            !beads[i] && (inked[i] ? cells[i].framed == 2 : isPaleBead(i, slack: 0.6)
                          || (cells[i].framed == 2 && isDeepGray(i)))
        }
        /// 深色豆子上的线有时淡得一点看不出，会零星漏几颗，所以跟旁边认定的豆子一个颜色就算
        func matches(_ n: Int, _ i: Int) -> Bool {
            !beads[n] && (inked[n] || (cells[n].framed >= 3 && isDeepGray(n))) && isMuchDarkerThanPaper(n) && cells[n].color.distance(cells[i].color) < 20
        }
        // 拿不准的，挨着认定的豆子就算
        var reached = beads.indices.filter { beads[$0] }
        while let i = reached.popLast() {
            for n in neighbors(i) where maybe[n] || matches(n, i) {
                maybe[n] = false
                beads[n] = true
                reached.append(n)
            }
        }
        // 网格推偏了的话，格子里都会露出一条底色。看格线压没压准时这些也要数进去，不然推偏的也算准
        return (beads, maybe, tinted)
    }

    /// 底色：四周没有格线的格子里最常见的颜色。不能直接取全区最常见的，零件密的时候那是豆子。
    ///
    /// 有的图纸空白处也印满格线，四周没有线的反而是看不出线的黑豆子。所以先看区的边上：那一圈多半是空白，
    /// 要是大多都有格线，底色就照那一圈的来。
    /// - Returns: `common` = 整个区的；`near` = 每一格附近的。底常常是渐变的，或者垫着插画；
    ///   `ruled` = 空白处也有格线时，那些线有多深
    private static func papers(of cells: [Cell], cols: Int, zone: [[Int]], around: [[Int]]) -> (common: Pixel, near: [Pixel], ruled: Float?)? {
        func mostCommon(_ counts: [UInt32: Int]) -> Pixel? {
            counts.max { ($0.value, $1.key) < ($1.value, $0.key) }.map {
                Pixel(r: Float($0.key >> 16 & 255), g: Float($0.key >> 8 & 255), b: Float($0.key & 255))
            }
        }
        func key(_ c: Pixel) -> UInt32 { UInt32(c.r) << 16 | UInt32(c.g) << 8 | UInt32(c.b) }
        var open = cells.indices.filter { cells[$0].framed <= 1 }
        var ruled: Float?
        // 圈得紧的时候，区的边上全是豆子，所以先看往外两格的那一圈。那里可能已经出了图纸，是另一种底色，
        // 看不出来再看区自己的边。这时只认浅的线：线跟豆子的一样深，多半就是贴着零件圈的
        for (zone, faintest) in [(around, Float(0)), (zone, 0.6)] where ruled == nil {
            let rim = (zone.first ?? []) + (zone.last ?? []) + zone.flatMap { [$0[0], $0[$0.count - 1]] }
            var edge: [UInt32: Int] = [:]
            for i in rim { edge[key(cells[i].color), default: 0] += 1 }
            guard let blank = mostCommon(edge) else { continue }
            func isBlank(_ i: Int) -> Bool { cells[i].color.distance(blank) < 40 }
            let blanks = rim.filter(isBlank), inside = zone.joined()
            // 边上也可能都是别的豆子。豆子多半印了字；再不然区里总有几格没线的空白，颜色跟边上的不一样。
            // 黑豆子也没线，所以比边上暗太多的不数
            let bare = inside.filter { cells[$0].framed <= 1 && !isBlank($0) && cells[$0].color.sum > blank.sum * 0.4 }
            guard blanks.count * 3 > rim.count, blanks.filter({ cells[$0].framed >= 3 }).count * 2 > blanks.count,
                  blanks.filter({ cells[$0].hasDarkText }).count * 2 < blanks.count, bare.count * 20 < inside.count else { continue }
            // 看一格四边里第二淡的那条：最淡的可能在图外面，根本没有；两条深的可能压着每五格一条的粗线
            let faint = blanks.map { cells[$0].inks.sorted()[2] }.sorted()[blanks.count / 2]
            guard faint > blank.ink * faintest else { continue }
            // 浅粉这样的豆子跟白纸也差不了多少，只留最像空白的，不然浅色豆子多的时候又拿它当了底色
            open = cells.indices.filter { cells[$0].color.distance(blank) < 20 }
            ruled = faint
        }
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
        return (common, cells.indices.map { nearby[$0 / cols / side * across + $0 % cols / side] }, ruled)
    }
}
