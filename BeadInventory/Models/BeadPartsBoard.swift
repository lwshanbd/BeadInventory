//
//  BeadPartsBoard.swift
//  BeadInventory
//
//  多零件模式 · 拼豆板
//
//  前面几步的产物是「五十几个零件，每个零件哪一格是什么色号」。但人拼的时候
//  手上是一块**固定格数的拼豆板**，一块放不下就分几次烫。所以还差最后一层：
//  这些零件分别摆在第几块板的第几格。
//
//  ## 为什么零件之间必须空格
//
//  拼豆是要拿熨斗烫的，挨着的两颗豆子烫完就连成一片。两个零件在板上贴着放，
//  烫完得拿剪刀分开 —— 那一刀下去边缘就毁了。所以这里的「放得下」不是
//  「豆子不重叠」，而是**任意两个零件的豆子之间至少隔一格**（斜着挨着也算挨着，
//  拼豆板上斜角的两颗豆子是碰得到的）。
//
//  一格是**底线**，不是唯一答案：剪刀下得开不开、板子拿在手上顺不顺手，
//  这是买了什么剪刀、拼多大件的人自己知道的事。所以留多宽由用户选，
//  见 `BoardSpacing` —— 但没有「零间距」这一档：贴着摆当然摆得下，
//  只是烫完连成一片、那一刀下去边缘就毁了。
//
//  ## 坐标约定
//
//  板上的一切都是整数格：`PartPlacement.col/row` 是零件那张 `cells` 矩阵的
//  左上角落在板上的第几格。注意 `cells` 四周通常还带着一圈空白（它是从图纸上
//  切下来的矩形），所以真正占地方的是**去掉空白之后**的那一块，见 `PartFootprint`。
//

import Foundation

// MARK: - 板子尺寸

/// 一块板多少格。用户手上是哪一种由他自己选，不做检测也不做推荐 ——
/// 这是买板子时就定好的事实，不是算法能猜的东西。
///
/// `presets` 只是几个常见规格，**不是全集**：长方形的板、几块并起来当一整块用的拼台、
/// 买到的杂牌板，格数都不在这几个里。所以格数还可以自己填（见 `customRange` 和
/// `BoardSizeCustomSheet`），填过的记在 `recentsKey` 那份偏好里（写用 `remember`、
/// 读用 `decodeList`），下次在菜单里直接点。
struct BeadBoardSize: Hashable, Sendable, Identifiable {
    var cols: Int
    var rows: Int

    var id: String { "\(cols)x\(rows)" }
    var label: String { "\(cols) × \(rows)" }

    /// 按这个尺寸排的东西投到一块 `cols` × `rows` 的豆板上：比豆板小、又放得进去时返回自己，
    /// 一样大或者放不下返回 nil。
    func inset(cols: Int, rows: Int) -> BeadBoardSize? {
        guard self.cols <= cols, self.rows <= rows, self.cols < cols || self.rows < rows else { return nil }
        return self
    }

    static let presets: [BeadBoardSize] = [
        BeadBoardSize(cols: 50, rows: 50),
        BeadBoardSize(cols: 52, rows: 52),
        BeadBoardSize(cols: 75, rows: 75),
        BeadBoardSize(cols: 78, rows: 78),
        BeadBoardSize(cols: 100, rows: 100),
        BeadBoardSize(cols: 104, rows: 104)
    ]

    /// 自己填的格数收在这个范围里。
    ///
    /// 下界是 5：输入框里手一抖打出个 `1` 是常事，而一块 1 × 1 的板什么都放不下 ——
    /// `PartsBoardPacker.placeOne` 在放不下时压根不新建板，用户得到的是「排了 0 块板、
    /// N 个零件没摆下」一屏空状态。上界 300 不是物理极限，是「再大就不是一块板了」：
    /// 市面上最大的一块是 104 格，几块拼台并起来当整块算也就一两百格。
    ///
    /// **这条只管手填那一屏。** 派生出来的板不受它管，也不该受 —— 外屏没内容时的
    /// 占位板是 1 × 1（`BoardExternalDisplay`），单图纸模式把整张图纸当一块板投，
    /// 列数直接来自图纸（可以超过 300）。所以这里不做成构造时的硬不变量。
    static let customRange = 5...300

    var isValidCustom: Bool {
        BeadBoardSize.customRange.contains(cols) && BeadBoardSize.customRange.contains(rows)
    }

    var isPreset: Bool { BeadBoardSize.presets.contains(self) }

    // MARK: - 自己填过的那几块板

    // 用户手上是哪几块板，是买板子时就定好的事实，不属于任何一张图纸 ——
    // 所以存在 `@AppStorage` 里（一行 `"60x40,29x29"`），跟着人走，不进 BeadPartsSheet。
    // 认不出的段直接丢掉：这份偏好坏了最多是菜单里少一项，不该把人卡在这儿。

    /// 三处挑板子的菜单读的是同一份偏好。key 写死在各自文件里的话，打错一个字母
    /// 不报错也不崩，只是用户在投影仪那屏填的板在拼豆板那屏点不到 —— 看起来像没记住。
    static let recentsKey = "boardCustomSizes"

    static func decodeList(_ raw: String) -> [BeadBoardSize] {
        raw.split(separator: ",").compactMap { chunk in
            let parts = chunk.split(separator: "x")
            guard parts.count == 2,
                  let cols = Int(parts[0]), let rows = Int(parts[1]) else { return nil }
            let size = BeadBoardSize(cols: cols, rows: rows)
            return size.isValidCustom ? size : nil
        }
    }

    /// 只给 `remember` 用 —— 别处直接写这份偏好就绕过了「最多三块 / 不重复 / 不记常见规格」。
    private static func encodeList(_ sizes: [BeadBoardSize]) -> String {
        sizes.map(\.id).joined(separator: ",")
    }

    /// 把刚用上的这块记到最前面，最多留三块。已经在列表里的会挪到最前，不会重复。
    ///
    /// 只留三块是因为这是个菜单里的快捷入口，不是一份清单 —— 手上真有第四块板的人，
    /// 再填一次也就两下的事，而一串记不清哪个是哪个的数字反而让常用那块更难找。
    ///
    /// 常见规格原样返回、不记：菜单里本来就有它，记了等于同一块板列两遍。越界的同理。
    /// 所以调用方不用自己先判断，尺寸真正生效的地方调一下就行。
    static func remember(_ size: BeadBoardSize, in raw: String) -> String {
        guard size.isValidCustom, !size.isPreset else { return raw }
        var list = decodeList(raw).filter { $0 != size }
        list.insert(size, at: 0)
        return encodeList(Array(list.prefix(3)))
    }
}

// MARK: - 摆得多松

/// 零件之间、以及零件跟板子边缘之间留多宽。
///
/// 三档不是三个算法参数，是三种**动手时的打算**：一块板多塞几个，还是留出下剪刀
/// 和拿板子的余地。所以名字和说明都按「手上会不一样在哪儿」写，不写格数以外的东西。
///
/// 为什么最紧的一档仍然是一格：烫的时候挨着的豆子会连成一片（见文件头），
/// 「零间距」不是一个更省地方的选项，是一个拼完得报废的选项。
///
/// **加第四档之前先看这里**：`rawValue` 会跟着图纸存进 `BeadPartsSheet`，而
/// `BackupManager` 是带着图纸原始字节跨设备走的。合成的 Decodable 遇到不认识的
/// rawValue 会**抛**（不像 `@AppStorage` 那样退回默认值），一抛就是整张图纸解不出来
/// —— 用户丢的是零件和色号，不是一个装饰性字段。真要加，得先给这个字段写个
/// 认不出就当 nil 的自定义 `init(from:)`。
enum BoardSpacing: String, CaseIterable, Codable, Sendable, Identifiable {
    /// 零件之间空一格，板子边上也用满 —— 一块板放得最多。
    case tight
    /// 零件之间空一格，板子最外面一圈留空。
    case standard
    /// 零件之间空两格，板子最外面一圈也留空。
    case loose

    var id: String { rawValue }

    /// 两个零件的豆子之间至少空几格
    var gap: Int {
        switch self {
        case .tight, .standard: return 1
        case .loose: return 2
        }
    }

    /// 板子四周留几行/几列不放豆子
    var margin: Int {
        switch self {
        case .tight: return 0
        case .standard, .loose: return 1
        }
    }

    var label: String {
        switch self {
        case .tight: return String(localized: "紧凑")
        case .standard: return String(localized: "默认")
        case .loose: return String(localized: "宽松")
        }
    }

    /// 菜单里跟在名字后面的一句话。说的是选了它板子上会变成什么样，不是它怎么算的。
    var detail: String {
        switch self {
        case .tight: return String(localized: "零件之间空一格，板边也用满，一块板放得最多")
        case .standard: return String(localized: "零件之间空一格，板子最外面一圈留空")
        case .loose: return String(localized: "零件之间空两格，板子最外面一圈留空")
        }
    }
}

// MARK: - 按什么次序上板

