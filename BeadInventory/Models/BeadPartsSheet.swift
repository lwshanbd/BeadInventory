//
//  BeadPartsSheet.swift
//  BeadInventory
//
//  多零件模式（立体拼图图纸）- 数据模型
//
//  立体拼图的图纸是「一张大图上排着几十个互不相连的小零件」，跟单图纸模式
//  「整张图一个密密麻麻的大网格」不是一回事，所以另起一套模型，不复用
//  BeadPatternGrid。
//
//  ## 坐标约定
//
//  本文件里所有几何量都是**归一化 (0~1)、相对零件所在那一张图纸（`BeadPart.page`）左上角**的，和
//  `GridCorners` 一致。理由：图纸会被降采样之后再分析（原图动辄十几 MB），
//  存像素值就得跟着记「当时是哪个分辨率」，换一次分析分辨率全部作废。
//  `workingImageSize` 记着当时那张图多大，供以后校验用（见该字段的注释）。
//

import Foundation
import CoreGraphics

// MARK: - 格子内容

/// 一格里放什么。三态，缺一不可：
/// - `.empty`    这一格没有豆子（零件中间的镂空、或者零件之外的背景）
/// - `.anyColor` 图例标成「任意色」的区域 —— 有豆子，但用哪个色号由用户自己定
/// - `.code`     具体色号（按所在 sheet 的 `colorSystem` 解释）
///
/// 「任意色」和「空」在图纸上都是浅色一片，肉眼就容易混，算法更容易混。
/// 所以这两者不靠猜：用户在「底色和任意色」那一屏点图指认（见 `PartsBaseColorStepView`），
/// 逐格分类只是把已确认的结论套上去。
enum PartCellFill: Codable, Equatable, Sendable {
    case empty
    case anyColor
    case code(String)

    /// 用户限定了只用录入的色号，而这一格跟哪个都差得远，等他自己定色号。算一颗豆子。
    /// 存成一个特别的色号而不是新的 case：旧版 App 读不了新 case，会把整份图纸当成坏的。
    static let unidentified = PartCellFill.code("未识别")

    /// 是否需要真的放一颗豆子（`.empty` 之外都要）
    var needsBead: Bool {
        if case .empty = self { return false }
        return true
    }
}

// MARK: - 全局网格标定

/// 一张图纸只有**一张网格**：同一张图上的零件是从同一张像素画上切下来的，
/// 格子多大、格线在哪，整张图是同一个答案。这个类型就是那个答案。
/// 零件分在好几张图纸上时一张一份，见 `BeadPartsSheet.pageCalibrations`。
///
/// ## 为什么连「格线在哪」也是全局的
///
/// 之前这里只有格距，格线位置由每个零件自己的 bbox 均分。结果就是用户抱怨的那件事：
/// 「一个零件对齐了，换一个又对不上」—— bbox 是连通域外沿，带一圈抗锯齿毛边，
/// 每个零件毛边多少不一样，均分出来的线自然一个零件一个样。用户于是得一个一个重新对，
/// 而这些零件在原图上明明共用同一批格线。
///
/// 现在格线是一条条铺满整张图纸的直线：竖线在 `originX + k · cellWidth`，
/// 横线在 `originY + k · cellHeight`。零件只是"这张网格上的一块矩形区域"，
/// 由 `PartsGrid` 把它吸到最近的格线上。用户调一次，全图跟着变。
struct PartsGridCalibration: Codable, Equatable, Sendable {
    /// 一格的宽 / 高，占整张图宽 / 高的比例
    var cellWidth: Double
    var cellHeight: Double
    /// 任意一条竖格线 / 横格线的位置（归一化，相对整张图纸）。
    /// 取哪一条无所谓 —— 网格是无限铺开的，差一整格是同一张网格。
    var originX: Double
    var originY: Double

    init(cellWidth: Double, cellHeight: Double, originX: Double = 0, originY: Double = 0) {
        self.cellWidth = cellWidth
        self.cellHeight = cellHeight
        self.originX = originX
        self.originY = originY
    }

    // 全局格线是后加的字段。老数据（只有格距）解码时补 0 —— 0 也是一条合法的格线，
    // 用户进「量格子」那屏会立刻被自动对齐refit 掉。合成的 init(from:) 遇到缺字段会直接抛，
    // 所以这里必须手写。
    private enum CodingKeys: String, CodingKey {
        case cellWidth, cellHeight, originX, originY
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cellWidth = try c.decode(Double.self, forKey: .cellWidth)
        cellHeight = try c.decode(Double.self, forKey: .cellHeight)
        originX = try c.decodeIfPresent(Double.self, forKey: .originX) ?? 0
        originY = try c.decodeIfPresent(Double.self, forKey: .originY) ?? 0
    }

