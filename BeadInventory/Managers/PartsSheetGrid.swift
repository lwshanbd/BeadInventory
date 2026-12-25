//
//  PartsSheetGrid.swift
//  BeadInventory
//
//  分区对齐模式 - 一个区里的零件共用一张网格，每个区对一次就全部定好
//
//  很多画手是在同一张画布上把所有零件画完再导出的，整张图的格子严格对齐。
//  也有画手分成 A 区、B 区、C 区几大块再拼到一张图上：每一块里面是对齐的，块和块之间不是，
//  连一格多大都可能不一样。这两种都没必要一个零件一个零件地对
//  （八九十个零件就是点八九十次），一个区对一次就够。整张图对齐就是只有一个区。
//
//  `split` 先自动分一遍；分不清楚就当成一个区，由用户在图上圈。
//
//  也有图纸的零件是各画各的，格线不属于同一批（见 `PartsPitchEstimator.fitOrigin`）。
//  所以这里每次都**逐个核对**零件在不在这张网格上，不在的不硬套，
//  留给「量格子」那屏一个一个对。
//
//  ## 格线从哪儿来
//
//  格距先由 `PartsPitchEstimator` 从图上量个大概，再用零件外框收准。
//  外框的每条边都比真正的格线往外偏一点（描边有粗细，还有抗锯齿毛边），但左右、上下偏得一样多，
//  所以**框的中心**是准的：中心往回退半个零件宽，就是一条格线。
//  几十个零件散在整张图上，拿它们一起做直线拟合，格距能准到图纸另一头也不偏。
//

import CoreGraphics
import Foundation

/// 图纸上的一块区域，里面的零件共用一张网格。存在 `BeadPartsSheet.sheetZones` 里。
struct PartsGridBlock: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    /// 归一化，相对整张图纸
    var rect: CGRect
    /// nil = 还没量，或者量不出来
    var calibration: PartsGridCalibration?

    /// 零件算不算在这一块里：看中心点。框画得压到零件边上时，不至于两块都不要它。
    func contains(_ part: BeadPart) -> Bool {
        rect.contains(CGPoint(x: part.bounds.midX, y: part.bounds.midY))
    }
}

enum PartsSheetGrid {

    /// 零件的格线跟这个区的网格差多少格以内算对得上。
    /// 实测严格对齐的图纸差不到 0.05 格；各画各的图纸，差多少是随机的。
    private static let tolerance = 0.2

    /// 给一片零件量一张共用的网格。量不出来返回 nil。
    static func fit(work: PartsWorkImage, parts: [BeadPart]) -> PartsGridCalibration? {
        guard let seed = PartsPitchEstimator.estimateLattice(work: work, parts: parts) else { return nil }
        return refine(seed, bounds: parts.map(\.bounds), sheet: sheetPixels(of: work))
    }

    /// 自动分区。整张图是同一张网格就返回一个区；分成几大块的，一块一个区。
    ///
    /// 做法是一轮一轮地剥：量出最多零件共用的那张网格，把落在上面的零件圈成一个区，
    /// 剩下的再量。零件各画各的图纸也会碰巧凑出几组，但它们东一个西一个，圈出来的框互相叠着，
    /// 这种就不分了，仍旧返回一个区。
    static func split(work: PartsWorkImage, parts: [BeadPart], roi: CGRect) -> [PartsGridBlock] {
        let whole = PartsGridBlock(rect: roi, calibration: fit(work: work, parts: parts))
        guard let calibration = whole.calibration, parts.count >= minZoneParts * 2 else { return [whole] }
        // 零星几个对不上的不值得分区，留给「量格子」
        if parts.count - alignedIds(parts, calibration: calibration).count < minZoneParts { return [whole] }

        var zones: [PartsGridBlock] = []
        var rest = parts
        while rest.count >= minZoneParts, zones.count < maxZones {
            // 第一轮量的就是全部零件，上面量过了
            guard let shared = zones.isEmpty ? calibration : fit(work: work, parts: rest) else { break }
            let hits = alignedIds(rest, calibration: shared)
            let members = clustered(hits, in: parts, sheet: sheetPixels(of: work))
            guard members.count >= minZoneParts else { break }
            var rect = members.dropFirst().reduce(members[0].bounds) { $0.union($1.bounds) }
            // 留一点边，框线不压在零件上
            rect = rect.insetBy(dx: -shared.cellWidth / 2, dy: -shared.cellHeight / 2).intersection(roi)
            // 只拿这个区的零件再量一遍：几个区一格多大不一样时，混在一起量的不准
            zones.append(PartsGridBlock(rect: rect, calibration: fit(work: work, parts: members) ?? shared))
            let zone = zones[zones.count - 1]
            rest.removeAll(where: zone.contains)
        }
        let overlapping = zones.indices.contains { i in
            zones.indices.contains { $0 > i && zones[$0].rect.intersects(zones[i].rect) }
        }
        guard zones.count > 1, !overlapping else { return [whole] }
        // 从上到下、从左到右编号，跟人看图的顺序一致
        return zones.sorted { a, b in
            let sameRow = min(a.rect.maxY, b.rect.maxY) - max(a.rect.minY, b.rect.minY)
                > min(a.rect.height, b.rect.height) / 2
            return sameRow ? a.rect.minX < b.rect.minX : a.rect.minY < b.rect.minY
        }
    }