/// 自动排版时零件按什么次序摆到板上。
///
/// 两种排法排出来的板都合法 —— 间距判定是同一份 `BoardOccupancy.canPlace`，
/// 差别只有一个：**同一块板上的号是不是连着的一段**。省板的那种是先大后小往空位里塞，
/// 排出来 3 号可能在第 1 块板的右下角、17 号在第 3 块板的正中间；照着图纸一个一个
/// 找零件的人，每找一个都要把**每一块板**都扫一遍。按编号那种只用扫一块。
///
/// 按编号那种**不保证板内从 1 顺着数下来**（小零件会插回前面剩的缝里，见
/// `PartsBoardPacker.numberedPack`）—— 那是拿来换板数的，别当成 bug 改回去。
///
/// 这是**用户的偏好，不跟着图纸存**：它只影响自动排的那一下，排完就变成板上的坐标了，
/// 之后拖动、校验、体检都跟它无关。`BoardSpacing` 不一样 —— 那一档排完还要拿去校验
/// 拖动，所以必须跟着图纸走。
///
/// 代价是没有任何地方记得住「眼前这几块板当初是按什么排的」，所以菜单上那个勾说的是
/// 「下次自动排按哪种来」。别拿加 `Codable` 去补这件事：`@AppStorage` 认不出 rawValue
/// 是退回默认档，合成的 `Decodable` 是**抛** —— 同样加一档新排法，前者代价是一个偏好被
/// 重置，后者代价是整张图纸打不开（见 `BoardSpacing` 那段「加第四档之前先看这里」）。
/// 真要让板子记住自己是怎么排的，该在图纸里另存一个字段，而不是给这个枚举加 Codable。
enum BoardLayout: String, CaseIterable, Sendable, Identifiable {
    /// 先大后小往空位里塞，两种扫法比一比谁开的板少。
    case compact
    /// 按传进来的次序（也就是零件在清单里的次序）一块板一块板地装，号相近的装在一块板上。
    case numbered

    var id: String { rawValue }

    var label: String {
        switch self {
        case .compact: return String(localized: "最少板子")
        case .numbered: return String(localized: "零件编号")
        }
    }

    /// 菜单里跟在名字后面的一句话。说的是选了它板子上会变成什么样。
    var detail: String {
        switch self {
        case .compact: return String(localized: "大件小件混着排，用掉的板子最少")
        case .numbered: return String(localized: "号相近的零件排在同一块板上，可能多用几块板")
        }
    }
}

// MARK: - 一个零件摆在板上

struct PartPlacement: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var partId: UUID
    /// 零件 `cells` 矩阵左上角在板上的格坐标
    var col: Int
    var row: Int
    /// 顺时针转了几个 90°（0~3）。拼豆转 90° 拼出来是一样的，
    /// 细长的零件竖着放不下、横着放得下时全靠它。
    var turns: Int
    /// 左右翻过来摆。跟转向不一样，镜像拼出来是**另一个零件**：图纸上只画了左耳，
    /// 右耳就是它的镜像。形状是先在零件自己的方向上翻、再转 `turns` 次
    /// （实现见 `BeadPart.footprint(turns:mirrored:)`）。界面上那个「镜像」按钮翻的是
    /// **板上看到的**左右，换算见 `PartsBoardStepView.reorientSelected`。
    ///
    /// 只读：外面改朝向一律新造一个摆放。留着 `var` 的话「没翻」会有 nil 和 false 两种存法，
    /// 而 `PartPlacement` 是 `Equatable` —— 两种存法不相等，拿它比「板子改没改」就会误判。
    ///
    /// **Optional 是为了老数据**：合成的 `init(from:)` 对 Optional 用 decodeIfPresent，
    /// 缺字段解出 nil（等于没翻）；写成非 Optional 的 Bool 会让所有存量图纸解码直接抛。
    private(set) var mirrored: Bool?

    init(id: UUID = UUID(), partId: UUID, col: Int, row: Int, turns: Int = 0, mirrored: Bool = false) {
        self.id = id
        self.partId = partId
        self.col = col
        self.row = row
        // 转 4 次等于没转，所以只有 0~3 有意义。这里就归一化掉：
        // 形状缓存是拿 turns 当键的，留着 4 的话同一个朝向会被当成两种形状白算一遍。
        self.turns = ((turns % 4) + 4) % 4
        // 没翻存 nil，理由同 `BeadPart.isConnector`：缺省就是没翻，存个 false 只会让 JSON 白长一截
        self.mirrored = mirrored ? true : nil
    }

    var isMirrored: Bool { mirrored == true }
}

// MARK: - 一块板

struct PartsBoard: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var cols: Int
    var rows: Int
    var placements: [PartPlacement]
    /// 这块板上哪些色号已经拼完了。key 是色号（`PartCellFill.groupKey`），
    /// value 是**按下「已完成」那一刻，这块板上这个色号有多少颗**。
    ///
    /// 记颗数而不是只记一个「拼过了」：板上的格子随时能擦 / 补（`PartCellBrushView`），
    /// 补进来三颗 H7 之后那个勾还挂着的话，用户照着勾把它跳过去，正好漏掉那三颗 ——
    /// 而这个标记本来就是为了防漏。颗数对不上就当没标记过：`pruneDoneColors(matching:)`
    /// 会把这条记录**删掉**，不是遮住 —— 遮住的话颗数哪天绕回原值，勾就自己回来了。
    ///
    /// 颗数是个便宜的指纹，**持平的改动它认不出来**：擦掉三颗 H7、又在别处补三颗 H7，
    /// 或者一格 H7 换成 A1、同时一格 A1 换成 H7 —— 总数没变，勾留着。这是记颗数换来的，
    /// 不是漏了；真要认出来，存的得是格子集合的指纹而不是一个数。
    ///
    /// 跟着板走，不是跟着零件走：同一个色号在第 1 块板上拼完了，第 2 块板上还没拼。
    ///
    /// 刻意用 Optional（理由同 `BeadPartsSheet.boards`）：合成的 `init(from:)` 不认
    /// 属性默认值，缺字段一律抛错 —— 存量图纸会整份打不开。
    var doneColors: [String: Int]?

    init(id: UUID = UUID(), size: BeadBoardSize, placements: [PartPlacement] = [],
         doneColors: [String: Int]? = nil) {
        self.id = id
        self.cols = size.cols
        self.rows = size.rows
        self.placements = placements
        self.doneColors = doneColors
    }

    var size: BeadBoardSize { BeadBoardSize(cols: cols, rows: rows) }

    // MARK: - 这个色拼完了

    /// 这个色号在这块板上算不算已经拼完。`count` 传板上现在有多少颗。
    func isColorDone(_ key: String, count: Int) -> Bool {
        doneColors?[key] == count
    }

    mutating func markColorDone(_ key: String, count: Int) {
        var next = doneColors ?? [:]
        next[key] = count
        doneColors = next
    }

    mutating func clearColorDone(_ key: String) {
        guard var next = doneColors else { return }
        next.removeValue(forKey: key)
        doneColors = next.isEmpty ? nil : next
    }

    /// 跟板上现在的颗数对不上的标记，一律作废。`counts` 传这块板现在每个色号有多少颗。
    ///
    /// **要的是删掉，不是遮住。** `isColorDone` 那句相等判断只管这一帧显不显示；标记本身
    /// 留在数据里的话，颗数绕回原值那一刻勾就自己回来了：H7 拼完打勾（12 颗）→ 擦掉一格
    /// （11 颗，勾消失）→ 又在别处补一格（12 颗）→ 勾回来了，可那颗新的用户根本没按上去，
    /// 照着勾跳过去正好漏一色。而这份标记跟着整张图纸落盘，这条潜伏记录会跨天跨启动一直留着。
    ///
    /// 代价是零件挪去别的板再挪回来、颗数临时变一下又变回来，勾都得重打一次。两个方向的
    /// 代价不对等：误报「没完成」只是多核对一遍，误报「已完成」是拆板重拼，所以偏保守这边。
    mutating func pruneDoneColors(matching counts: [String: Int]) {
        guard let current = doneColors else { return }
        let kept = current.filter { counts[$0.key] == $0.value }
        doneColors = kept.isEmpty ? nil : kept
    }
}

// MARK: - 在板子之外增减份数

/// 「量格子」和零件清单对复制出来的那份做的事。这两屏看不见板子，但用户可能是排完板又退回来的，
/// 所以零件和板上的摆放要一起改：只改零件的话，板上会多摆一份、或者镜像没跟着变，
/// 而多摆的那份不算进要扣的豆子。
enum PartCopyEdit {
    case addMirrored
    case setMirrored(Bool)
    case remove

    /// 复制出来的那份现在是不是镜像的。板上已经有一正一反就算；
    /// 没有的话，还有份没摆时看零件上记的，全摆上了就不算。
    static func isCopyMirrored(_ part: BeadPart, boards: [PartsBoard]) -> Bool {
        let placed = placedMirrors(of: part.id, in: boards)
        if Set(placed).count == 2 { return true }
        return placed.count < part.copyCount && part.mirrorsCopy == true
    }

    static func placedMirrors(of partId: UUID, in boards: [PartsBoard]) -> [Bool] {
        boards.flatMap(\.placements).filter { $0.partId == partId }.map(\.isMirrored)
    }