    var isUsable: Bool { cellWidth > 0 && cellHeight > 0 }

    /// 把一个横坐标吸到最近的竖格线上
    func snappedX(_ x: Double) -> Double {
        guard cellWidth > 0 else { return x }
        return originX + ((x - originX) / cellWidth).rounded() * cellWidth
    }

    /// 把一个纵坐标吸到最近的横格线上
    func snappedY(_ y: Double) -> Double {
        guard cellHeight > 0 else { return y }
        return originY + ((y - originY) / cellHeight).rounded() * cellHeight
    }
}

/// 网格上的一格。行列从 `PartsGridCalibration` 记的那两条格线数起，可以是负的。
struct SheetCell: Hashable, Sendable {
    var row: Int
    var col: Int
}

extension PartsGridCalibration {
    /// 图纸上这一点落在哪一格
    func cell(at point: CGPoint) -> SheetCell {
        SheetCell(row: Int(((Double(point.y) - originY) / cellHeight).rounded(.down)),
                  col: Int(((Double(point.x) - originX) / cellWidth).rounded(.down)))
    }

    func center(of cell: SheetCell) -> CGPoint {
        CGPoint(x: originX + (Double(cell.col) + 0.5) * cellWidth, y: originY + (Double(cell.row) + 0.5) * cellHeight)
    }

    /// 从左上那一格到右下那一格围成的一块（归一化）
    func rect(from first: SheetCell, to last: SheetCell) -> CGRect {
        CGRect(x: originX + Double(first.col) * cellWidth, y: originY + Double(first.row) * cellHeight,
               width: Double(last.col - first.col + 1) * cellWidth, height: Double(last.row - first.row + 1) * cellHeight)
    }
}

// MARK: - 零件在全局网格上占的那块

/// 某个零件落在全局网格上的整数格区域。
///
/// 四条边都吸到最近的格线上：零件的真实边界本来就在格线上，
/// bbox 那一圈抗锯齿毛边（最多也就三分之一格）会被吸回去。
struct PartsGrid: Equatable {
    var rect: CGRect
    var rows: Int
    var cols: Int

    init(rect: CGRect, rows: Int, cols: Int) {
        self.rect = rect
        self.rows = rows
        self.cols = cols
    }

    init(covering bounds: CGRect, calibration: PartsGridCalibration) {
        guard calibration.isUsable else {
            rect = bounds; rows = 1; cols = 1
            return
        }
        let cw = CGFloat(calibration.cellWidth)
        let ch = CGFloat(calibration.cellHeight)
        let x0 = CGFloat(calibration.snappedX(Double(bounds.minX)))
        let y0 = CGFloat(calibration.snappedY(Double(bounds.minY)))
        cols = max(1, min(400, Int(((bounds.maxX - x0) / cw).rounded())))
        rows = max(1, min(400, Int(((bounds.maxY - y0) / ch).rounded())))
        rect = CGRect(x: x0, y: y0, width: CGFloat(cols) * cw, height: CGFloat(rows) * ch)
    }
}

// MARK: - 零件