    /// 少于这么多零件不单独成区
    private static let minZoneParts = 3
    private static let maxZones = 12

    /// 对得上的零件里，只留下挨在一起的那一片。
    ///
    /// 两三格的小零件很容易碰巧落在别的区的格线上。一个区的零件是成片的，碰巧的是零星的：
    /// 离它最近的三个零件里至少要有两个也对得上。剔掉一个，旁边的可能跟着不够，所以反复剔到不变为止。
    private static func clustered(_ hits: Set<UUID>, in parts: [BeadPart], sheet: CGSize) -> [BeadPart] {
        func distance(_ a: BeadPart, _ b: BeadPart) -> CGFloat {
            hypot((a.bounds.midX - b.bounds.midX) * sheet.width, (a.bounds.midY - b.bounds.midY) * sheet.height)
        }
        var members = parts.filter { hits.contains($0.id) }
        let nearest = Dictionary(uniqueKeysWithValues: members.map { part in
            (part.id, parts.filter { $0.id != part.id }
                .sorted { distance($0, part) < distance($1, part) }.prefix(3).map(\.id))
        })
        while true {
            let ids = Set(members.map(\.id))
            let kept = members.filter { (nearest[$0.id] ?? []).filter(ids.contains).count >= 2 }
            if kept.count == members.count { return kept }
            members = kept
        }
    }

    /// 图纸整张有多少像素
    static func sheetPixels(of work: PartsWorkImage) -> CGSize {
        guard work.region.width > 0, work.region.height > 0 else { return .zero }
        return CGSize(width: work.image.size.width / work.region.width,
                      height: work.image.size.height / work.region.height)
    }

    /// 用零件外框把量出来的格距和格线收准。
    static func refine(_ seed: PartsGridCalibration, bounds: [CGRect], sheet: CGSize) -> PartsGridCalibration {
        let w = Double(sheet.width), h = Double(sheet.height)
        let seedPitch = seed.cellWidth * w
        guard w > 0, h > 0, seedPitch > 0, bounds.count >= 3 else { return seed }
        let xs = bounds.map { Span(min: Double($0.minX) * w, max: Double($0.maxX) * w) }
        let ys = bounds.map { Span(min: Double($0.minY) * h, max: Double($0.maxY) * h) }

        // 量出来的格距可能差千分之几，铺过一百多格就是小半格。上下 0.4% 里挑一个
        // 让最多零件落在同一张网格上的。
        var best: (pitch: Double, x: Double, y: Double, hits: Int, spread: Double)?
        for step in -20...20 {
            let pitch = seedPitch * (1 + Double(step) * 0.0002)
            let dx = xs.map { offset(of: $0, origin: 0, pitch: pitch) }
            let dy = ys.map { offset(of: $0, origin: 0, pitch: pitch) }
            let line = commonLine(dx, dy)
            if best == nil || line.hits > best!.hits || (line.hits == best!.hits && line.spread < best!.spread) {
                best = (pitch, line.x * pitch, line.y * pitch, line.hits, line.spread)
            }
        }
        guard var fit = best else { return seed }

        // 只拿对得上的零件做直线拟合：中心 = 原点 + 第几格 × 格距。横竖共用一个格距。
        for _ in 0..<3 {
            let used = xs.indices.filter {
                abs(offset(of: xs[$0], origin: fit.x, pitch: fit.pitch)) <= tolerance
                    && abs(offset(of: ys[$0], origin: fit.y, pitch: fit.pitch)) <= tolerance
            }
            guard used.count >= 3 else { break }
            let sx = sums(used.map { point(xs[$0], origin: fit.x, pitch: fit.pitch) })
            let sy = sums(used.map { point(ys[$0], origin: fit.y, pitch: fit.pitch) })
            let denominator = sx.kk + sy.kk
            guard denominator > 0 else { break }
            let pitch = (sx.kv + sy.kv) / denominator
            // 零件都挤在一小块时斜率不可信，别让它把格距带跑
            guard abs(pitch - seedPitch) < seedPitch * 0.01 else { break }
            fit.pitch = pitch
            fit.x = sx.v - sx.k * pitch
            fit.y = sy.v - sy.k * pitch
        }
        return PartsGridCalibration(
            cellWidth: fit.pitch / w, cellHeight: fit.pitch / h,
            originX: fit.x / w, originY: fit.y / h
        )
    }