    /// 在拼豆板那屏翻过、复制过、或者少拼了一份之后，把零件上记的镜像情况跟板上对齐。
    /// `before` 是动之前板上那几份翻没翻。
    ///
    /// 不对齐的话，用户在板上亲手翻正的那份，取下再摆又会自己翻回去。
    static func syncMirrors(of part: inout BeadPart, before: [Bool], boards: [PartsBoard]) {
        guard part.copyCount > 1 else {
            part.mirrorsCopy = nil
            part.originalMirrored = nil
            return
        }
        let after = placedMirrors(of: part.id, in: boards)
        let kinds = Set(after)
        if !before.isEmpty, after == before.map({ !$0 }) {
            // 板上这几份一起翻了（整板镜像）：原件也翻了
            part.originalMirrored = part.isOriginalMirrored ? nil : true
        } else if kinds.count == 2, Set(before).count == 1 {
            // 本来朝向一样，翻了其中一份：没动的算原件
            part.originalMirrored = before[0] ? true : nil
        }
        // 还有份没摆时，那份翻不翻只有零件上记着，不能拿板上的盖掉
        guard after.count >= part.copyCount else { return }
        part.mirrorsCopy = kinds.count == 2 ? true : nil
        if kinds.count == 1 { part.originalMirrored = after[0] ? true : nil }
    }

    /// 板上翻过来之后可能跟旁边的零件挨上，这里不管：进拼豆板那屏时
    /// `PartsBoardRepair` 有空位就挪开并告诉用户，挪不开就留在原地标红。
    func apply(to part: inout BeadPart, boards: inout [PartsBoard]) {
        let placed = Self.placedMirrors(of: part.id, in: boards)
        switch self {
        case .addMirrored:
            // 原来那份可能在板上翻过，记下来，之后才认得出哪份是原件
            if part.copyCount == 1 { part.originalMirrored = placed.first == true ? true : nil }
            part.copies = part.copyCount + 1
            part.mirrorsCopy = true

        case .setMirrored(let on):
            let original = part.isOriginalMirrored
            part.mirrorsCopy = on ? true : nil
            if !on {
                Self.replacePlacements(of: part, in: &boards) { _ in original }
            } else if placed.count >= part.copyCount, Set(placed).count == 1 {
                // 都摆上了而且朝向一样：翻最后那份
                Self.replacePlacements(of: part, in: &boards) {
                    $0 == placed.count - 1 ? !placed[$0] : placed[$0]
                }
                part.originalMirrored = placed[0] ? true : nil
            }

        case .remove:
            guard part.copyCount > 1 else { return }
            let next = part.copyCount - 1
            // 全摆上了而朝向都一样时，哪份都是原件。老图纸没记过原件的朝向，看板上的才准
            let original = placed.count >= part.copyCount && Set(placed).count == 1
                ? placed[0] : part.isOriginalMirrored
            part.copies = next > 1 ? next : nil
            if placed.count > next {
                // 先摘跟原件朝向相反的那份，没有就摘最后一份
                let all = boards.flatMap(\.placements).filter { $0.partId == part.id }
                if let victim = all.last(where: { $0.isMirrored != original }) ?? all.last {
                    for index in boards.indices {
                        boards[index].placements.removeAll { $0.id == victim.id }
                    }
                }
            }
            // 只剩一份时它得是原件的朝向。用户可能先在板上取下了原件，留着的是镜像那份
            if next == 1 { Self.replacePlacements(of: part, in: &boards) { _ in original } }
            Self.syncMirrors(of: &part, before: [], boards: boards)
        }
    }

    /// `mirrored` 的参数是第几份，按板子顺序数，跟 `placedMirrors` 一致。
    private static func replacePlacements(
        of part: BeadPart, in boards: inout [PartsBoard], mirrored: (Int) -> Bool
    ) {
        let keys = Set(part.cells.joined().filter(\.needsBead).map(\.groupKey))
        var order = 0
        for b in boards.indices {
            for p in boards[b].placements.indices where boards[b].placements[p].partId == part.id {
                let old = boards[b].placements[p]
                let flag = mirrored(order)
                order += 1
                guard flag != old.isMirrored else { continue }
                // 零件左右留白不一样时，翻过来豆子会偏到另一边，挪回原来那块地方
                let before = part.footprint(for: old)
                let after = part.footprint(turns: old.turns, mirrored: flag)
                let shifts = !before.isEmpty && !after.isEmpty
                boards[b].placements[p] = PartPlacement(
                    id: old.id, partId: old.partId,
                    col: old.col + (shifts ? before.minCol - after.minCol : 0),
                    row: old.row + (shifts ? before.minRow - after.minRow : 0),
                    turns: old.turns, mirrored: flag
                )
                // 颗数没变，进板子那屏时认不出来，得在这里清。只动了这一个零件，
                // 所以只清它用到的色号（同 `PartsBoardStepView.clearDoneColors`）。
                // 格子等着重判时不知道用了哪些色号，只能整块清
                if keys.isEmpty {
                    boards[b].doneColors = nil
                } else {
                    for key in keys { boards[b].clearColorDone(key) }
                }
            }
        }
    }
}

// MARK: - 一块板上摆的是哪一组零件

/// 排拼豆板时零件算哪一组。不同组的零件不摆在同一块板上（见 `PartsBoardPacker.pack`）。
enum BoardPartsGroup: Hashable, Sendable {
    /// 没分组的
    case regular
    /// 插件（见 `BeadPart.isConnector`）
    case connector
    /// 用户自己起名的分组（见 `BeadPart.boardGroup`）
    case custom(String)

    /// 这批零件用到的自定义分组，按第一次出现的次序
    static func customNames(in parts: [BeadPart]) -> [String] {
        var names: [String] = []
        for part in parts {
            if case .custom(let name) = part.group, !names.contains(name) { names.append(name) }
        }
        return names
    }
}

/// 不同组的零件要分开摆，所以自动排版之前得先知道「这块板现在归谁」。
///
/// **不给 `PartsBoard` 存这么一个字段**：板上摆的东西一直在变（放上去、拿下来、
/// 整块清空、重排），存字段就得在每一处改动之后记得同步它，漏一处就是一块
/// 标着「插件板」、上面却躺着普通零件的板。从摆放现算的结论不会过期。
enum BoardPartsKind: Sendable, Equatable {
    /// 还什么都没摆，哪组都能上
    case empty
    /// 只有这一组
    case only(BoardPartsGroup)
    /// 这几组混在同一块板上。来源有两条：用户自己把别组零件点上去的；
    /// 板排好之后零件才换了组。都是用户的东西，不能替他推翻
    /// （重排会清掉手动挪过的位置和已完成标记），所以只是由界面说一句，见
    /// `PartsBoardStepView.hasMixedBoard`。
    case mixed(Set<BoardPartsGroup>)

    /// 这块板收不收这一组的零件
    ///
    /// **混装板照收板上已经有的那几组**：它已经混了，再放一个进去用户并不多失去什么，重排一次全都回来。
    /// 板上没有的组不收，不然混的组越来越多。
    /// 拒收才是真的有代价 —— 那块板会从此退出「优先填入现有板」，用户看到的是凭空
    /// 多开几块板、而它明明还空着一半，屏幕上没有一个字解释得了。多一块板 = 多烫一次。
    func accepts(_ group: BoardPartsGroup) -> Bool {
        switch self {
        case .empty: return true
        case .mixed(let own): return own.contains(group)
        case .only(let own): return own == group
        }
    }
}

extension PartsBoard {
    /// 这块板上现在摆的是哪一组零件。`groups` 里查不到的算没分组。
    func partsKind(groups: [UUID: BoardPartsGroup]) -> BoardPartsKind {
        let found = Set(placements.map { groups[$0.partId] ?? .regular })
        guard let first = found.first else { return .empty }
        return found.count == 1 ? .only(first) : .mixed(found)
    }
}

// MARK: - 色号条的顺序

/// 色号条 / 色号列表的排序规则 —— 判色、拼板、投影、补格子四处共用这一份。
///
/// **颗数一样时必须有一个说得死的次序。** 只写「颗数从多到少」的话，几个颗数相同的
/// 色号谁前谁后由字典的遍历顺序决定：改一格色号、翻一块板、重进一次这一屏，它们的
/// 相对位置就换一次。而用户是照着这条色号条一个一个抓豆子拼的 —— 两个色号前后一换，
/// 他会以为后面那个已经拼过，直接跳过去，那一板就漏了一个色，得拆开重拼。
///
/// 并列时按色号本身排，并且用 `localizedStandardCompare`：H7 在 H10 前面
///（纯字典序会把 H10 排到 H7 前面，色号条上看着就是乱的）。
enum BeadColorTally {
    /// 颗数多的在前；一样多时按色号排。
    static func precedes(_ lhs: (key: String, count: Int), _ rhs: (key: String, count: Int)) -> Bool {
        if lhs.count != rhs.count { return lhs.count > rhs.count }
        return lhs.key.localizedStandardCompare(rhs.key) == .orderedAscending
    }

    /// 把「色号 → 颗数」按上面这条规矩排成一条。
    static func ordered(_ counts: [String: Int]) -> [(key: String, count: Int)] {
        counts.map { (key: $0.key, count: $0.value) }.sorted { precedes($0, $1) }
    }
}

// MARK: - 零件转向之后长什么样

extension PartCellFill {
    /// 同一类格子的共用标识。色号用色号本身，空和任意色用两个不会跟色号撞的名字。
    var groupKey: String {
        switch self {
        case .empty: return "#empty"
        case .anyColor: return "#any"
        case .code(let code): return code
        }
    }

    /// `groupKey` 写在界面上的样子
    static func label(forKey key: String) -> String {
        switch key {
        case empty.groupKey: return String(localized: "空")
        case anyColor.groupKey: return String(localized: "任意色")
        case unidentified.groupKey: return String(localized: "未识别")
        default: return key
        }
    }
}

