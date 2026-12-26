//
//  PatternJSONImporter.swift
//  BeadInventory
//
//  把图纸网站导出的 JSON（*.yyproject.json）直接变成一个能拼的项目：
//  零件、色号、插件都是现成的，不用扫描、不用对格子、不用核对颜色，
//  打开就停在「排布到拼豆板」。
//
//  **还没对用户开放。** 现在只有 Debug 版工作台上的按钮会用到它（`PatternJSONImportButton`）。
//  网站接口做好之后，把下载到的数据交给 `importProject(from:into:)` 就行。
//
//  ## JSON 里有什么
//
//  网站存的是立体模型，不是平面图：
//  - `voxModel`：每颗豆子的 x / y / z 和颜色序号，`palette` 是颜色表；
//  - `parts`：每个零件由哪几颗豆子组成；`groups`：零件分组，以及这一组从哪个方向看；
//  - `layout`：每个零件画在图纸的第几格；
//  - `colorChart.manualLabels`：作者给颜色标的色号，**空字符串就是任意色**；
//  - `ownerQQ`：下载者的 QQ 号，画水印用。网站还没加这一项，Debug 版缺了就用占位号码顶上，
//    正式版缺了不让导入。
//
//  所以要自己把每个零件按它的方向压平，见 `projection(for:)`。方向搞错的话零件是镜像的，
//  而多数零件左右对称，看不出来。那张表是拿网站导出的图纸逐格比出来的，不要凭感觉改。
//

import UIKit

enum PatternJSONImportError: LocalizedError {
    case unreadable
    case unsupported
    case badPart(String)
    case saveFailed

    var errorDescription: String? {
        switch self {
        case .unreadable: return String(localized: "无法读取这份图纸数据。")
        case .unsupported: return String(localized: "暂不支持这份图纸数据的版本或色号体系。")
        case .badPart(let name): return String(localized: "零件 \(name) 的数据不完整，无法导入。")
        case .saveFailed: return String(localized: "图纸未能保存，请稍后再试。")
        }
    }
}

// MARK: - 建项目

@MainActor
enum PatternJSONImporter {

    /// 建一个计划项目，零件已经排到拼豆板上。返回项目 id，交给 `.patternModeLauncher(_:)` 就能开始拼。
    static func importProject(from data: Data, into manager: InventoryManager) async throws -> UUID {
        let colors = manager.beadColors
        let defaults = UserDefaults.standard
        // 跟拼豆板那屏用同一份偏好（见 `PartsBoardStepView`），没设过时的默认值也一致
        let size = BeadBoardSize(cols: defaults.object(forKey: "partsBoardCols") as? Int ?? 50,
                                 rows: defaults.object(forKey: "partsBoardRows") as? Int ?? 50)
        let spacing = defaults.string(forKey: "partsBoardSpacing").flatMap(BoardSpacing.init) ?? .standard
        let layout = defaults.string(forKey: "partsBoardLayout").flatMap(BoardLayout.init) ?? .compact

        let (name, built, image) = try await Task.detached(priority: .userInitiated) {
            let document = try PatternJSONDocument(data: data)
            var sheet = try document.makeSheet(colors: colors)
            let packed = PartsBoardPacker.pack(pieces: PartsBoardPacker.Piece.one(each: sheet.parts),
                                               size: size, spacing: spacing, layout: layout)
            if !packed.boards.isEmpty {
                sheet.boards = packed.boards
                sheet.boardSpacing = spacing
            }
            guard let image = PatternSheetRenderer.png(of: sheet) else { throw PatternJSONImportError.unreadable }
            return (document.name, sheet, image)
        }.value

        var sheet = built
        guard let counts = PartsSheetUsage.cellCounts(in: sheet) else { throw PatternJSONImportError.unreadable }
        let usage = PartsSheetUsage.beadUsage(from: counts, anyColorCode: PartsSheetUsage.anyColorCode) { code, source in
            switch source {
            case .cellCode: return manager.findColor(byMardCode: code)?.mardCode
            case .anyColor: return manager.getCustomColor(byCode: code)?.mardCode
            }
        }
        // 用量就是数格子数出来的。记下来，进拼图模式时不会再同步一遍、多出一条「修改计划」历史。
        sheet.syncedCellCounts = counts
        sheet.legendUsage = usage

        // 封面也用整张图纸：换一台设备打开时原图不在，拼图模式会退回用封面，
        // 零件的位置是相对这张图算的，换成别的图就对不上了。
        let project = ProjectRecord(name: name, beadUsage: usage, brandId: nil, isPlanned: true,
                                    thumbnail: image, colorSystem: .mard)
        manager.addPlannedProject(project)
        guard manager.updateProjectPartsSheet(project.id, sheet: sheet) else {
            manager.deletePlannedProject(project.id)
            throw PatternJSONImportError.saveFailed
        }
        let id = project.id
        _ = await Task.detached(priority: .userInitiated) { PatternSourceStore.save(image, for: id) }.value
        return id
    }
}

