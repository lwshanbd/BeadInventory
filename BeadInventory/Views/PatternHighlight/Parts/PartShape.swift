//
//  PartShape.swift
//  BeadInventory
//
//  分区对齐模式 · 零件在图上的样子
//
//  零件按自己的轮廓画，不画外接矩形。矩形里常有大片空白，还会套进别的零件，
//  看不出谁占了哪几格、哪几格漏了。
//

import SwiftUI

struct PartShape {
    /// 按哪个区的格子编号。先看它落在哪个区里；落在区外的，格子跟哪个区一样大就按哪个区。
    /// 都对不上、或者还没对过格子的是 nil，那种零件只能改框
    let zone: PartsGridBlock?
    /// 零件自己压着的网格，编号跟区的一样（见 `PartsCellEdit.grid(of:in:)`）
    let grid: PartsGridCalibration?
    /// 占了那个区的哪几格。`zone` 是 nil 时是空的
    let cells: [SheetCell]
    /// 有几颗豆子
    let count: Int
    /// 一行里连着的格子合成一条（归一化）
    let runs: [CGRect]
    /// `runs` 合在一起，填色用
    let fill: Path
    /// 外圈和里面镂空的边（归一化），描边用
    let outline: Path

    /// 不知道哪几格是它的（还没认过）时返回 nil。
    init?(_ part: BeadPart, zones: [PartsGridBlock]) {
        guard let rect = part.gridRect, let own = part.ownCells, let cols = own.first?.count, cols > 0 else { return nil }
        let rows = own.count
        func mine(_ r: Int, _ c: Int) -> Bool {
            own.indices.contains(r) && own[r].indices.contains(c) && own[r][c]
        }
        func point(_ r: Int, _ c: Int) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * CGFloat(c) / CGFloat(cols),
                    y: rect.minY + rect.height * CGFloat(r) / CGFloat(rows))
        }
        /// 一排里连着满足条件的几段，每段给出起点和终点
        func stretches(_ length: Int, where holds: (Int) -> Bool, _ body: (Int, Int) -> Void) {
            var start: Int?
            for i in 0...length {
                if i < length, holds(i) {
                    start = start ?? i
                } else if let from = start {
                    body(from, i)
                    start = nil
                }
            }
        }

        var runs: [CGRect] = [], outline = Path()
        for r in 0..<rows {
            stretches(cols, where: { mine(r, $0) }) { from, to in runs.append(CGRect(corner: point(r, from), to: point(r + 1, to))) }
        }
        guard !runs.isEmpty else { return nil }
        for r in 0...rows {
            stretches(cols, where: { mine(r - 1, $0) != mine(r, $0) }) { from, to in outline.addLines([point(r, from), point(r, to)]) }
        }
        for c in 0...cols {
            stretches(rows, where: { mine($0, c - 1) != mine($0, c) }) { from, to in outline.addLines([point(from, c), point(to, c)]) }
        }
        self.runs = runs
        self.outline = outline
        fill = Path { $0.addRects(runs) }
        count = own.reduce(0) { $0 + $1.filter { $0 }.count }

        // 几个区的格子可能一样大，先看零件在哪个区里
        let home = (zones.filter { $0.contains(part) } + zones).lazy.compactMap { zone in
            zone.calibration.flatMap { PartsCellEdit.corner(of: part, on: $0) }.map { (zone: zone, corner: $0) }
        }.first
        zone = home?.zone
        grid = home?.zone.calibration.flatMap { PartsCellEdit.grid(of: part, in: $0) }
        cells = home.map { home in
            own.enumerated().flatMap { r, row in
                row.indices.filter { row[$0] }.map { SheetCell(row: home.corner.row + r, col: home.corner.col + $0) }
            }
        } ?? []
    }
}

/// 零件变了才重新描一遍轮廓。描一遍要走完它所有的格子，缩放时每帧重算会卡。
final class PartShapeCache {
    private struct Key: Equatable {
        let rect: CGRect?
        let mask: [String]?
        let cells: [[PartCellFill]]
        let zones: [PartsGridBlock]
    }

    private var stored: [UUID: (key: Key, shape: PartShape?)] = [:]

    func shape(of part: BeadPart, zones: [PartsGridBlock]) -> PartShape? {
        let key = Key(rect: part.gridRect, mask: part.beadMask, cells: part.cells, zones: zones)
        if let known = stored[part.id], known.key == key { return known.shape }
        let shape = PartShape(part, zones: zones)
        stored[part.id] = (key, shape)
        return shape
    }
}

extension PartsCanvasTransform {
    /// 归一化坐标 → 屏幕坐标，给整条路径用
    var affine: CGAffineTransform {
        let origin = screen(.zero), far = screen(CGPoint(x: 1, y: 1))
        return CGAffineTransform(a: far.x - origin.x, b: 0, c: 0, d: far.y - origin.y, tx: origin.x, ty: origin.y)
    }
}

extension PartsThumbnailMaker {
    /// 只留零件自己的格子，四周的空白和套在框里的别的零件都去掉。不知道哪几格是它的时返回 nil。
    static func cutOut(_ part: BeadPart, from pages: PartsPages) -> UIImage? {
        guard let shape = PartShape(part, zones: []), let rect = part.gridRect, part.rows > 0, part.cols > 0,
              let work = pages.work(for: part) else { return nil }
        // 描边画在格子外面，多留一点才看得见白豆子的边
        let edge = CGSize(width: rect.width / CGFloat(part.cols) * 0.2, height: rect.height / CGFloat(part.rows) * 0.2)
        guard let crop = cropExact(work, normalized: rect.insetBy(dx: -edge.width, dy: -edge.height)) else { return nil }
        // 一张图几百个零件，每个都要单独存一份像素，够缩略图用就行
        let scale = min(1, 240 / max(crop.image.size.width, crop.image.size.height))
        let size = CGSize(width: max(1, crop.image.size.width * scale), height: max(1, crop.image.size.height * scale))
        let place = CGAffineTransform(scaleX: size.width / crop.rect.width, y: size.height / crop.rect.height)
            .translatedBy(x: -crop.rect.minX, y: -crop.rect.minY)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            context.cgContext.clip(to: shape.runs.map { $0.insetBy(dx: -edge.width, dy: -edge.height).applying(place) })
            crop.image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