struct BeadPart: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    /// 用户起的名字（「左前腿」）。nil = 用自动编号。
    ///
    /// 刻意不在创建时就把「零件 3」写死进去：删掉一个零件之后，写死的名字会跟
    /// 清单上的序号对不上，用户得挨个改名。名字留空、序号由列表位置现算，
    /// 怎么增删都不会错位。
    var customName: String?
    /// 检测时记下的第几行（0-based）。**清单顺序不读它**，按框的位置现算（见 `PartsListStepView.ordered`）：
    /// 补框、拆开、合并出来的零件没有可靠的行号。留着这个字段是为了老存档能解码。
    var rowBand: Int
    /// 归一化 bbox（相对它所在那一张图纸，见 `page`）。第 1 步的产物，第 2 步标定后会 snap 到格边。
    var bounds: CGRect

    // 以下是第 2 步（网格对齐 + 颜色识别）的产物，第 1 步一律为空。

    /// 网格实际覆盖的范围（归一化）。**不等于 `bounds`**：
    /// bounds 是连通域外沿，带一圈抗锯齿毛边；这个是把它的四条边吸到全局格线上之后
    /// 得到的真正的 rows × cols 格区域（见 `PartsGrid`）。
    /// nil 表示还没对齐过，此时退回用 bounds。
    var gridRect: CGRect?
    var rows: Int
    var cols: Int
    /// `[row][col]`。没识别过时是空数组 —— 判断「有没有识别过」用 `hasCells`。
    var cells: [[PartCellFill]]

    /// 用户在「量格子」那屏亲手点过「对齐了」。
    ///
    /// 点过之后这个零件的网格就锁住：之后再改格距、再按自动对齐，都只作用在还没确认过的
    /// 零件上，不回头动它。图纸上的零件是各画各的，用户一个一个对过来，对好的那几个不该
    /// 因为后面调了一下又被推走 —— 那样他永远收敛不了。
    ///
    /// **Optional 是为了老数据**：合成的 `init(from:)` 对 Optional 用 decodeIfPresent，
    /// 缺字段解出 nil（等于没确认过）；写成非 Optional 的 Bool 会让所有存量图纸解码直接抛。
    var gridConfirmed: Bool?

    /// 这是一个插件。
    ///
    /// 立体拼豆的图纸上有一类零件不是成品的一部分：它们插在别的零件之间，把整个立体
    /// 结构撑住（榫卯里那个榫）。这类零件用户会想跟其它零件分开拼 —— 所以**自动排版时**
    /// 它们单独占板，不跟别的零件混在一块板上（见 `PartsBoardPacker`）。
    /// 用户亲手把它点到别的板上不拦：那是他看着板号按下去的，见 `BoardPartsKind.mixed`。
    ///
    /// 图上看不出来：插件和普通零件都是一块像素画，「这块是用来插的」只写在图纸的
    /// 说明里、或者干脆只在拼过的人脑子里。所以这件事只能由用户指认，不猜。
    ///
    /// **Optional 是为了老数据**（理由同 `gridConfirmed`）。
    var isConnector: Bool?

    /// 用户给这个零件起的分组名。自动排版时同一组的零件摆在一起，不跟别的组同板。
    ///
    /// 跟 `isConnector` 只会有一个：两个都管「排到哪块板上」。改分组一律走 `setGroup`，
    /// 读分组一律问 `group`，不要直接看这两个字段。
    /// 有哪些分组不单独存，从零件身上收（见 `BoardPartsGroup.customNames`）：没有零件用的分组自然就没了。
    ///
    /// **Optional 是为了老数据**（理由同 `gridConfirmed`）。
    var boardGroup: String?

    /// 这个零件一共要拼几份。nil = 一份。
    ///
    /// **记在零件上，不去数板上摆了几份。** 板上的摆放随时会少：重排时放不下、格子被擦空
    /// 被体检摘掉、用户自己取下一份先不拼。份数要是从板上反推，这几种情况都会让多拼的那份
    /// 一声不响地没掉 —— 少拼一个零件、少扣一份豆子，而屏幕上一个字都不会提。
    ///
    /// 扣多少颗豆子按它算（见 `PartsSheetUsage`）。哪几份是镜像的不在这儿，那是每份
    /// 摆在板上的事，记在 `PartPlacement.mirrored` 上；还没摆的看 `mirrorsCopy`。
    ///
    /// **Optional 是为了老数据**（理由同 `gridConfirmed`）。
    var copies: Int?

    /// 复制出来的那份要镜像。在「量格子」或零件清单点「镜像复制」时记下，那时候板子多半还没排，
    /// 没有摆放可记。排板时按它决定还没摆的那份翻不翻（见 `PartsBoardPacker.missingMirrors`）；
    /// 摆上板之后以那一份的 `PartPlacement.mirrored` 为准，在板上翻过会写回这里
    /// （见 `PartCopyEdit.syncMirrors`）。
    ///
    /// **Optional 是为了老数据**（理由同 `gridConfirmed`）。
    var mirrorsCopy: Bool?

    /// 原来那份在板上是翻过来的。有人照图纸的镜像拼，整块板点过「镜像」，这时翻过来的才是原件，
    /// 没翻的反而是复制出来的。取消复制、关掉镜像时靠它认出该留哪一份。只有一份时恒为 nil。
    ///
    /// **Optional 是为了老数据**（理由同 `gridConfirmed`）。
    var originalMirrored: Bool?

    /// 这个零件在第几张图纸上（从 0 数）。`bounds`、`gridRect` 都是相对**那一张**图归一化的。
    ///
    /// 一个作品的零件可能分在好几张图上（识别时「追加图纸」）。每张图单独存、单独显示，
    /// 从来不拼成一张：拼成长图的话用户对零件时看到的就是手机上一长条，根本没法看。
    ///
    /// **Optional 是为了老数据**：没有这个字段的都只有一张图，就是第 0 张。
    /// 别的地方一律读 `pageIndex`，不要自己判 nil。
    var page: Int?

    /// 用户亲手删掉的格子，存 `row * cols + col`。删掉的格子在 `cells` 里就是 `.empty`，
    /// 别的地方（扣减、摆板、高亮）照常当空格处理，不用认这个字段。
    ///
    /// 只有核对颜色那屏认它：「空」那一组**不再列出这些格子**。
    /// 两个零件的框叠在一起时，同一颗豆子会被两边各算一遍。用户把多出来的那份擦掉，
    /// 以前它会落进「空」那一组 —— 那一格在图纸上明明有颜色，用户以为是判错了，
    /// 又把它改回色号，重复的那一颗就又回来了。用户删掉的东西，不该再拿回来让他核对一遍。
    ///
    /// **只认 `cells` 里确实是 `.empty` 的格子**（见 `isDeleted`）。往一格里写色号的地方
    /// 不用记得把它从这里摘掉：写了色号，这一格自然就不算删掉的。
    /// 凡是整片重写 `cells` 的地方，这份都得跟着清掉（重新判色、判不出颜色时写空格子）。
    /// 只把 `cells` 清空、等着重判的地方可以不管：格子空了，`isDeleted` 一律返回 false。
    ///
    /// **Optional 是为了老数据**（理由同 `gridConfirmed`）。
    var deletedCells: Set<Int>?

    /// 框里哪几格是这个零件的豆子，分区对齐模式用。切零件时认出来的；用户在零件清单里改过的，
    /// 就是他定的那几格（见 `PartsCellEdit`）。一行一个字符串，一格一个字符，
    /// 见 `maskBead` / `maskBlank` / `maskOther` / `maskOpen`。零件挨得近时框会叠在一起，光有框说不清哪几格是它的。
    ///
    /// 改框、挪格线的地方要把它清掉，判色前由 `PartsSheetGrid.fillMissingMasks` 按新格子补。
    /// 补的时候按图重认，用户改过的形状就没了，所以 `handShaped` 的零件能不清就不清。
    /// 别直接读它，读 `maskCells`。
    /// nil = 多零件模式的零件，或者还没补上、一颗豆子都没认出来的。**Optional 是为了老数据**（理由同 `gridConfirmed`）。
    var beadMask: [String]?

    /// 占哪几格是用户在零件清单里改过的（合并、拆分、补零件、编辑格子，见 `PartsCellEdit`）。
    /// 回「分区对齐」挪了网格会从头切零件，改过的就没了，有这种零件时要先问一句。
    /// **Optional 是为了老数据**（理由同 `gridConfirmed`）。
    var handShaped: Bool?

    /// 这个零件在立体作品里的位置，给 3D 视图用。只有网站导入的零件有，见 `PartSpace`。
    /// 按格子算出来的：改框、挪格线、合并的地方要跟 `beadMask` 一起清掉，清掉后不在 3D 里显示。
    /// **Optional 是为了老数据**（理由同 `gridConfirmed`）。
    var space: PartSpace?

    static let maskBead: Character = "1"
    static let maskBlank: Character = "0"
    /// 是豆子，但属于框里的另一个零件
    static let maskOther: Character = "2"
    /// 归这个零件，但有没有豆子还不知道：合并时外框里空着的格子。判色时逐格看颜色，像底色的才是空白。
    /// 判色之前当成它的格子。
    static let maskOpen: Character = "3"

    static func isOwn(_ mark: Character) -> Bool { mark == maskBead || mark == maskOpen }

    /// 跟现在的格子对得上的 `beadMask`，`[行][列]`
    var maskCells: [[Character]]? {
        guard gridRect != nil, let beadMask, beadMask.count == rows,
              beadMask.allSatisfy({ $0.count == cols }) else { return nil }
        return beadMask.map(Array.init)
    }

    /// 框里肯定不是它的豆子的格子：从零件外面连进来的底色，和别的零件的豆子。`[行][列]`，true = 是。
    ///
    /// 合并时归进来的格子也不算，判成空的要让用户看得到。
    /// 被它的豆子围住的空白不算：图上同样的小方格，切零件时可能有的认成豆子、有的认成空，
    /// 得留着让用户核对。斜着挨到外面的也算围住。
    /// 没有 `beadMask` 时返回 nil：多零件模式的零件，和一颗豆子都没认出来的。
    ///
    /// 核对颜色那屏每次刷新都要问一遍，所以按字节比，不走 `maskCells`（逐个拆字符慢得多）。
    var outsideCells: [[Bool]]? {
        guard gridRect != nil, let beadMask, beadMask.count == rows,
              let bead = Self.maskBead.asciiValue, let other = Self.maskOther.asciiValue,
              let open = Self.maskOpen.asciiValue else { return nil }
        let mask = beadMask.map { Array($0.utf8) }
        guard mask.allSatisfy({ $0.count == cols }) else { return nil }
        var outside = mask.map { $0.map { $0 == other } }
        var seen = mask.map { $0.map { $0 == bead || $0 == open } }
        var queue: [(r: Int, c: Int)] = []
        func visit(_ r: Int, _ c: Int) {
            guard r >= 0, r < rows, c >= 0, c < cols, !seen[r][c] else { return }
            seen[r][c] = true
            outside[r][c] = true
            queue.append((r, c))
        }
        for r in 0..<rows { visit(r, 0); visit(r, cols - 1) }
        for c in 0..<cols { visit(0, c); visit(rows - 1, c) }
        while let (r, c) = queue.popLast() {
            visit(r - 1, c); visit(r + 1, c); visit(r, c - 1); visit(r, c + 1)
        }
        return outside
    }

    /// 框里属于别的零件的格子，记成「用户删掉的」：它们在图上有颜色，
    /// 放进核对页的「空」里会被当成判错。
    var cellsOfOtherParts: Set<Int>? {
        guard let mask = maskCells else { return nil }
        let found = mask.indices.flatMap { r in
            mask[r].indices.filter { mask[r][$0] == Self.maskOther }.map { r * cols + $0 }
        }
        return found.isEmpty ? nil : Set(found)
    }

    /// 哪几格是它的豆子，`[行][列]`。判过色就看颜色（用户可能擦过、补过），没判过看 `beadMask`。
    /// 两样都没有时返回 nil。
    var ownCells: [[Bool]]? {
        if hasCells { return cells.map { $0.map(\.needsBead) } }
        return maskCells?.map { $0.map(Self.isOwn) }
    }

    /// 图纸上这一点是不是这个零件的豆子
    func hasMaskedBead(at point: CGPoint) -> Bool {
        guard let rect = gridRect, rect.contains(point), rows > 0, cols > 0, let beadMask,
              beadMask.count == rows else { return false }
        let r = min(rows - 1, Int((point.y - rect.minY) / rect.height * CGFloat(rows)))
        let c = min(cols - 1, Int((point.x - rect.minX) / rect.width * CGFloat(cols)))
        return Array(beadMask[r]).indices.contains(c) && Self.isOwn(Array(beadMask[r])[c])
    }

    /// 跟另一个零件有没有同一颗豆子。框叠在一起不算：圆环里套着小零件是正常的。
    func sharesBeads(with other: BeadPart) -> Bool {
        guard let rect = gridRect, rect.intersects(other.bounds), let mine = maskCells, let theirs = other.maskCells else { return false }
        for r in theirs.indices {
            for c in theirs[r].indices where Self.isOwn(theirs[r][c]) {
                let cell = other.cellRect(row: r, col: c)
                let row = Int(((cell.midY - rect.minY) / rect.height * CGFloat(rows)).rounded(.down))
                let col = Int(((cell.midX - rect.minX) / rect.width * CGFloat(cols)).rounded(.down))
                if mine.indices.contains(row), mine[row].indices.contains(col), Self.isOwn(mine[row][col]) { return true }
            }
        }
        return false
    }

    init(
        id: UUID = UUID(),
        customName: String? = nil,
        rowBand: Int,
        bounds: CGRect,
        gridRect: CGRect? = nil,
        rows: Int = 0,
        cols: Int = 0,
        cells: [[PartCellFill]] = [],
        gridConfirmed: Bool? = nil,
        isConnector: Bool? = nil,
        copies: Int? = nil,
        page: Int? = nil
    ) {
        self.id = id
        self.customName = customName
        self.rowBand = rowBand
        self.bounds = bounds
        self.gridRect = gridRect
        self.rows = rows
        self.cols = cols
        self.cells = cells
        self.gridConfirmed = gridConfirmed
        self.isConnector = isConnector
        self.copies = copies
        self.page = page
    }

    var hasCells: Bool { !cells.isEmpty }

    /// 用户亲手确认过这个零件的网格
    var isGridConfirmed: Bool { gridConfirmed == true }

    /// 用户把这个零件标成了插件
    var isConnectorPart: Bool { isConnector == true }

    /// 排拼豆板时算哪一组
    var group: BoardPartsGroup {
        if isConnectorPart { return .connector }
        if let boardGroup, !boardGroup.isEmpty { return .custom(boardGroup) }
        return .regular
    }

    /// 换组。缺省值一律写回 nil，不让每张图纸的 JSON 白长一截。
    mutating func setGroup(_ group: BoardPartsGroup) {
        isConnector = group == .connector ? true : nil
        if case .custom(let name) = group { boardGroup = name } else { boardGroup = nil }
    }

    /// 要拼几份。「一份」有 nil 和 1 两种存法，别的地方一律问这里，不要自己判 `copies`。
    var copyCount: Int { max(1, copies ?? 1) }

    var isOriginalMirrored: Bool { originalMirrored == true }

    /// 在第几张图纸上。见 `page`。
    var pageIndex: Int { page ?? 0 }

    /// 这个零件落在全局网格上的那块区域。全图共用一张网格，所以这里不带任何
    /// 「这个零件自己的」参数 —— 换个零件看，格线还是那批格线。
    func grid(for calibration: PartsGridCalibration) -> PartsGrid {
        PartsGrid(covering: bounds, calibration: calibration)
    }

    /// 第 (row, col) 格在整张图里的归一化矩形。均分的是 `gridRect`（四条边吸到全局格线之后的），
    /// 没对齐过时退回 `bounds`。
    func cellRect(row: Int, col: Int) -> CGRect {
        guard rows > 0, cols > 0 else { return .zero }
        let area = gridRect ?? bounds
        let w = area.width / CGFloat(cols)
        let h = area.height / CGFloat(rows)
        return CGRect(x: area.minX + CGFloat(col) * w,
                      y: area.minY + CGFloat(row) * h,
                      width: w, height: h)
    }

    /// 列表里显示的名字。`order` 是它在清单里的位置（0-based）。
    func displayName(order: Int) -> String {
        if let customName, !customName.trimmingCharacters(in: .whitespaces).isEmpty {
            return customName
        }
        return String(localized: "零件 \(order + 1)")
    }

    /// 需要放豆子的格数（识别过才有意义）
    var beadCount: Int {
        cells.reduce(0) { $0 + $1.filter(\.needsBead).count }
    }

    /// 这一格是用户删掉的。见 `deletedCells`。
    func isDeleted(row: Int, col: Int) -> Bool {
        guard let deletedCells, !deletedCells.isEmpty,
              row >= 0, row < cells.count, col >= 0, col < cells[row].count,
              cells[row][col] == .empty else { return false }
        return deletedCells.contains(row * cols + col)
    }

    /// 记下 / 撤掉「这一格是用户删掉的」。只动标记，格子里装什么由调用方自己写。
    mutating func setDeleted(_ deleted: Bool, row: Int, col: Int) {
        guard row >= 0, col >= 0, col < cols else { return }
        let index = row * cols + col
        var set = deletedCells ?? []
        if deleted { set.insert(index) } else { set.remove(index) }
        deletedCells = set.isEmpty ? nil : set
    }
}