    /// 哪些零件落在这张网格上。
    ///
    /// 比的是「跟大多数零件差多少」，不是跟网格的绝对距离：用户可能看着图把网格推了一点
    /// （描边很粗的图纸，缝的位置得由人看），那是他拿眼睛定的，不能因此说所有零件都没对上。
    static func alignedIds(_ parts: [BeadPart], calibration: PartsGridCalibration) -> Set<UUID> {
        guard calibration.isUsable else { return [] }
        func offsets(_ span: (CGRect) -> Span, _ origin: Double, _ pitch: Double) -> [Double] {
            parts.map { offset(of: span($0.bounds), origin: origin, pitch: pitch) }
        }
        let dx = offsets({ Span(min: Double($0.minX), max: Double($0.maxX)) },
                         calibration.originX, calibration.cellWidth)
        let dy = offsets({ Span(min: Double($0.minY), max: Double($0.maxY)) },
                         calibration.originY, calibration.cellHeight)
        let line = commonLine(dx, dy)
        return Set(parts.indices.compactMap { i in
            abs(wrapped(dx[i] - line.x)) <= tolerance && abs(wrapped(dy[i] - line.y)) <= tolerance
                ? parts[i].id : nil
        })
    }

    /// 每个零件归哪张网格，对不上的不在里面。几个区叠在一起时，零件归先对上它的那个。
    static func assignments(_ blocks: [PartsGridBlock], parts: [BeadPart]) -> [UUID: PartsGridCalibration] {
        var target: [UUID: PartsGridCalibration] = [:]
        for block in blocks {
            guard let calibration = block.calibration else { continue }
            let members = parts.filter { block.contains($0) && target[$0.id] == nil }
            for id in alignedIds(members, calibration: calibration) { target[id] = calibration }
        }
        return target
    }

    /// 把几块网格套到零件上：对得上的定好网格并锁住，对不上的原样留给「量格子」。
    ///
    /// 判过色的一律不碰：`cells` 是按旧行列数存的，换网格会整片错位。
    /// - Parameter keepingConfirmed: 已经对齐过的也不碰。回清单补框、合并之后再套一次时用，
    ///   免得盖掉用户在「量格子」里单独调过的零件。
    static func apply(_ blocks: [PartsGridBlock], to parts: inout [BeadPart], page: Int, keepingConfirmed: Bool) {
        // 核对时整块一起看（少数服从多数），所以先按改之前的零件把结论全算出来
        let target = assignments(blocks, parts: parts.filter { $0.pageIndex == page })
        for index in parts.indices where parts[index].pageIndex == page && !parts[index].hasCells {
            if keepingConfirmed, parts[index].isGridConfirmed { continue }
            guard let calibration = target[parts[index].id] else {
                parts[index].gridConfirmed = nil
                continue
            }
            let grid = PartsGrid(covering: parts[index].bounds, calibration: calibration)
            parts[index].gridRect = grid.rect
            parts[index].rows = grid.rows
            parts[index].cols = grid.cols
            parts[index].gridConfirmed = true
        }
    }

    // MARK: - 内部

    private struct Span {
        var min: Double
        var max: Double
        var mid: Double { (min + max) / 2 }
        /// 这么宽是几格。外框带一圈描边，往大了偏，先扣掉一点再取整。
        func cells(_ pitch: Double) -> Double {
            Swift.max(1, ((max - min) / pitch - 0.1).rounded())
        }
    }

    /// 收到 -0.5 ~ 0.5：差整数格是同一条格线
    private static func wrapped(_ v: Double) -> Double { v - v.rounded() }

    /// 零件的格线离网格差几格
    private static func offset(of span: Span, origin: Double, pitch: Double) -> Double {
        wrapped((span.mid - origin) / pitch - span.cells(pitch) / 2)
    }

    /// 最多零件共用的那条横线和竖线（单位：格）。
    ///
    /// 横竖必须一起找：图上有两个区时分开找，可能横线取自 A 区、竖线取自 B 区，凑出一张谁都不在的网格。
    private static func commonLine(_ dx: [Double], _ dy: [Double]) -> (x: Double, y: Double, hits: Int, spread: Double) {
        var best = (x: 0.0, y: 0.0, hits: -1, spread: Double.infinity)
        for i in dx.indices {
            var hits = 0, spread = 0.0
            for j in dx.indices {
                let x = abs(wrapped(dx[j] - dx[i])), y = abs(wrapped(dy[j] - dy[i]))
                if x <= tolerance, y <= tolerance { hits += 1; spread += x + y }
            }
            if hits > best.hits || (hits == best.hits && spread < best.spread) {
                best = (dx[i], dy[i], hits, spread)
            }
        }
        return best
    }

    /// 零件中心在第几格（可以是半格），和中心的位置
    private static func point(_ span: Span, origin: Double, pitch: Double) -> (k: Double, v: Double) {
        let half = span.cells(pitch) / 2
        return (((span.mid - origin) / pitch - half).rounded() + half, span.mid)
    }

    private static func sums(_ p: [(k: Double, v: Double)]) -> (k: Double, v: Double, kk: Double, kv: Double) {
        let n = Double(p.count)
        let k = p.reduce(0) { $0 + $1.k } / n, v = p.reduce(0) { $0 + $1.v } / n
        return (k, v,
                p.reduce(0) { $0 + ($1.k - k) * ($1.k - k) },
                p.reduce(0) { $0 + ($1.k - k) * ($1.v - v) })
    }
}