/// 一个零件（转过若干次之后）在板上真正占的那一块。
///
/// `cells` 是从图纸上按矩形切下来的，四周多半带着一圈背景空白。摆板子时要是按
/// 整个矩形算，零件之间会凭空多出好几格的缝，一块板少放好几个零件。所以这里
/// 把有豆子的格子单独拎出来（`beads`），并记下它们相对矩形原点的偏移范围。
struct PartFootprint: Sendable {
    struct Bead: Sendable {
        let col: Int
        let row: Int
        /// 这颗豆子是什么色号（或任意色），画板子时按它取颜色
        let key: String
    }

    let beads: [Bead]
    /// 有豆子的那一块相对 `cells` 原点的偏移和大小
    let minCol: Int
    let minRow: Int
    let width: Int
    let height: Int
    /// 哪些格有豆子。画轮廓时要判断「这一边外面还是不是自己」，
    /// 一个零件上千颗豆子，逐颗去数组里找会卡。
    private let occupied: Set<Int>

    var isEmpty: Bool { beads.isEmpty }

    /// 这一格（相对 `cells` 原点）是不是自己的豆子
    func hasBead(col: Int, row: Int) -> Bool {
        // 负坐标是常态（描轮廓要问「上面一格是不是自己」，板上点选也会算出负的相对坐标），
        // 而 key 的位移编码把 -1 编成 65535，跟第 65535 行撞。零件的格子不可能是负的，直接挡掉。
        guard col >= 0, row >= 0 else { return false }
        return occupied.contains(Self.key(col: col, row: row))
    }

    private static func key(col: Int, row: Int) -> Int { (col << 16) | (row & 0xFFFF) }

    init(cells: [[PartCellFill]]) {
        var beads: [Bead] = []
        var occupied: Set<Int> = []
        var minC = Int.max, minR = Int.max, maxC = Int.min, maxR = Int.min
        for (r, row) in cells.enumerated() {
            for (c, cell) in row.enumerated() where cell.needsBead {
                beads.append(Bead(col: c, row: r, key: cell.groupKey))
                occupied.insert(Self.key(col: c, row: r))
                minC = min(minC, c); maxC = max(maxC, c)
                minR = min(minR, r); maxR = max(maxR, r)
            }
        }
        self.beads = beads
        self.occupied = occupied
        if beads.isEmpty {
            minCol = 0; minRow = 0; width = 0; height = 0
        } else {
            minCol = minC; minRow = minR
            width = maxC - minC + 1
            height = maxR - minR + 1
        }
    }
}

extension BeadPart {
    /// 顺时针转 `turns` 个 90° 之后的格子内容
    func rotatedCells(turns: Int) -> [[PartCellFill]] {
        var result = cells
        for _ in 0..<((turns % 4) + 4) % 4 {
            result = Self.rotatedOnce(result)
        }
        return result
    }

    private static func rotatedOnce(_ matrix: [[PartCellFill]]) -> [[PartCellFill]] {
        guard let first = matrix.first else { return matrix }
        let rows = matrix.count
        let cols = first.count
        var out = Array(repeating: Array(repeating: PartCellFill.empty, count: rows), count: cols)
        for r in 0..<rows {
            for c in 0..<min(cols, matrix[r].count) {
                out[c][rows - 1 - r] = matrix[r][c]
            }
        }
        return out
    }

    /// 先左右翻（`mirrored`），再顺时针转 `turns` 个 90° 之后的形状
    func footprint(turns: Int, mirrored: Bool = false) -> PartFootprint {
        guard mirrored else { return PartFootprint(cells: rotatedCells(turns: turns)) }
        var flipped = self
        flipped.cells = cells.map { Array($0.reversed()) }
        return PartFootprint(cells: flipped.rotatedCells(turns: turns))
    }

    /// 这个零件按某个摆放的朝向摆在板上的形状。板上所有「这块占哪几格」都该走这里，
    /// 漏传镜像的话，判定用的形状跟画出来的对不上，两个零件会贴着摆上去。
    func footprint(for placement: PartPlacement) -> PartFootprint {
        footprint(turns: placement.turns, mirrored: placement.isMirrored)
    }
}

// MARK: - 板上哪些格被占了

/// 板子的占位表。存的不是「有豆子」，而是「**不能再放豆子**」——
/// 每颗豆子连同它周围 `spacing.gap` 圈（含斜角）都记上，这样「放得下」直接查表就行，
/// 空格子的规矩自然而然被满足（见文件头）。
///
/// 边上要留的那一圈也是这么处理的：建表时就把它标成「占了」。这样「放得下吗」
/// 只有 `canPlace` 一处判定，自动排、点零件条落位、拖动校验全都走它 ——
/// 少判一处就是一条能钻的缝，而钻进去的后果要等用户拼到那儿才发现。
///
/// （`firstFit` 和 `centerFit` 的扫描范围、`blockedByEdge`、`PartsBoardRepair.offendingPlacements`、
/// `PartsBoardPacker.recenter` 各有一份 margin 算术：两个为了少扫、一个为了分辨失败原因、
/// 一个为了一次扫完整块板、一个为了算居中该挪多少格。前三处不参与判定；后两处一个参与判定，
/// 一个**直接产出落盘的坐标**（算错了零件就压进留边，而那一处没有任何下游会发现）。
/// margin 要是哪天不再是 0/1，这五处一起改。）
struct BoardOccupancy: Sendable {
    let cols: Int
    let rows: Int
    let spacing: BoardSpacing
    private var blocked: [Bool]

    /// 板子上真正能放豆子的范围（去掉四周留边之后）
    var usableCols: Int { cols - 2 * spacing.margin }
    var usableRows: Int { rows - 2 * spacing.margin }

    init(cols: Int, rows: Int, spacing: BoardSpacing) {
        self.cols = max(1, cols)
        self.rows = max(1, rows)
        self.spacing = spacing
        blocked = Array(repeating: false, count: self.cols * self.rows)

        let margin = spacing.margin
        guard margin > 0 else { return }
        for r in 0..<self.rows {
            for c in 0..<self.cols
            where r < margin || c < margin || r >= self.rows - margin || c >= self.cols - margin {
                blocked[r * self.cols + c] = true
            }
        }
    }

    /// 零件矩阵左上角放在 (col, row) 时，豆子是不是都落在可用范围内、且都不挨着别的零件
    func canPlace(_ footprint: PartFootprint, col: Int, row: Int) -> Bool {
        guard !footprint.isEmpty else { return false }
        for bead in footprint.beads {
            let c = col + bead.col
            let r = row + bead.row
            guard c >= 0, r >= 0, c < cols, r < rows else { return false }
            if blocked[r * cols + c] { return false }
        }
        return true
    }

    /// 放不下是因为顶到了板子的边（板外，或者边上留的那一圈），而不是挨着了别的零件。
    /// 两种情况下用户该做的事完全不同 —— 一个是「往里挪」，一个是「先挪开别的」，
    /// 所以拖动失败时得分得清，不能都甩一句「这儿放不下」。
    func blockedByEdge(_ footprint: PartFootprint, col: Int, row: Int) -> Bool {
        let margin = spacing.margin
        for bead in footprint.beads {
            let c = col + bead.col
            let r = row + bead.row
            if c < margin || r < margin || c >= cols - margin || r >= rows - margin { return true }
        }
        return false
    }

    mutating func add(_ footprint: PartFootprint, col: Int, row: Int) {
        let gap = spacing.gap
        for bead in footprint.beads {
            for dr in -gap...gap {
                for dc in -gap...gap {
                    let c = col + bead.col + dc
                    let r = row + bead.row + dr
                    guard c >= 0, r >= 0, c < cols, r < rows else { continue }
                    blocked[r * cols + c] = true
                }
            }
        }
    }
}

// MARK: - 板上摆位的体检

/// 走一遍所有板子，把已经不成立的摆位挑出来、能修的就地修好。
///
/// ## 为什么需要它
///
/// 摆位是在**当时那个零件形状**下算出来的合法位置。零件的格子后来还能改（擦掉 / 补上），
/// 而改格子的入口有两个：拼豆板那屏（改完就在眼前），和核对颜色那屏（改完人还在别的屏，
/// 板子在后台被悄悄推翻）。少了这一遍，第二条路上补出来的格子会让两个零件贴上，
/// **而贴着的零件烫完连成一片，那一刀下去边缘就毁了**（见文件头）—— 用户是在熨斗底下
/// 发现的，那时候豆子已经摆完了。
///
/// 所以判定只写这一份，谁都不要各写各的：拼豆板进屏时跑一遍（把别处改出来的问题兜住），
/// 改完格子再跑一遍（同一遍，全量 —— 一块板五十个零件也就几毫秒，不值得为「只查一个」
/// 再写一条会跟这条漂移的路）。
///
/// ## 三种结果，对应三种不同的话
///
///   拿下来  这个零件一颗豆子都不剩了（或者零件本身已经不在图纸上了）。留着是一个
///           画不出来、点不到、也拿不下来的幽灵摆位，只会让板头那句
///           「摆了 27 个零件」多算一个。
///   挪走    原地放不下，但同一块板上还有空地。挪过去，然后**说一句**（还报名字，
///           只挪了一个的时候）—— 位置是用户自己摆的，动了他的东西必须让他知道。
///   挪不动  这块板上哪儿都放不下（`firstFit` 只在同一块板里找）。**留在原地**，
///           由界面显式标出来（描红边 + 常驻提示 + 拦「完成」）：悄悄拿下来的话，
///           用户刚补完一格零件就从板上消失了；而一声不响留着，等于让他照着一块
///           拼出来会粘连的板去烫。这一类不进返回值 —— 它是板子**当下**的状态，
///           随时用 `offendingPlacements(in:)` 问，别缓存。
enum PartsBoardRepair {
    struct Outcome: Equatable {
        /// 挪到别处去了的零件
        var moved: [UUID] = []
        /// 一颗豆子都不剩、已经拿下来的零件
        var removed: [UUID] = []
        /// 板上已经没有对应零件、被当成孤儿清掉的摆放（对应的零件 id）。
        /// 跟 `removed` 分开，是因为对用户说的话不一样：那种「回核对页补格子」找得回来，
        /// 这种找不回来 —— 零件本身已经不在图纸上了。
        var orphaned: [UUID] = []