// MARK: - 立体位置

/// 零件的第 (row, col) 格在立体作品里的位置是 `origin + right * col + down * row`。
/// 坐标沿用网站模型的 `[x, y, z]`：z 朝上，y 小的一侧是正面。
struct PartSpace: Codable, Equatable, Sendable {
    var origin: [Int]
    var right: [Int]
    var down: [Int]
    /// 拉开间距时往哪个方向挪
    var push: [Int]
    /// 从里往外数第几层，拉开时挪 `push * level * 间距`。插件夹在两层之间，所以不一定是整数。
    var level: Double
}

// MARK: - 图纸调色板

/// 从图纸上聚出来的一种颜色，以及用户认定它代表什么。
///
/// 这一层的意义：把「图纸上的某个 RGB」和「色号 / 任意色 / 空」的对应关系
/// **一次性确认清楚**，后面几万个格子的分类就只是在这十几个已知颜色里取最近的，
/// 不用再去几百色的色库里赌。用户改一条，所有用到这个颜色的格子跟着改。
struct PartsPaletteEntry: Identifiable, Codable, Equatable, Sendable {
    enum Role: Codable, Equatable, Sendable {
        /// 具体色号（按 sheet 的 colorSystem 解释）
        case code(String)
        /// 图例里的「任意色」
        case anyColor
        /// 不是豆子：零件中间的镂空 / 背景
        case empty
    }