// MARK: - 读 JSON

struct PatternJSONDocument {
    let name: String
    let ownerQQ: String
    private let models: [Model]
    /// `r,g,b` → 作者标的色号。空字符串 = 任意色。
    private let labels: [String: String]
    /// 几个模型上下摆时中间空几格
    private let modelGap: Int

    init(data: Data) throws {
        let file: File
        do {
            file = try JSONDecoder().decode(File.self, from: data)
        } catch {
            AppLogger.shared.error("PatternJSON", "decode_failed", metadata: ["error": "\(error)"])
            throw PatternJSONImportError.unreadable
        }
        guard file.schemaVersion == 2, file.colorChart.paletteId == "mard" else {
            throw PatternJSONImportError.unsupported
        }
        if let qq = file.ownerQQ, !qq.isEmpty {
            ownerQQ = qq
        } else {
            #if DEBUG
            ownerQQ = "123456789"
            #else
            throw PatternJSONImportError.unsupported
            #endif
        }
        let order = file.colorChart.stitchModelOrder ?? []
        func rank(_ model: Model) -> Int { order.firstIndex(of: model.id) ?? order.count }
        models = file.models.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
        labels = Dictionary(
            file.colorChart.manualLabels.compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil },
            uniquingKeysWith: { $1 }
        )
        modelGap = min(max(0, file.colorChart.stitchGapCells ?? 3), 100)
        let stem = ((file.sourceFileName ?? "") as NSString).deletingPathExtension
        name = stem.isEmpty ? String(localized: "未命名图纸") : stem
    }

    /// 坐标、图纸长宽都不该超过它（格）。正常的作品在几百以内。
    private static let maxExtent = 10_000

    // MARK: 拼成图纸

    func makeSheet(colors: [BeadColor]) throws -> BeadPartsSheet {
        struct Flat {
            let name: String
            let isConnector: Bool
            let band: Int
            let col: Int
            let row: Int
            let cells: [[PartCellFill]]
            let space: PartSpace
        }

        let matcher = ColorMatcher(labels: labels, colors: colors)
        var flats: [Flat] = []
        var swatches: [String: (fill: PartCellFill, count: Int)] = [:]
        var top = 1   // 图纸四周留一格空白
        var width = 0
        var band = 0
        var area = 0

        for (modelIndex, model) in models.enumerated() {
            // 几个模型各有各的坐标，都从 0 开始，3D 视图里横着错开
            let shift = modelIndex * 280
            let layers = Layers(model: model)
            // 不用 `Dictionary(uniqueKeysWithValues:)`：数据里有重复 id 时它会直接崩
            let voxels = Dictionary(model.voxModel.voxels.map { (Point(x: $0.x, y: $0.y, z: $0.z), $0.colorIndex) },
                                    uniquingKeysWith: { $1 })
            let parts = Dictionary(model.parts.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            let places = Dictionary(model.layout.parts.map { ($0.partId, $0) }, uniquingKeysWith: { $1 })
            let palette = model.voxModel.palette
            let swatch = palette.map(matcher.match)
            var used = Set<String>()
            // 同一个 id 出现两次，上面的字典只留得下一个，另一个就悄悄没了
            if parts.count != model.parts.count {
                var seen = Set<String>()
                let repeated = model.parts.first { !seen.insert($0.id).inserted }
                throw PatternJSONImportError.badPart(repeated?.name ?? "")
            }
            // 尺寸先查一遍再用。离谱的数值会让下面的加法溢出，或者一口气要几个 GB 内存，都是直接闪退。
            let limit = 0...Self.maxExtent
            for place in model.layout.parts {
                guard limit.contains(place.layoutX), limit.contains(place.layoutY),
                      limit.contains(place.width), limit.contains(place.height) else {
                    throw PatternJSONImportError.badPart(parts[place.partId]?.name ?? place.partId)
                }
                area += place.width * place.height
            }
            guard area <= PatternSheetRenderer.maxCells,
                  palette.allSatisfy({ color in [color.r, color.g, color.b].allSatisfy((0...255).contains) }) else {
                throw PatternJSONImportError.unreadable
            }

            for group in model.groups.sorted(by: { $0.order < $1.order }) {
                for id in group.partIds {
                    guard let part = parts[id], let place = places[id], !part.voxelKeys.isEmpty else {
                        throw PatternJSONImportError.badPart(parts[id]?.name ?? id)
                    }
                    // 同一个零件列了两次会多出一份，豆子也跟着多算
                    guard used.insert(id).inserted else { throw PatternJSONImportError.badPart(part.name) }
                    let points = part.voxelKeys.compactMap(Point.init(key:))
                    guard points.count == part.voxelKeys.count,
                          let projection = Self.projection(for: group.angle, points: points,
                                                           cols: place.width, rows: place.height) else {
                        throw PatternJSONImportError.badPart(part.name)
                    }
                    var cells = Array(repeating: Array(repeating: PartCellFill.empty, count: place.width),
                                      count: place.height)
                    for point in points {
                        let (col, row) = projection.cell(of: point)
                        // 两颗豆子压到同一格 = 这个零件不止一层，平面上摆不出来
                        guard let index = voxels[point], swatch.indices.contains(index), cells[row][col] == .empty else {
                            throw PatternJSONImportError.badPart(part.name)
                        }
                        cells[row][col] = swatch[index]
                        swatches[palette[index].hex, default: (swatch[index], 0)].count += 1
                    }
                    flats.append(Flat(name: part.name, isConnector: group.angle == "plugin", band: band,
                                      col: place.layoutX + 1, row: place.layoutY + top, cells: cells,
                                      space: layers.space(of: points, projection: projection,
                                                          angle: group.angle, shift: shift)))
                    width = max(width, place.layoutX + place.width)
                }
                band += 1
            }
            // 没分到任何组的零件不知道该从哪个方向看。宁可不导，也不能悄悄少几个零件。
            if let orphan = model.parts.first(where: { !used.contains($0.id) }) {
                throw PatternJSONImportError.badPart(orphan.name)
            }
            top += (model.layout.parts.map { $0.layoutY + $0.height }.max() ?? 0) + modelGap
        }
        guard !flats.isEmpty else { throw PatternJSONImportError.unreadable }

        let cols = width + 2
        let rows = top - modelGap + 1
        guard cols * rows <= PatternSheetRenderer.maxCells else { throw PatternJSONImportError.unreadable }
        let calibration = PartsGridCalibration(cellWidth: 1 / Double(cols), cellHeight: 1 / Double(rows))
        let parts = flats.map { flat -> BeadPart in
            let partCols = flat.cells[0].count
            let rect = CGRect(x: CGFloat(flat.col) / CGFloat(cols), y: CGFloat(flat.row) / CGFloat(rows),
                              width: CGFloat(partCols) / CGFloat(cols),
                              height: CGFloat(flat.cells.count) / CGFloat(rows))
            // 网站自动起的名字是「C12」，删过零件之后会跳号，跟 App 里的「零件 12」对不上，不要。
            // 作者自己起的名字留着。
            let isAutoName = flat.name.range(of: #"^C\d+$"#, options: .regularExpression) != nil
            var part = BeadPart(customName: isAutoName ? nil : flat.name, rowBand: flat.band,
                            bounds: rect, gridRect: rect, rows: flat.cells.count, cols: partCols,
                            cells: flat.cells, gridConfirmed: true, isConnector: flat.isConnector ? true : nil)
            part.space = flat.space
            return part
        }

        let total = Double(max(1, swatches.values.reduce(0) { $0 + $1.count }))
        let entries = swatches.sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }.map { hex, value in
            let role: PartsPaletteEntry.Role
            if case .code(let code) = value.fill { role = .code(code) } else { role = .anyColor }
            return PartsPaletteEntry(hex: hex, pixelShare: Double(value.count) / total, role: role)
        }
        var sheet = BeadPartsSheet(
            roi: CGRect(x: 0, y: 0, width: 1, height: 1),
            workingImageSize: PatternSheetRenderer.pixelSize(cols: cols, rows: rows),
            colorSystem: .mard,
            parts: parts,
            palette: entries + [PartsPaletteEntry(hex: PatternSheetRenderer.paperHex, pixelShare: 0, role: .empty)],
            calibration: calibration,
            emptyHex: PatternSheetRenderer.paperHex,
            anyColorHex: entries.first { $0.role == .anyColor }?.hex
        )
        sheet.ownerQQ = ownerQQ
        return sheet
    }

    // MARK: 压平

    struct Point: Hashable {
        var x: Int, y: Int, z: Int

        init(x: Int, y: Int, z: Int) { (self.x, self.y, self.z) = (x, y, z) }

        var vector: [Int] { [x, y, z] }

        /// `"131,1,169"`
        init?(key: String) {
            let values = key.split(separator: ",").compactMap { Int($0) }
            guard values.count == 3, values.allSatisfy((-PatternJSONDocument.maxExtent...PatternJSONDocument.maxExtent).contains) else { return nil }
            self.init(x: values[0], y: values[1], z: values[2])
        }
    }

    private struct Projection {
        /// 图纸往右、往下分别是哪根轴，以及是不是反着走
        let right: (axis: KeyPath<Point, Int>, reversed: Bool)
        let down: (axis: KeyPath<Point, Int>, reversed: Bool)
        var rightRange = 0...0
        var downRange = 0...0

        func cell(of point: Point) -> (col: Int, row: Int) {
            let u = point[keyPath: right.axis], v = point[keyPath: down.axis]
            return (right.reversed ? rightRange.upperBound - u : u - rightRange.lowerBound,
                    down.reversed ? downRange.upperBound - v : v - downRange.lowerBound)
        }

        /// `cell(of:)` 反过来：左上角那一格在模型的哪里，往右、往下一格各走哪个方向。
        /// 零件只有一层，剩下那根轴的位置随便拿它的一颗豆子问就行。
        func axes(depth sample: Point) -> (origin: [Int], right: [Int], down: [Int]) {
            func unit(_ side: (axis: KeyPath<Point, Int>, reversed: Bool)) -> [Int] {
                let step = side.reversed ? -1 : 1
                let axes: [KeyPath<Point, Int>] = [\.x, \.y, \.z]
                return axes.map { $0 == side.axis ? step : 0 }
            }
            let (col, row) = cell(of: sample)
            let r = unit(right), d = unit(down)
            return ((0..<3).map { sample.vector[$0] - r[$0] * col - d[$0] * row }, r, d)
        }
    }

    /// 这一组零件怎么压平。压出来的大小跟网站排版时记的对不上就返回 nil。
    private static func projection(for angle: String, points: [Point], cols: Int, rows: Int) -> Projection? {
        // 纵向一律是反的：模型里 z（或 y）往上长，图纸往下数
        let candidates: [Projection]
        switch angle {
        case "front": candidates = [Projection(right: (\.x, true), down: (\.z, true))]
        case "back": candidates = [Projection(right: (\.x, false), down: (\.z, true))]
        case "right": candidates = [Projection(right: (\.y, false), down: (\.z, true))]
        case "left": candidates = [Projection(right: (\.y, true), down: (\.z, true))]
        case "up": candidates = [Projection(right: (\.x, true), down: (\.y, true))]
        case "down": candidates = [Projection(right: (\.x, false), down: (\.y, true))]
        case "plugin":
            // 插件各朝各的方向，哪根轴上只有一层就从哪根轴看过去
            candidates = [
                (\Point.z, Projection(right: (\.x, false), down: (\.y, true))),
                (\Point.x, Projection(right: (\.y, false), down: (\.z, true))),
                (\Point.y, Projection(right: (\.x, false), down: (\.z, true)))
            ].filter { depth, _ in Set(points.map { $0[keyPath: depth] }).count == 1 }.map(\.1)
        default: return nil
        }
        for var projection in candidates {
            let us = points.map { $0[keyPath: projection.right.axis] }
            let vs = points.map { $0[keyPath: projection.down.axis] }
            guard let u0 = us.min(), let u1 = us.max(), let v0 = vs.min(), let v1 = vs.max(),
                  u1 - u0 + 1 == cols, v1 - v0 + 1 == rows else { continue }
            projection.rightRange = u0...u1
            projection.downRange = v0...v1
            return projection
        }
        return nil
    }

    // MARK: 立体位置

    /// 每一组零件是一层一层朝外排的。拉开间距时里面那层不动，越往外挪得越多。
    /// 插件不属于哪一组，跟着离它最近的那组走，夹在哪两层之间就按比例挪。
    private struct Layers {
        private struct Stack {
            let push: [Int]
            /// 每一层沿 `push` 的位置，从里到外
            let positions: [Double]
            let low: [Double], high: [Double]

            func level(at position: Double) -> Double {
                guard let first = positions.first, position > first else { return 0 }
                for (index, (a, b)) in zip(positions, positions.dropFirst()).enumerated() where position <= b {
                    return Double(index) + (position - a) / (b - a)
                }
                return Double(positions.count) - 0.5
            }

            func distance(to center: [Double]) -> Double {
                (0..<3).reduce(0) { sum, i in
                    let gap = max(low[i] - center[i], 0, center[i] - high[i])
                    return sum + gap * gap
                }
            }
        }

        private var stacks: [Stack] = []

        /// 朝外是哪个方向
        private static let directions: [String: [Int]] = [
            "front": [0, -1, 0], "back": [0, 1, 0],
            "right": [-1, 0, 0], "left": [1, 0, 0],
            "up": [0, 0, 1], "down": [0, 0, -1]
        ]

        init(model: Model) {
            let parts = Dictionary(model.parts.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            for group in model.groups {
                guard let push = Self.directions[group.angle] else { continue }
                let points = group.partIds.compactMap { parts[$0] }.map { $0.voxelKeys.compactMap(Point.init(key:)) }
                let all = points.joined().map(\.vector)
                guard !all.isEmpty else { continue }
                let positions = points.filter { !$0.isEmpty }.map { Self.along(push, Self.center(of: $0)) }
                stacks.append(Stack(push: push, positions: Set(positions).sorted(),
                                    low: (0..<3).map { i in Double(all.map { $0[i] }.min() ?? 0) },
                                    high: (0..<3).map { i in Double(all.map { $0[i] }.max() ?? 0) }))
            }
        }

        func space(of points: [Point], projection: Projection, angle: String, shift: Int) -> PartSpace {
            let center = Self.center(of: points)
            let stack: Stack?
            if let push = Self.directions[angle] {
                stack = stacks.filter { $0.push == push }.min { $0.distance(to: center) < $1.distance(to: center) }
            } else {
                stack = stacks.min { $0.distance(to: center) < $1.distance(to: center) }
            }
            let push = stack?.push ?? [0, 0, 0]
            let axes = projection.axes(depth: points[0])
            return PartSpace(origin: [axes.origin[0] + shift, axes.origin[1], axes.origin[2]],
                             right: axes.right, down: axes.down, push: push,
                             level: stack?.level(at: Self.along(push, center)) ?? 0)
        }

        private static func center(of points: [Point]) -> [Double] {
            (0..<3).map { i in
                let values = points.map { $0.vector[i] }
                return Double((values.min() ?? 0) + (values.max() ?? 0)) / 2
            }
        }

        private static func along(_ push: [Int], _ point: [Double]) -> Double {
            zip(push, point).reduce(0) { $0 + Double($1.0) * $1.1 }
        }
    }

    // MARK: 认色号

    /// 作者标过的照标的来；没标的，取 MARD 实色里最接近的一个。
    ///
    /// 只在 A–H、M 这几个系列里找：网站就是这么配的。放开到全部色号，
    /// 纯白会配成 T1，橘粉色会配成卡卡的色号，跟图纸上印的对不上。
    private struct ColorMatcher {
        private let labels: [String: String]
        private let candidates: [(code: String, lab: LabColor)]

        init(labels: [String: String], colors: [BeadColor]) {
            self.labels = labels
            candidates = colors.compactMap { color in
                guard color.mardCode.range(of: #"^[A-HM]\d+$"#, options: .regularExpression) != nil,
                      let lab = GridCellSampler.lab(forHex: color.colorHex) else { return nil }
                return (color.mardCode, lab)
            }
        }

        func match(_ color: RGB) -> PartCellFill {
            if let label = labels["\(color.r),\(color.g),\(color.b)"]?.trimmingCharacters(in: .whitespaces) {
                return label.isEmpty ? .anyColor : .code(label.uppercased())
            }
            guard let lab = GridCellSampler.lab(forHex: color.hex),
                  let nearest = candidates.min(by: {
                      GridCellSampler.deltaE(lab, $0.lab) < GridCellSampler.deltaE(lab, $1.lab)
                  }) else { return .anyColor }
            return .code(nearest.code)
        }
    }

    // MARK: 文件格式

    private struct File: Decodable {
        let schemaVersion: Int
        let sourceFileName: String?
        let ownerQQ: String?
        let colorChart: ColorChart
        let models: [Model]
    }

    private struct ColorChart: Decodable {
        let paletteId: String
        let manualLabels: [[String]]
        let stitchModelOrder: [String]?
        let stitchGapCells: Int?
    }

    private struct Model: Decodable {
        let id: String
        let voxModel: VoxModel
        let parts: [Part]
        let groups: [Group]
        let layout: Layout
    }

    private struct VoxModel: Decodable {
        let voxels: [Voxel]
        let palette: [RGB]
    }

    private struct Voxel: Decodable {
        let x: Int, y: Int, z: Int, colorIndex: Int
    }

    private struct RGB: Decodable {
        let r: Int, g: Int, b: Int
        var hex: String { String(format: "%02X%02X%02X", r, g, b) }
    }

    private struct Part: Decodable {
        let id: String
        let name: String
        let voxelKeys: [String]
    }

    private struct Group: Decodable {
        let angle: String
        let order: Int
        let partIds: [String]
    }

    private struct Layout: Decodable {
        let parts: [Place]
    }

    private struct Place: Decodable {
        let partId: String
        let layoutX: Int, layoutY: Int, width: Int, height: Int
    }
}

// MARK: - 画图纸

/// JSON 里没有图，而组装、核对颜色、跟原图对照这几屏都要看图，所以照着零件画一张。
enum PatternSheetRenderer {
    /// 底色。不能用白色，白色是一种豆子（H2）。
    static let paperHex = "EAF6FB"
    private static let maxPixels = 36_000_000.0
    /// 每格最少画 4 个像素，再多就超过 `maxPixels` 了
    static let maxCells = Int(maxPixels) / 16

    private static func cellSide(cols: Int, rows: Int) -> CGFloat {
        let fitting = (maxPixels / Double(max(1, cols * rows))).squareRoot().rounded(.down)
        return CGFloat(min(24, max(4, fitting)))
    }

    static func pixelSize(cols: Int, rows: Int) -> CGSize {
        let side = cellSide(cols: cols, rows: rows)
        return CGSize(width: CGFloat(cols) * side, height: CGFloat(rows) * side)
    }

    static func png(of sheet: BeadPartsSheet) -> Data? {
        guard let calibration = sheet.calibration, calibration.isUsable else { return nil }
        let size = sheet.workingImageSize
        let side = size.width * CGFloat(calibration.cellWidth)
        // 同一个色号可能对应好几种相近的颜色，画用得最多的那种（调色板按用量从多到少排）
        var fills: [String: UIColor] = [:]
        for entry in sheet.palette {
            let key: String
            switch entry.role {
            case .code(let code): key = PartCellFill.code(code).groupKey
            case .anyColor: key = PartCellFill.anyColor.groupKey
            case .empty: continue
            }
            if fills[key] == nil { fills[key] = color(entry.hex) }
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            let cg = context.cgContext
            color(paperHex).setFill()
            cg.fill(CGRect(origin: .zero, size: size))

            var labels: [String: (text: NSAttributedString, size: CGSize)] = [:]
            for part in sheet.parts {
                guard let area = part.gridRect else { continue }
                let origin = CGPoint(x: (area.minX * size.width).rounded(), y: (area.minY * size.height).rounded())
                func isBead(_ row: Int, _ col: Int) -> Bool {
                    part.cells.indices.contains(row) && part.cells[row].indices.contains(col)
                        && part.cells[row][col].needsBead
                }
                let outline = CGMutablePath()
                for (r, row) in part.cells.enumerated() {
                    for (c, cell) in row.enumerated() where cell.needsBead {
                        let rect = CGRect(x: origin.x + CGFloat(c) * side, y: origin.y + CGFloat(r) * side,
                                          width: side, height: side)
                        let fill = fills[cell.groupKey] ?? .lightGray
                        fill.setFill()
                        cg.fill(rect)
                        UIColor(white: 0.35, alpha: 1).setStroke()
                        cg.stroke(rect, width: 1)
                        if case .code(let code) = cell, side >= 14 {
                            let label = labels[code] ?? {
                                let text = NSAttributedString(string: code, attributes: [
                                    .font: UIFont.systemFont(ofSize: side * 0.42, weight: .medium),
                                    .foregroundColor: isDark(fill) ? UIColor.white : UIColor.black
                                ])
                                return (text, text.size())
                            }()
                            labels[code] = label
                            label.text.draw(at: CGPoint(x: rect.midX - label.size.width / 2,
                                                        y: rect.midY - label.size.height / 2))
                        }
                        let edges: [(Bool, CGPoint, CGPoint)] = [
                            (isBead(r - 1, c), CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY)),
                            (isBead(r + 1, c), CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)),
                            (isBead(r, c - 1), CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.minX, y: rect.maxY)),
                            (isBead(r, c + 1), CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY))
                        ]
                        for (joined, from, to) in edges where !joined {
                            outline.move(to: from)
                            outline.addLine(to: to)
                        }
                    }
                }
                UIColor.black.setStroke()
                cg.setLineWidth(max(1, side * 0.12))
                cg.setLineCap(.square)
                cg.addPath(outline)
                cg.strokePath()
            }
            if let ownerQQ = sheet.ownerQQ {
                drawWatermark("QQ \(ownerQQ)", side: side, in: cg, size: size)
            }
        }
    }

    /// 图纸存成图片之后也要认得出是谁的，所以直接印进图里
    private static func drawWatermark(_ text: String, side: CGFloat, in cg: CGContext, size: CGSize) {
        let label = NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: side * 5, weight: .semibold),
            .foregroundColor: UIColor(white: 0.5, alpha: 0.16)
        ])
        let step = CGSize(width: label.size().width + side * 14, height: side * 22)
        let reach = hypot(size.width, size.height) / 2
        cg.saveGState()
        cg.translateBy(x: size.width / 2, y: size.height / 2)
        cg.rotate(by: -24 * .pi / 180)
        for y in stride(from: -reach, through: reach, by: step.height) {
            for x in stride(from: -reach, through: reach, by: step.width) {
                label.draw(at: CGPoint(x: x, y: y))
            }
        }
        cg.restoreGState()
    }

    private static func color(_ hex: String) -> UIColor {
        guard let rgb = GridCellSampler.rgbFromHex(hex) else { return .lightGray }
        return UIColor(red: rgb.r / 255, green: rgb.g / 255, blue: rgb.b / 255, alpha: 1)
    }

    private static func isDark(_ color: UIColor) -> Bool {
        var (r, g, b, a) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return 0.299 * r + 0.587 * g + 0.114 * b < 0.5
    }
}