        var isEmpty: Bool { moved.isEmpty && removed.isEmpty && orphaned.isEmpty }
    }

    /// 把板子修到合法，并报告改了什么。
    ///
    /// **不报告「还挨着的有哪些」** —— 那是板子**当下**的状态，不是这一次调用干了什么。
    /// 早先它也在返回值里，调用方顺手把它缓存进 @State，然后用户一拖一转一重排，
    /// 缓存就开始骗人：红的还红着、「完成」还拦着，而板子明明已经好了。
    /// 要问「现在还有谁站不住」，随时调 `offendingPlacements(in:)`，它不改任何东西。
    @discardableResult
    static func repair(
        boards: inout [PartsBoard],
        parts: [BeadPart],
        spacing: BoardSpacing
    ) -> Outcome {
        var outcome = Outcome()
        let byId = Dictionary(parts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        for index in boards.indices {
            // 1. 空零件、以及已经不存在的零件，先拿下来
            boards[index].placements.removeAll { placement in
                guard let part = byId[placement.partId] else {
                    outcome.orphaned.append(placement.partId)
                    return true
                }
                guard part.footprint(for: placement).isEmpty else { return false }
                outcome.removed.append(placement.partId)
                return true
            }

            // 2. 剩下的挑出真正站不住的那几个
            for offender in offendingPlacements(in: boards[index], parts: parts, spacing: spacing) {
                guard let slot = boards[index].placements.firstIndex(where: { $0.id == offender }),
                      let part = byId[boards[index].placements[slot].partId] else { continue }
                let placement = boards[index].placements[slot]
                let footprint = part.footprint(for: placement)
                let occupancy = PartsBoardPacker.occupancy(of: boards[index], parts: parts,
                                                           spacing: spacing, ignoring: placement.id)
                // 前一个零件挪走之后这个可能自己就合法了，所以每次都重新问一遍
                if occupancy.canPlace(footprint, col: placement.col, row: placement.row) { continue }
                // 挪得动就挪。挪不动就留在原地 —— 悄悄拿下来的话，用户刚补完一格
                // 零件就从板上消失了。留下的那些由 `offendingPlacements` 随时报得出来。
                guard let spot = PartsBoardPacker.firstFit(footprint, occupancy: occupancy) else { continue }
                boards[index].placements[slot].col = spot.col
                boards[index].placements[slot].row = spot.row
                outcome.moved.append(placement.partId)
            }
        }
        return outcome
    }

    /// 零件清单里改了零件占哪几格，外框的左上角常常跟着变，而板上记的正是左上角摆在哪。
    /// 摆放跟着挪，已经照着摆好的豆子才还在原来的位置上。
    static func follow(boards: inout [PartsBoard], from old: [BeadPart], to new: [BeadPart]) {
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        /// 外框里的这一格，在板上转过、翻过之后落在第几行第几列
        func turned(row: Int, col: Int, of part: BeadPart, by placement: PartPlacement) -> (row: Int, col: Int) {
            var at = (row: row, col: placement.isMirrored ? part.cols - 1 - col : col), size = (rows: part.rows, cols: part.cols)
            for _ in 0..<placement.turns { (at, size) = ((at.col, size.rows - 1 - at.row), (size.cols, size.rows)) }
            return at
        }
        for part in new {
            guard let was = before[part.id], let a = was.gridRect, let b = part.gridRect, a != b, was.rows > 0, was.cols > 0 else { continue }
            // 现在的左上角是原来的第几行第几列
            let row = Int(((b.minY - a.minY) / a.height * CGFloat(was.rows)).rounded())
            let col = Int(((b.minX - a.minX) / a.width * CGFloat(was.cols)).rounded())
            for index in boards.indices {
                for slot in boards[index].placements.indices where boards[index].placements[slot].partId == part.id {
                    let placement = boards[index].placements[slot]
                    let then = turned(row: row, col: col, of: was, by: placement), now = turned(row: 0, col: 0, of: part, by: placement)
                    boards[index].placements[slot].row += then.row - now.row
                    boards[index].placements[slot].col += then.col - now.col
                }
            }
        }
    }

    /// 这块板上现在有哪些摆放站不住（**摆放** id）。纯查询，不改任何东西。
    ///
    /// 判定跟 `BoardOccupancy.canPlace` 完全等价，只是一次扫完，不是每个摆位各建一张
    /// 占位表：一块板上五十个零件、每个上千颗豆子，各建一张就是五十遍全表，
    /// 而这个查询要在每次画板子、每次改动之后跑。
    ///
    /// 办法是数「每一格被**几个零件**的扩张区盖住」：某颗豆子所在的格子被两个以上零件
    /// 盖住 ⟺ 它挨上了别人。出界和压到留边另算。
    ///
    /// **每个零件对同一格只能记一次。** 早先这里是按「豆子×扩张」逐次 +1 的，
    /// 于是零件自己相邻的豆子把自己的格子叠到了 2 —— 板上每个多颗豆子的零件都成了
    /// 「挨着别人」。当时靠 `repair` 里那道 `canPlace` 复查兜住了结果，
    /// 但整个「一次扫完」的省事全白搭：每个摆位照样各建了一张全表。
    static func offendingPlacements(
        in board: PartsBoard,
        parts: [BeadPart],
        spacing: BoardSpacing
    ) -> Set<UUID> {
        guard !board.placements.isEmpty else { return [] }
        let cols = max(1, board.cols)
        let rows = max(1, board.rows)
        let gap = spacing.gap
        let margin = spacing.margin
        let byId = Dictionary(parts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var covered = [Int32](repeating: 0, count: cols * rows)
        /// 这一格上一次是被第几个摆位盖的。同一个摆位重复盖到就不再记 —— 见上面那段。
        var stamp = [Int32](repeating: -1, count: cols * rows)
        var shapes: [(id: UUID, footprint: PartFootprint, col: Int, row: Int)] = []
        for (order, placement) in board.placements.enumerated() {
            guard let part = byId[placement.partId] else { continue }
            let footprint = part.footprint(for: placement)
            shapes.append((placement.id, footprint, placement.col, placement.row))
            let tag = Int32(order)
            for bead in footprint.beads {
                for dr in -gap...gap {
                    for dc in -gap...gap {
                        let c = placement.col + bead.col + dc
                        let r = placement.row + bead.row + dr
                        guard c >= 0, r >= 0, c < cols, r < rows else { continue }
                        let index = r * cols + c
                        guard stamp[index] != tag else { continue }
                        stamp[index] = tag
                        covered[index] += 1
                    }
                }
            }
        }

        var result: Set<UUID> = []
        for shape in shapes {
            for bead in shape.footprint.beads {
                let c = shape.col + bead.col
                let r = shape.row + bead.row
                // 出板、压到四周留边：都是「站不住」。这一条也覆盖了「整个零件都在板外」
                // —— 那种情况下面那句根本读不到格子。
                if c < margin || r < margin || c >= cols - margin || r >= rows - margin {
                    result.insert(shape.id)
                    break
                }
                if covered[r * cols + c] >= 2 {
                    result.insert(shape.id)
                    break
                }
            }
        }
        return result
    }

    /// 所有板子上还站不住的摆放，按板子分。给界面画红和数数用。
    static func offendingPlacements(
        in boards: [PartsBoard],
        parts: [BeadPart],
        spacing: BoardSpacing
    ) -> Set<UUID> {
        var result: Set<UUID> = []
        for board in boards {
            result.formUnion(offendingPlacements(in: board, parts: parts, spacing: spacing))
        }
        return result
    }
}

// MARK: - 自动排

/// 把零件铺到板上。
///
/// 下面这几段说的是默认那一档（`BoardLayout.compact`，板子用得最少）。用户可以改成
/// 按零件编号排，那条路不排序、不比板数、也不用 `centerFit`，见 `numberedPack`。
/// 两条路共用的行为保证有三件：各组零件分开占板、排完整体居中、合法性一律问 `canPlace`。
/// 找位置那一套也是共用的（`candidates` + `fit`），差别只在 `Strategy`：按编号排
/// 固定走 `.topLeft`，省板那一档两种扫法各跑一遍。
///
/// 零件按大小排过序（先大后小），一个一个往**离板心最近的空位**上放，
/// 排完再把整块板上的东西挪到板正中间。所以三五个零件不会缩在左上角，
/// 而是摆在板中央 —— 板子拿在手上，中间那一块最好够着，边上那一圈最容易碰掉。
///
/// 不追求最优装箱：多塞进去一两个零件的收益，远不如「排出来的样子跟图纸上
/// 差不多、用户一眼认得出哪个是哪个」重要 —— 而且他随时能自己拖。
/// 但**不能因为好看而多开一块板**（多一块板 = 多烫一次），所以 `pack` 把从左上角
/// 一行行排的老路也跑一遍，谁开的板少用谁 —— 排到第二块板时赢的多半是老路，
/// 那不是兜底，是常态，见 `pack` 的注释。
///
/// 留多宽（`BoardSpacing`）由调用方给，这里不挑也不猜：它是用户选的，
/// 而且必须跟拖动校验用的是同一档，否则自动排出来的样子一拖就变成非法的。
enum PartsBoardPacker {
    /// 每个零件算哪一组，没分组的不列。自动排版的几处都拿它把各组零件分开摆。
    static func groups(in parts: [BeadPart]) -> [UUID: BoardPartsGroup] {
        Dictionary(parts.filter { $0.group != .regular }.map { ($0.id, $0.group) },
                   uniquingKeysWith: { first, _ in first })
    }

    /// 要往板上摆的一份零件。
    ///
    /// 一个零件不一定只摆一份：用户点「复制」或「镜像复制」就是想多拼一个，复制出来的那份还可能是镜像的
    /// （左耳 → 右耳）。要拼几份是零件自己的属性（`BeadPart.copyCount`），翻没翻已摆的看板上、
    /// 没摆的看 `missingMirrors`，所以排版前要把这两件事合成一张「份」的清单。
    struct Piece: Sendable {
        let part: BeadPart
        let mirrored: Bool

        /// 每个零件一份、都不翻，不看份数和镜像。App 里排板用 `keeping`，这个只有测试在用。
        static func one(each parts: [BeadPart]) -> [Piece] {
            parts.map { Piece(part: $0, mirrored: false) }
        }

        /// 每个零件排满它要拼的份数，翻没翻沿用板上现有的那几份，次序跟 `parts` 一致，
        /// 同一个零件的几份挨在一起（`numberedPack` 要求这样传）。
        ///
        /// 板上现有的份数可能比要拼的少（用户取下了一份、或者上次重排没放下），
        /// 缺的那几份翻不翻见 `missingMirrors`；比要拼的多就照单全收，不去截断 —— 板上摆着的东西
        /// 是用户亲手摆的，重排只该换位置，不该替他扔掉一份。
        static func keeping(_ parts: [BeadPart], from boards: [PartsBoard]) -> [Piece] {
            var mirrors: [UUID: [Bool]] = [:]
            for board in boards {
                for placement in board.placements {
                    mirrors[placement.partId, default: []].append(placement.isMirrored)
                }
            }
            return parts.flatMap { part in
                let placed = mirrors[part.id] ?? []
                return (placed + missingMirrors(of: part, placed: placed))
                    .map { Piece(part: part, mirrored: $0) }
            }
        }
    }

    /// 还没摆上板的那几份，各自翻不翻。`placed` 是板上已有的那几份翻没翻。
    ///
    /// 用户要一份镜像的（`BeadPart.mirrorsCopy`），而板上还凑不出一正一反时，
    /// 缺的份里补一份相反的。其余的跟原件朝向一样。
    static func missingMirrors(of part: BeadPart, placed: [Bool]) -> [Bool] {
        let count = part.copyCount - placed.count
        guard count > 0 else { return [] }
        var flags = Array(repeating: part.isOriginalMirrored, count: count)
        guard part.mirrorsCopy == true, Set(placed).count < 2 else { return flags }
        if let first = placed.first {
            flags[0] = !first
        } else if count > 1 {
            flags[1].toggle()
        }
        return flags
    }

    /// 板上已经摆了的东西占了哪些格。`ignoring` 用来在拖某个零件时把它自己排除掉。
    static func occupancy(
        of board: PartsBoard,
        parts: [BeadPart],
        spacing: BoardSpacing,
        ignoring: UUID? = nil
    ) -> BoardOccupancy {
        var occupancy = BoardOccupancy(cols: board.cols, rows: board.rows, spacing: spacing)
        for placement in board.placements where placement.id != ignoring {
            guard let part = parts.first(where: { $0.id == placement.partId }) else { continue }
            occupancy.add(part.footprint(for: placement), col: placement.col, row: placement.row)
        }
        return occupancy
    }

    /// 从左上角逐行往下找第一个放得下的位置（返回的是零件矩阵左上角该放哪儿）。
    /// 扫的范围是**去掉留边之后**那一块 —— 留边里的格子建表时就标死了，
    /// 扫进去只是白扫一遍。
    ///
    /// 自动排默认走的是 `centerFit`，不是这一份。这一份留给两件事：`pack` 的第二趟
    /// （团贴着角长，边角剩的碎片少 —— 只要排到第二块板，赢的多半是它，别当它是
    /// 极少触发的兜底给优化掉了），以及「原地放不下了，另找个地方」（旋转救急、
    /// `PartsBoardRepair` 挪零件）—— 那两种情况下零件本来就在别处，硬往板心挪
    /// 只会让用户更找不着它。
    ///
    /// 但底下那两个 `usable` 判断松不得：换回 `<= occupancy.rows` 的话，
    /// 50 行的板配 49 高的零件、margin 为 1，下面那个区间会变成 `1...0` —— 直接崩，
    /// 不是返回 nil。
    static func firstFit(
        _ footprint: PartFootprint,
        occupancy: BoardOccupancy
    ) -> (col: Int, row: Int)? {
        guard !footprint.isEmpty,
              footprint.width <= occupancy.usableCols,
              footprint.height <= occupancy.usableRows else { return nil }
        let margin = occupancy.spacing.margin
        for r in margin...(occupancy.rows - margin - footprint.height) {
            for c in margin...(occupancy.cols - margin - footprint.width) {
                let col = c - footprint.minCol
                let row = r - footprint.minRow
                if occupancy.canPlace(footprint, col: col, row: row) {
                    return (col, row)
                }
            }
        }
        return nil
    }

    /// 找位置的两种扫法。**两种都只挑「放得下」的位置，合法性判定是同一份**
    /// （`BoardOccupancy.canPlace`），差别只在放得下的那些位置里挑哪一个。
    enum Strategy: Sendable {
        /// 离板心最近的那个。零件少的时候摆出来是板正中间的一团。
        case center
        /// 从左上角逐行往下数第一个。团贴着角长，只有两条边挨着空地，
        /// 边角剩下的碎片比 `center` 少 —— 板子快装满时它塞得进更多。
        case topLeft
    }

    /// 在这块板上找**离板心最近**的那个放得下的位置（返回的是零件矩阵左上角该放哪儿）。
    ///
    /// 远近算的是「零件包围盒的中心」到「板中心」的距离的平方，全程整数：
    /// `2 * c + width - cols` 就是横向偏移的两倍，这样既不用浮点，也不用操心
    /// 奇偶格除不尽该往哪边倒。
    ///
    /// 两道 `>= bestCost` 剪枝得**先找到一个位置**才起作用（`bestCost` 初值是 `Int.max`）。
    /// 找得到的时候收敛很快：100 × 100 的板上放一个 10 × 10 的零件，只数了 340 次豆子。
    /// **找不到的时候一次都不生效**，整块板每一格都要问一遍 `canPlace` —— 跟 `firstFit`
    /// 找不到时一样贵，而 `placeOne` 逐块板试过去时，前面每一块满板走的正是这条。
    /// 实测仍然够快（100 × 100、50 个零件，两趟一共 19 ms），但别当它是免费的。
    /// 行那道剪枝成立，是因为 `cost = rowCost + dc²` —— 横向再准也不可能比 `rowCost` 小。
    ///
    /// 边界上的讲究跟 `firstFit` 完全一样（那两个 `usable` 判断松不得），理由见那边。
    static func centerFit(
        _ footprint: PartFootprint,
        occupancy: BoardOccupancy
    ) -> (col: Int, row: Int)? {
        guard !footprint.isEmpty,
              footprint.width <= occupancy.usableCols,
              footprint.height <= occupancy.usableRows else { return nil }
        let margin = occupancy.spacing.margin
        var best: (col: Int, row: Int)?
        var bestCost = Int.max

        for r in margin...(occupancy.rows - margin - footprint.height) {
            let dr = 2 * r + footprint.height - occupancy.rows
            let rowCost = dr * dr
            if rowCost >= bestCost { continue }
            for c in margin...(occupancy.cols - margin - footprint.width) {
                let dc = 2 * c + footprint.width - occupancy.cols
                let cost = rowCost + dc * dc
                if cost >= bestCost { continue }
                let col = c - footprint.minCol
                let row = r - footprint.minRow
                if occupancy.canPlace(footprint, col: col, row: row) {
                    bestCost = cost
                    best = (col, row)
                }
            }
        }
        return best
    }

    /// 按指定的扫法找位置
    static func spot(
        _ footprint: PartFootprint,
        occupancy: BoardOccupancy,
        strategy: Strategy
    ) -> (col: Int, row: Int)? {
        switch strategy {
        case .center: return centerFit(footprint, occupancy: occupancy)
        case .topLeft: return firstFit(footprint, occupancy: occupancy)
        }
    }

    /// 一个零件的一种摆法
    struct Candidate: Sendable {
        let turns: Int
        /// 这一份翻没翻。**没有默认值是故意的**：`footprint` 必须是按这个朝向算出来的，
        /// 漏传一个 false 就会出现「摆上去的是翻过的形状、记下来的摆放却没翻」——
        /// 画出来和判定用的形状从此对不上。
        let mirrored: Bool
        let footprint: PartFootprint
    }

    /// 这个零件可以怎么摆。先试原方向（跟图纸上看到的一致，用户好认），
    /// 再试转 90°（细长件常常转过来才放得下）。镜像不是一种「摆法」，是另一个零件，
    /// 所以两个朝向翻不翻由调用方定死，这里不拿它去试。
    /// `footprint` 是已经算好的原方向形状 —— 算它要重建一整个旋转矩阵，能省则省。
    static func candidates(
        for part: BeadPart,
        mirrored: Bool = false,
        footprint: PartFootprint? = nil
    ) -> [Candidate] {
        [
            Candidate(turns: 0, mirrored: mirrored,
                      footprint: footprint ?? part.footprint(turns: 0, mirrored: mirrored)),
            Candidate(turns: 1, mirrored: mirrored, footprint: part.footprint(turns: 1, mirrored: mirrored))
        ]
    }

    /// 在一块板上找一种放得下的摆法：先按 `candidates` 的次序挑朝向（原方向优先），
    /// 挑中的那个朝向再按 `strategy` 定位置。
    ///
    /// 默认 `.center`，所以走这条路的入口全都跟着居中排：点零件条落位、多选摆到当前板、
    /// 把没摆的接着往板上塞。它们**没有 `pack` 那样两趟比一比**，板子快满的时候可能比
    /// 从左上角排多开一块。这是拿装箱率换「落位跟自动排看起来是一回事」，认了；
    /// 真要省板的入口，显式传 `.topLeft`。
    static func fit(
        _ candidates: [Candidate],
        in occupancy: BoardOccupancy,
        strategy: Strategy = .center
    ) -> (candidate: Candidate, col: Int, row: Int)? {
        for candidate in candidates {
            guard let hit = spot(candidate.footprint, occupancy: occupancy, strategy: strategy)
            else { continue }
            return (candidate, hit.col, hit.row)
        }
        return nil
    }

    /// 把一个零件放到已有的板里第一块放得下的那块上；都放不下就新开一块。
    ///
    /// 「先塞现有的板、塞不下再开新板」这条规矩有两个调用方（进屏自动排、「自动排」按钮），
    /// 所以只写这一份 —— 各抄一遍的话两份会各自漂移。
    /// 「点零件条里的零件」不走这里：那条只认用户当时看着的那块板（见 PartsBoardStepView.place），
    /// 它复用的是 `candidates` + `fit`，不是这条逐块板试过去的规矩。
    /// `occupancies` 跟 `boards` 一一对应，会跟着一起更新。
    ///
    /// 每个零件只落在自己那一组的板上（`groups` + `BoardPartsKind`），已经混装的板见 `accepts`。
    /// 少了这道判断，一个插件会因为第 1 块板还有空位就落在那儿，用户标的那一下等于没标。
    /// 它排在「放得下吗」前面只是为了少扫一遍（`partsKind` 过一遍 `placements` 就完了，
    /// 而 `centerFit` 找不到位置时整块板每一格都要问一遍 `canPlace`）——
    /// 两道都是 `continue`，对调顺序排出来的板一模一样。
    ///
    /// - Returns: 落在第几块板上；连一整块空板都放不下（零件比板子还大）时返回 nil。
    @discardableResult
    static func placeOne(
        _ part: BeadPart,
        mirrored: Bool = false,
        footprint: PartFootprint? = nil,
        into boards: inout [PartsBoard],
        occupancies: inout [BoardOccupancy],
        size: BeadBoardSize,
        spacing: BoardSpacing,
        groups: [UUID: BoardPartsGroup],
        strategy: Strategy = .center
    ) -> Int? {
        let options = candidates(for: part, mirrored: mirrored, footprint: footprint)
        let group = groups[part.id] ?? .regular

        for index in boards.indices {
            guard boards[index].partsKind(groups: groups).accepts(group) else { continue }
            guard let hit = fit(options, in: occupancies[index], strategy: strategy) else { continue }
            boards[index].placements.append(PartPlacement(
                partId: part.id, col: hit.col, row: hit.row,
                turns: hit.candidate.turns, mirrored: hit.candidate.mirrored
            ))
            occupancies[index].add(hit.candidate.footprint, col: hit.col, row: hit.row)
            return index
        }

        var occupancy = BoardOccupancy(cols: size.cols, rows: size.rows, spacing: spacing)
        guard let hit = fit(options, in: occupancy, strategy: strategy) else { return nil }
        var board = PartsBoard(size: size)
        board.placements.append(PartPlacement(
            partId: part.id, col: hit.col, row: hit.row,
            turns: hit.candidate.turns, mirrored: hit.candidate.mirrored
        ))
        occupancy.add(hit.candidate.footprint, col: hit.col, row: hit.row)
        boards.append(board)
        occupancies.append(occupancy)
        return boards.count - 1
    }

    /// 把 `pieces` 全部铺到尺寸为 `size` 的板上，一块放不下就再开一块。
    /// 比板子还大的零件放不进去，会留在返回值的 `unplaced` 里 —— 这种情况用户
    /// 只能换更大的板，得让他看见，不能悄悄吞掉。
    ///
    /// 默认从板心往外排。但中心那一团四周都贴着空地，边角比从左上角一行行排更容易
    /// 剩下塞不进东西的碎片 —— 板子快装满时，同样一批零件它可能要多开一块板，
    /// 而多一块板就是让用户多烫一次。所以**两种排法都跑一遍，谁开的板少用谁**，
    /// 平手时用居中的那份。只要排到第二块板，赢的多半是左上角那一份。
    ///
    /// 排完还要把每块板整体挪到中间（`recenter`）。两条路都需要它，理由还不一样：
    /// 居中排是一个一个往最近的空位塞的，塞着塞着整团会往某一边偏；而选中左上角
    /// 那一份时整团本来就贴在角上，**那一步是把零件搬到中间的唯一一步** ——
    /// 删了它，多块板的情况直接退回这一版要修的那个问题。
    ///
    /// **不同组的零件不共用一块板**，所以每组是一个独立的装箱问题，各排各的、
    /// 各自挑更省板的那一趟。合成一趟只比一次总板数是不行的：普通件那组适合居中排、
    /// 插件那组适合从角上排时，两种「全用同一种扫法」的方案都不是最省的，白多一块板。
    ///
    /// 板的次序：没分组的、自定义分组（按在清单里第一次出现的次序）、插件。
    /// 用户是从第 1 块板开始拼的，先拿到手的该是成品主体，而不是一板插件。
    ///
    /// 挑扫法、比板数那几段只对省板那一档成立；按组分板、板的次序，
    /// 两条路一样（分组在 `packGroup` 之前）。按编号排走的是 `numberedPack`。
    /// 排的是「份」不是零件（见 `Piece`）：`unplaced` 里一个零件没摆下几份就出现几次。
    static func pack(
        pieces: [Piece],
        size: BeadBoardSize,
        spacing: BoardSpacing,
        // 刻意不给默认值：漏传一个默认档，用户选的排法就悄悄不生效，而屏幕上一个字都不会提。
        layout: BoardLayout
    ) -> (boards: [PartsBoard], unplaced: [UUID]) {
        let customs = BoardPartsGroup.customNames(in: pieces.map(\.part)).map(BoardPartsGroup.custom)
        var result: (boards: [PartsBoard], unplaced: [UUID]) = ([], [])
        for group in [.regular] + customs + [.connector] {
            let packed = packGroup(pieces.filter { $0.part.group == group },
                                   size: size, spacing: spacing, layout: layout)
            result.boards += packed.boards
            result.unplaced += packed.unplaced
        }
        return result
    }

    /// 把**同一组**零件铺到板上，排完每块板整体挪到中间。
    /// 省板那一档两种扫法各跑一遍、谁开的板少用谁；按编号排走 `numberedPack`，
    /// 不比板数也不排序 —— 它换来的正是板数。
    ///
    /// 下面这句只管省板那一支：全是同一组，所以 `placeOne` 那道分板判断在这条路上恒真
    /// —— 传 `groups` 只为签名对得上，真正靠它挡住混装的是 `fillRemaining` 那条路。
    private static func packGroup(
        _ pieces: [Piece],
        size: BeadBoardSize,
        spacing: BoardSpacing,
        layout: BoardLayout
    ) -> (boards: [PartsBoard], unplaced: [UUID]) {
        let parts = pieces.map(\.part)
        if layout == .numbered {
            var byNumber = numberedPack(pieces, size: size, spacing: spacing)
            for index in byNumber.boards.indices {
                recenter(&byNumber.boards[index], parts: parts, spacing: spacing)
            }
            return byNumber
        }
        let items = ordered(pieces: pieces)
        let groups = groups(in: parts)
        var result = pack(items, size: size, spacing: spacing,
                          groups: groups, strategy: .center)
        // 只有一块板（或者一块都排不出来）已经不可能更少，不必再跑一遍。
        // 比的只是板数：`unplaced` 跟扫法无关 —— 一个零件进 `unplaced` 的唯一条件是
        // 连**一块空板**都放不下，而空板上两种扫法的成败判据是同一个（那两道 `usable`），
        // 所以两趟的 `unplaced` 必然一样多，拿它当第二关键字是白写。
        if result.boards.count > 1 {
            let fromCorner = pack(items, size: size, spacing: spacing,
                                  groups: groups, strategy: .topLeft)
            if fromCorner.boards.count < result.boards.count { result = fromCorner }
        }
        for index in result.boards.indices {
            recenter(&result.boards[index], parts: parts, spacing: spacing)
        }
        return result
    }

    private static func pack(
        _ items: [(piece: Piece, footprint: PartFootprint)],
        size: BeadBoardSize,
        spacing: BoardSpacing,
        groups: [UUID: BoardPartsGroup],
        strategy: Strategy
    ) -> (boards: [PartsBoard], unplaced: [UUID]) {
        var boards: [PartsBoard] = []
        var occupancies: [BoardOccupancy] = []
        var unplaced: [UUID] = []

        for item in items {
            if placeOne(item.piece.part, mirrored: item.piece.mirrored, footprint: item.footprint,
                        into: &boards, occupancies: &occupancies, size: size, spacing: spacing,
                        groups: groups, strategy: strategy) == nil {
                unplaced.append(item.piece.part.id)
            }
        }

        return (boards, unplaced)
    }

    /// 按传进来的次序，一个一个往**当前这块板**上塞：这块板上哪儿都放不下了，才另起一块板。
    ///
    /// **调用方必须按零件在清单里的次序传，同一个零件的几份要挨着**，这里一个都不重排。板上和零件条上写的号
    /// 就是那个次序（见 `BeadPart.displayName(order:)`），传进来乱了，排出来的号也乱。
    ///
    /// ## 这一档保证的是什么
    ///
    /// **号相近的零件在同一块板上**：一块板装的是连着的一段号，翻到第几块板就知道该找
    /// 第几十号，不用把每块板都扫一遍。一旦开了新板就再也不回头看前面的板，段与段
    /// 因此不会咬在一起 —— 前一块板上的号一定都比后一块板上的小。
    ///
    /// **这条只在同一组零件之内成立。** `pack` 先按组拆开各排各的，再把板一组接一组
    /// 连起来（理由见 `pack`）。所以只要分了组，跨到下一组那一段，号就会往回跳。
    ///
    /// **板内不保证严格从 1 数下来。** 位置是从左上角逐行扫第一个放得下的地方
    /// （`Strategy.topLeft`），所以小零件会插进前面剩下的缝里，大体上仍是从左上往右下
    /// 号越排越大，但中间会跳。早先这里是一行一行摆的（摆满换行、行高由行里最高的
    /// 那个零件定），号在板内严格递增，代价是每一行下面都吊着一条谁也用不上的空白。
    /// 同一张 66 个零件的图纸实测（紧凑间距）：一行行摆，100 × 100 要 5 块板、
    /// 50 × 50 要 21 块；改成逐个往缝里塞之后是 4 块和 16 块。多一块板 = 多烫一次，
    /// 这个代价比号在板内跳一下大得多。
    ///
    /// 摆出来的号不保证连号：各组是分开排的（见 `pack`），传进来的也可能只是
    /// 用户勾中的那几个。所以界面上说的是「按零件编号」，不是「从 1 号数到 N」。
    ///
    /// ## 朝向和判定
    ///
    /// 朝向的次序在 `candidates` 里：原方向先在整块板上找一遍，哪儿都放不下才转 90°。
    /// 转过来的零件跟图纸上看到的对不上，能不转就不转，但不转的代价不能是多一块板。
    ///
    /// 「放得下吗」全走 `BoardOccupancy.canPlace`（`firstFit` 内部问的就是它），
    /// 跟省板那一档、跟拖动校验是同一处判定。这条路直接产出落盘的坐标，自己发明一套
    /// 判据的话，算错了要等用户烫到那一格才发现。
    ///
    /// 返回的坐标是**居中之前**的：零件贴着左上角排，`packGroup` 排完再把每块板整体
    /// 挪到板中间（`recenter`）。那一步是纯平移，号的相对次序不变，但用户在板上看到的
    /// 位置跟这里算出来的差一个偏移。
    private static func numberedPack(
        _ pieces: [Piece],
        size: BeadBoardSize,
        spacing: BoardSpacing
    ) -> (boards: [PartsBoard], unplaced: [UUID]) {
        var boards: [PartsBoard] = []
        var occupancies: [BoardOccupancy] = []
        var unplaced: [UUID] = []

        for piece in pieces {
            let options = candidates(for: piece.part, mirrored: piece.mirrored)
            // 一颗豆子都没有的零件不占地方，也不算「没摆下」（跟 `ordered` 的口径一致）
            guard let first = options.first, !first.footprint.isEmpty else { continue }

            // 只问最后那一块板。问前面的板就是回头填，号会在板之间来回跳。
            let onLast = boards.isEmpty
                ? nil
                : fit(options, in: occupancies[occupancies.count - 1], strategy: .topLeft)

            let chosen: (candidate: Candidate, col: Int, row: Int)
            if let onLast {
                chosen = onLast
            } else {
                // 这块板上没缝了。**先在一块空板上问一遍，再决定要不要开板** ——
                // 反过来写（先开板、放不下才记 `unplaced`）那块空板就留在结果里了：
                // 用户翻出几块什么都没有的白板，而「共 N 块板」把它算进去；更糟的是
                // `PartsBoardStepView.autoPackIfNeeded` 靠「一块板都没排出来」判断
                // 「还没排过」来决定间距档要不要落定，空板会把那道保护骗过去。
                // 省板那一档的 `placeOne` 就是这个次序：先 `fit` 成功，才造板。
                let blank = BoardOccupancy(cols: size.cols, rows: size.rows, spacing: spacing)
                guard let onBlank = fit(options, in: blank, strategy: .topLeft) else {
                    // 一块空板都放不下 = 两个朝向都比板子还大，只能让用户换板子
                    unplaced.append(piece.part.id)
                    continue
                }
                boards.append(PartsBoard(size: size))
                occupancies.append(blank)
                chosen = onBlank
            }

            let index = boards.count - 1
            boards[index].placements.append(PartPlacement(
                partId: piece.part.id, col: chosen.col, row: chosen.row,
                turns: chosen.candidate.turns, mirrored: chosen.candidate.mirrored
            ))
            occupancies[index].add(chosen.candidate.footprint, col: chosen.col, row: chosen.row)
        }

        return (boards, unplaced)
    }

    /// 把一块板上的零件整体挪到板正中间。
    ///
    /// 只做整体平移，零件之间的相对位置一格不动 —— 挪之前不粘连，挪完也不会粘连，
    /// 不用再验一遍。挪多少按**豆子的包围盒**算，不按 `cells` 矩阵的左上角：
    /// 矩阵四周通常还带着一圈空白（见文件头的坐标约定），拿它算的话板上看着还是偏的。
    ///
    /// **`private` 是有意的**，别放出去：它只在自动排刚造出来的板上成立
    /// （两条路都走它 —— `pack` 那一趟和 `numberedPack` 那一趟）。板上有用户
    /// 手动挪过的零件时调它，会把人家摆好的东西整体推走；而 `parts` 里少了板上某个零件时，
    /// 那个摆放不进包围盒却照样跟着平移，能被推到板外去。
    ///
    /// 包围盒比可用范围还宽（换过间距档、或者板子本来就装不下）时原地不动：
    /// 那种板子本来就已经不合法，硬居中只会把零件推到板外去。
    private static func recenter(_ board: inout PartsBoard, parts: [BeadPart], spacing: BoardSpacing) {
        let byId = Dictionary(parts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var minCol = Int.max, minRow = Int.max, maxCol = Int.min, maxRow = Int.min
        for placement in board.placements {
            guard let footprint = byId[placement.partId]?.footprint(for: placement),
                  !footprint.isEmpty else { continue }
            minCol = min(minCol, placement.col + footprint.minCol)
            minRow = min(minRow, placement.row + footprint.minRow)
            maxCol = max(maxCol, placement.col + footprint.minCol + footprint.width - 1)
            maxRow = max(maxRow, placement.row + footprint.minRow + footprint.height - 1)
        }
        guard minCol <= maxCol, minRow <= maxRow else { return }

        let margin = spacing.margin
        let slackCols = board.cols - 2 * margin - (maxCol - minCol + 1)
        let slackRows = board.rows - 2 * margin - (maxRow - minRow + 1)
        guard slackCols >= 0, slackRows >= 0 else { return }

        let dCol = margin + slackCols / 2 - minCol
        let dRow = margin + slackRows / 2 - minRow
        guard dCol != 0 || dRow != 0 else { return }
        for index in board.placements.indices {
            board.placements[index].col += dCol
            board.placements[index].row += dRow
        }
    }

    /// 摆放顺序：先大后小 —— 大件先占位，小件才好往缝里塞。
    /// 形状先算好再排序，别放进比较器里：那样每比一次都要重建一遍旋转矩阵。
    /// 排的是「份」。镜像不改包围盒的宽高，但形状得按翻过的算：它要直接拿去摆。
    static func ordered(pieces: [Piece]) -> [(piece: Piece, footprint: PartFootprint)] {
        pieces
            .map { (piece: $0, footprint: $0.part.footprint(turns: 0, mirrored: $0.mirrored)) }
            .filter { !$0.footprint.isEmpty }
            .sorted {
                ($0.footprint.height, $0.footprint.width) > ($1.footprint.height, $1.footprint.width)
            }
    }
}