    var id: UUID
    /// 聚类中心颜色，`RRGGBB`（不带 #）
    var hex: String
    /// 这个颜色在零件区里占的像素比例，用来排序 + 帮用户判断「这是主色还是杂色」
    var pixelShare: Double
    var role: Role
    /// 自动匹色号时的 Lab 距离。越大越不可信，UI 上据此提示用户「这条看一眼」。
    /// 用户手动改过之后置 nil（不再是自动结果）。
    var matchDeltaE: Double?

    init(
        id: UUID = UUID(),
        hex: String,
        pixelShare: Double,
        role: Role,
        matchDeltaE: Double? = nil
    ) {
        self.id = id
        self.hex = hex
        self.pixelShare = pixelShare
        self.role = role
        self.matchDeltaE = matchDeltaE
    }
}

// MARK: - 整张图纸

/// 一个项目的多零件图纸数据。与 ProjectRecord 一对一，
/// 存在 `SDProjectRecord.partsSheetData`（JSON）。
struct BeadPartsSheet: Codable, Equatable, Sendable {
    /// 用户圈的零件区（排除掉顶部色号表、底部装配图），归一化
    var roi: CGRect
    /// 做分析时那张图的尺寸（像素）。存下来是为了以后能判断「换的这张图跟当初分析的
    /// 不是一个宽高比」—— 目前只是记着，还没有哪一屏读它。
    var workingImageSize: CGSize
    var colorSystem: ColorSystem
    var parts: [BeadPart]
    var palette: [PartsPaletteEntry]
    /// 第 2 步的产物，第 1 步为 nil。第 0 张图纸的那份，别的几张见 `pageCalibrations`。
    var calibration: PartsGridCalibration?
    /// 有好几张图纸时，每张各自的零件区和格子标定（下标就是第几张）。
    ///
    /// 必须一张一份：标定是相对那一张图归一化的，两张图大小不一样，同一个「一格占宽度的 2%」
    /// 放到另一张上就不是一格了。第 0 张同时也写进 `roi` / `calibration`，老代码和老数据照旧能读。
    /// nil = 只有一张。
    var pageROIs: [CGRect]?
    var pageCalibrations: [PartsGridCalibration?]?
    /// 任意色的格子扣到哪个色号上（自定义色号的色号，或者 mardCode）。
    /// 目前没有哪个界面会写它，恒为 nil，这时扣到 `PartsSheetUsage.anyColorCode` 上。
    var anyColorCode: String?
    /// 用户在图上指认的**底色**（`RRGGBB`）。每张图纸底色都不一样，
    /// 不先摘出去，那一大片空白会被硬套到最近的色号上。nil = 还没指认，判色时自己猜。
    var emptyHex: String?
    /// 用户在图上指认的**任意色**（`RRGGBB`）。这个猜不出来 ——
    /// 它在图上就是一种普通豆子，「代表任意色」只写在色号表那一行字里。
    var anyColorHex: String?
    /// 判色时只在 `legendUsage` 的色号里选，不去全色库找。nil = 没开。
    /// Optional 是为了老数据（理由见 `boards`）。
    var legendOnly: Bool?
    /// 零件摆在拼豆板上的位置。最后一步的产物，之前的步骤都是 nil。
    ///
    /// 刻意用 Optional 而不是 `[PartsBoard] = []`：合成的 `init(from:)` 不认
    /// 属性默认值，缺字段一律抛错 —— 那样所有存量图纸一进来就解不出来。
    /// Optional 缺字段解成 nil，老数据照常打得开。
    var boards: [PartsBoard]?
    /// `boards` 是按哪一档松紧排出来的。
    ///
    /// 必须跟着图纸走，不能只当成一个 App 设置：拖动校验用的松紧要是跟当初排版用的
    /// 对不上，用户会撞见一块「自己排出来的样子、自己却拖不回去」的板。
    /// 同样是 Optional（理由见 `boards`）；老图纸解出 nil —— 当年只有一种排法，
    /// 那一档现在叫 `BoardSpacing.tight`。
    var boardSpacing: BoardSpacing?
    /// 扫描那步 AI 读色号表读出来的用量，原样留一份。
    ///
    /// 计划的豆子用量会被核对完的格子颗数换掉（见 `PartsSheetUsage`），可核对页还要拿
    /// AI 读的数当参照：「认出 X 颗 / 图纸写 Y 颗」里的 Y、选色盘里优先列出的颜色、
    /// 重新判色时的图例，都得是图纸上印的那份。不另存的话，一换掉 Y 就永远等于 X，
    /// 判错了也看不出来。第一次进多零件模式时从计划里拷过来，用户之后在计划里补的色号会加进来
    /// （`InventoryManager.legendUsage(of:sheet:)`）。
    ///
    /// Optional 是为了老数据（理由见 `boards`）。
    var legendUsage: [BeadUsage]?
    /// 上一次把计划用量换成格子颗数时，格子里各色号是多少颗（`PartCellFill.groupKey` → 颗数，
    /// 已经乘过每个零件要拼几份）。
    ///
    /// 这个数没变就不再动计划：用户在计划详情里手调过的数（比如某色多备几颗），
    /// 不能因为他又进来看了一眼就被盖掉。格子改了、或者复制 / 少拼了一份，才重新同步。
    var syncedCellCounts: [String: Int]?
    /// 组装模式里勾成「已组装」的零件。几十个零件分几个晚上粘，下次进来要知道还剩哪些。
    ///
    /// 记的是零件不是摆放：组装时用户点的是图纸上那一块，一个零件拼两份也只有一个框。
    /// 写入时已按现有零件过滤，读的时候也跟现有零件再对一遍。
    /// Optional 是为了老数据（理由见 `boards`）。
    var assembledPartIds: [UUID]?
    /// **老字段，不再写入新值。** 拼完时间现在记在 `SDProjectRecord.patternFinishedAt`。
    ///
    /// 早先的版本把「拼完了」记在这里。这份数据每走一步就整份写回，
    /// 另一台设备刚点的拼完会被这台设备手里的旧值盖掉，所以挪走了。
    /// 留着它只为读出老数据：概况拿它兜底，打开流程时搬到项目上（见 `PatternFinishLoader`）。
    /// 还没搬成功时流程存进度会原样带回去，「移回正在拼」时清掉。
    var finishedAt: Date?
    /// 「分区对齐模式」里每张图纸分的区和各自的网格，下标 = 第几张。nil = 这份是多零件模式做的。
    /// 两种模式共用这一列，靠它认出是谁的，见 `PartsSheetFlowView` 头注释。
    /// Optional 是为了老数据（理由见 `boards`）。
    var sheetZones: [[PartsGridBlock]]?
    var isSheetAligned: Bool { sheetZones != nil }
    /// 现有零件是照哪些分区切出来的。只有改了分区、还没重切就存盘时才有，nil = 跟 `sheetZones` 一样。
    /// 不分开记的话，下次打开会以为新圈进来的地方已经切过了。
    var appliedZones: [[PartsGridBlock]]?
    /// 从网站下载这份图纸的人的 QQ 号，画水印用（见 `PatternWatermark`）。
    /// 有值就是网站图纸：备份里只留豆子用量，不留图纸（见 `BackupArchiveWriter`）。
    /// nil = 用户自己扫描的图纸。Optional 也是为了老数据（理由见 `boards`）。
    var ownerQQ: String?
    var lastUpdatedAt: Date

    /// 只从存档里取 `ownerQQ`。别的设备用更新的版本写的数据，整份解可能解不开，
    /// 那时也得认得出这是网站图纸，不然水印会丢、图纸会被写进备份。
    static func ownerQQ(in data: Data?) -> String? {
        struct Owner: Decodable { let ownerQQ: String? }
        guard let data else { return nil }
        do {
            return try JSONDecoder().decode(Owner.self, from: data).ownerQQ
        } catch {
            AppLogger.shared.error("PartsSheet", "owner_decode_failed", metadata: ["error": "\(error)"])
            return nil
        }
    }

    init(
        roi: CGRect,
        workingImageSize: CGSize,
        colorSystem: ColorSystem,
        parts: [BeadPart] = [],
        palette: [PartsPaletteEntry] = [],
        calibration: PartsGridCalibration? = nil,
        anyColorCode: String? = nil,
        emptyHex: String? = nil,
        anyColorHex: String? = nil,
        boards: [PartsBoard]? = nil,
        boardSpacing: BoardSpacing? = nil,
        legendUsage: [BeadUsage]? = nil,
        syncedCellCounts: [String: Int]? = nil,
        lastUpdatedAt: Date = Date()
    ) {
        self.roi = roi
        self.workingImageSize = workingImageSize
        self.colorSystem = colorSystem
        self.parts = parts
        self.palette = palette
        self.calibration = calibration
        self.anyColorCode = anyColorCode
        self.emptyHex = emptyHex
        self.anyColorHex = anyColorHex
        self.boards = boards
        self.boardSpacing = boardSpacing
        self.legendUsage = legendUsage
        self.syncedCellCounts = syncedCellCounts
        self.lastUpdatedAt = lastUpdatedAt
    }

}
