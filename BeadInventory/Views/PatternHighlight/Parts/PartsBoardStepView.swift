//
//  PartsBoardStepView.swift
//  BeadInventory
//
//  多零件模式 · 摆到拼豆板（第六屏；整条流程的屏序见 PartsSheetFlowView 的头注释）
//
//  到这一步，五十几个零件每一格是什么色号都已经定了。剩下的是**真的动手拼**的时候
//  要回答的两个问题：
//
//    1. 这一板先拼哪几个零件、分别摆在哪儿？（一块板放不下整套）
//    2. 我手上抓着一把 H7，这块板上哪些格子该放它？
//
//  ## 为什么进来先自动排一遍
//
//  五十几个零件一个一个拖到板上，光是「拖」这个动作就要几十次，而且用户其实
//  并不在乎谁摆在哪 —— 他在乎的是「能不能一板多拼几个」。所以进来直接排好，
//  他要是不满意再拖。拖是微调手段，不是必经之路。
//
//  ## 摆放的硬规矩：零件之间要空开
//
//  烫的时候挨着的豆子会连成一片，所以两个零件的豆子之间至少隔一格
//  （见 BeadPartsBoard.swift）。留多宽有三档可选（`BoardSpacing`）——
//  一格是底线，往上是给剪刀和手指留的余地。
//
//  拖到不该去的地方，那个零件会变红、松手弹回原位 —— 不是弹一下就完，
//  底下会写清楚为什么，而且分得清「顶到边了」和「挨着别的零件了」。
//
//  **松紧是跟着图纸存的，不是一个全局设置**：拖动校验必须跟当初排版用的是同一档，
//  否则用户会撞见一块自己排出来、自己却拖不回去的板。见 `spacing`。
//
//  ## 高亮
//
//  拼的时候是一个颜色一个颜色抓豆子放的，不是一格一格看图纸的。所以下面那排颜色
//  点一下，板上就只剩这个色号是亮的，其余全部压成灰 —— 眼睛直接扫得出来该往哪儿放。
//
//  一块板的颜色全部勾完之后，所有色号一起亮出来：一个色一个色拼的时候只看得见那一个色，
//  漏放、放错位的豆子要到这时候才对得出来。核对完按「确认完成」，板上才挂对号。
//

import SwiftUI

struct PartsBoardStepView: View {
    /// 可写：板上的零件也能一格一格地擦 / 补（见 `brushTarget`）。
    /// 真拼起来才发现「这块边上多认了一颗」是常事，那时候用户手上正抓着豆子，
    /// 让他退回核对页去找那一格是不现实的。
    @Binding var parts: [BeadPart]
    /// 图纸本身。**可以是 nil** —— 这一屏只靠格子数据就能画板子，图裁失败不该把用户
    /// 挡在最后一步外面（见 PartsSheetFlowView 的 navigationDestination）。
    /// 有图的时候多一件事能做：点板上的零件，把图纸上原来那块抠出来对一眼。
    ///
    /// 零件分在好几张图纸上时是一组，点哪块就去它自己那张上抠（见 `BeadPart.page`）。
    var pages: PartsPages?
    @Binding var boards: [PartsBoard]
    /// 这套板子是按哪一档松紧排的。nil = 还没排过（或者是没这个字段的老图纸）。
    @Binding var boardSpacing: BoardSpacing?
    let colorSystem: ColorSystem
    let projectId: UUID
    /// 擦 / 补完格子立刻落盘 —— 那是对图纸本身的修改，不能等到「退出」那一下。
    let onPersist: () -> Void
    let onFinish: () -> Void
    /// 这个项目已经点过「拼完了」。这时主按钮换成「移回正在拼」：在哪儿标的就在哪儿撤回。
    var isFinished = false
    var onUnfinish: () -> Void = {}
    /// 去组装模式。板子拼完了，接下来是照着图纸把零件粘起来。
    let onAssemble: () -> Void

    @EnvironmentObject var inventoryManager: InventoryManager

    /// 上次用的板子尺寸。同一个人手上的板子基本不会换，记着就不用每次重选。
    @AppStorage("partsBoardCols") private var savedCols = 50
    @AppStorage("partsBoardRows") private var savedRows = 50
    /// 上次**亲手选**的松紧。同理 —— 剪刀和习惯不会天天变。只在还没排过的板子上作数。
    ///
    /// 只有用户在松紧菜单里点了某一档才写这里。换板子尺寸不写：那不是在选松紧，
    /// 而老图纸的 `spacing` 解析出来是 `.tight`，跟着写的话用户换块大板子就把自己
    /// 在别的图纸上选的档洗成紧凑了，而且屏幕上一个字都不会提。
    @AppStorage("partsBoardSpacing") private var preferredSpacing: BoardSpacing = .standard
    /// 自动排版按什么次序上板。**不跟着图纸存**，理由见 `BoardLayout` ——
    /// 它只在自动排的那一下起作用，排完板上就只剩坐标了。所以菜单上的勾说的是
    /// 「下次自动排按哪种来」，不是「眼前这几块板当初是怎么排的」。
    @AppStorage("partsBoardLayout") private var preferredLayout: BoardLayout = .compact
    /// 自己填过的板子格数（最近三块，一行 `"60x40,29x29"`）。手上有哪几块板是跟着人走的，
    /// 不属于任何一张图纸 —— 所以在偏好里，投影仪校准页读的也是这一份。
    @AppStorage(BeadBoardSize.recentsKey) private var customSizes = ""

    @State private var boardIndex = 0
    /// 当前选中的那个「摆放」（不是零件本身 —— 同一个零件复制过就不止一份，选中态属于板上那一份）
    @State private var selection: UUID?
    /// 正在高亮的色号（`PartCellFill.groupKey`）。nil = 正常显示
    @State private var highlightKey: String?
    @State private var tab: Tab = .parts
    /// 零件条正处在多选状态
    @State private var picking = false
    /// 多选勾中的零件 id。里面可能有已经不在条里的（放上板了、格子被擦空了），
    /// 所以一律经 `pickedParts` 过一道，别直接拿它数数或者摆放。
    @State private var picks: Set<UUID> = []
    /// 板上正处在多选状态
    @State private var boardPicking = false
    /// 板上勾中的那些**摆放**（不是零件）。选中态历来挂在摆放上（见 `selection`），
    /// 这里跟着它走；零件被体检摘掉会让里面的 id 过期，一律经 `boardPicked`
    /// 跟当前这块板对一遍。（换板子、清空板子那几条路直接 `endBoardPicking`。）
    @State private var boardPicks: Set<UUID> = []
    /// 已经自动切过一次「颜色」页签了（见 `showColorsIfAllPlaced`）。
    @State private var didAutoShowColors = false

    // 画布
    @State private var canvasSize: CGSize = .zero
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var lastPan: CGSize = .zero
    @State private var pinchScreenPoint: CGPoint = .zero
    @State private var pinchContentAnchor: CGPoint?

    /// 这一次拖动是在挪零件还是在平移画布。
    ///
    /// **必须是引用类型**（外面这层 @State 只是拿来持有它，值本身不参与刷新）：
    /// 落指那一下要先判断「摸到零件没有」，紧接着在同一个回调里就得按这个判断分流。
    /// 要是把这些状态直接当成 @State 的值来存，写完立刻读回来不保证拿到新值，
    /// 而模拟器上整段拖动有时只来一个 onChanged —— 第一个事件被当成平移，
    /// 那一整次拖动就白拖了（零件纹丝不动，也没有任何提示）。
    @State private var session = DragSession()
    /// 画布要用的拖动状态（挪了几格、放不放得下）。这个必须是 @State，改了要重画。
    @State private var drag: Drag?

    /// 板上每个摆放对应的形状。位置不在里面 —— 拖动时只有位置在变，
    /// 形状不该跟着重算。
    @State private var footprints: [UUID: PartFootprint] = [:]
    @State private var colorCache: [String: Color] = [:]
    /// 零件 id → 它在清单里排第几（1-based）。板上写的号、零件条上写的号都是它，
    /// 跟「零件清单」那屏图上的号是同一个 —— 三处不一致的话，这个号就没法用来对图纸了。
    @State private var partOrder: [UUID: Int] = [:]
    /// 从图纸上抠下来的零件原样，连同它现在处于哪一步。
    ///
    /// 选中谁就裁谁（不是点开弹窗才裁），裁过的留着不清 —— 一次会话最多五十几张，
    /// 而且每张都只是原图上的一块（`CGImage.cropping` 跟底图共用像素），不额外占内存。
    ///
    /// **状态必须存进来，不能只存图**：只存 `UIImage?` 的话，「还在裁」和「裁不出来」
    /// 都是 nil，屏幕上只能都画成转圈 —— 而后者是等到天亮也不会出来的。见 `PartOriginalSheet.Original`。
    @State private var originals: [UUID: PartOriginalSheet.Original] = [:]
    /// 正在对照原图的那个零件
    @State private var inspecting: BeadPart?
    /// 正在图纸上擦 / 补格子的那个零件
    @State private var brushTarget: BrushTarget?
    /// 格子被改过几回。形状缓存、送外屏、「还有谁站不住」都靠它失效 ——
    /// `shapeSignature` / `castSignature` / `layoutSignature` 记的都是零件 id、转向和位置，
    /// **格子里的内容变了它们看不见**；颜色表在 `afterCellsChanged` 里直接重算。
    @State private var cellsRevision = 0
    /// 现在还站不住的那些**摆放**（跟旁边挨着 / 出界，而且挪不开）。
    ///
    /// **必须一直看得见**，不能只闪一句就算：挨着的两个零件烫完连成一片，那一刀下去
    /// 边缘就毁了 —— 提示消失之后，板上就是一份看起来完全正常、拼出来会报废的布局。
    /// 所以它们在板上描红边，下面还有一条常驻提示。点「拼完了」时不再拦：那时零件早就
    /// 熨好了，再说「会粘连」已经晚了。
    ///
    /// **跟着板子重算，不是修完存一次。** 早先它是 `repair` 的返回值缓存下来的，
    /// 于是用户照着提示把零件拖开、或者重排一遍之后，红边还红着 —— 而板子明明已经好了。
    /// 一个跟着现实走的警告才有人看，一个赖着不走的警告只会被学会无视。
    @State private var invalidPlacements: Set<UUID> = []
    /// 按了「拼完了」，等用户确认
    @State private var confirmFinish = false
    /// 按了几次「标记已完成」或「确认完成」。只拿来给触觉当触发器。
    @State private var doneToggles = 0
    /// 颜色全勾完了、但还没按「确认完成」的板。两种来路：一块板从「没拼完」变成「拼完」
    /// （见 `trackFinishedBoards`），或者拼完之后按了「取消完成」。
    ///
    /// 这种板不挂对号，而是**整块板一起高亮**（见 `highlightKeys(for:)`）：一个色一个色拼的时候
    /// 只看得见那一个色，漏放、放错位的豆子要等所有颜色一起亮出来才对得出来。
    /// 用户对着实物核一遍，按「确认完成」，对号才出来。
    ///
    /// 不动 `doneColors`：回头核对不是要把十几个颜色重新勾一遍。
    /// 只记在这一屏：退出再进来，勾全在的板直接显示对号。
    @State private var unconfirmedBoards: Set<UUID> = []
    /// 每块板上一次看的时候拼完了没有，用来抓「没拼完 → 拼完」的那一下（见 `trackFinishedBoards`）。
    /// 只记形状都算出来了的板：形状没算完时判不准。
    @State private var lastFinished: [UUID: Bool] = [:]

    private struct BrushTarget: Identifiable {
        let id: UUID
    }

    /// 填好了、等这一屏关掉再用的那块板
    private struct PendingCustomSize {
        let target: CustomSizeTarget
        let size: BeadBoardSize
    }

    /// 自己填完格数之后要干的事。**两条路必须分开**：「加一块」是往后添一块空板，
    /// 「全部重排成」会把手动挪过的位置全推翻 —— 后者得先弹一次确认。
    private enum CustomSizeTarget: Identifiable {
        case addBoard
        case repack

        var id: String {
            switch self {
            case .addBoard: return "add"
            case .repack: return "repack"
            }
        }
    }

    @State private var note: String?
    @State private var noteToken = UUID()
    /// 待确认的「全部重排」。板子尺寸和松紧是同一件事的两半 —— 改哪一个都得整块重摆，
    /// 所以走同一个确认弹窗，别让用户学两套。
    @State private var repackTarget: RepackTarget?
    /// 待确认的「镜像这块板」。只有这块板上有已完成标记时才问，见 `requestMirrorCurrentBoard`。
    @State private var confirmMirror = false
    @State private var didAutoPack = false
    /// 外屏投影状态。这一屏只用得着「连上没有」（画什么是 publishToExternalDisplay 送出去的），
    /// 但 `@ObservedObject` 订阅的是整个对象，所以每次送板子也会让这一屏重画一遍。
    /// 送板子只发生在离散的编辑动作上（拖动过程中不送），所以不在手势的热路径上。
    @ObservedObject private var cast = BoardCastSession.shared
    /// 开着「对准豆板」那一屏
    @State private var showingProjectorSheet = false
    @State private var showingConnectSheet = false
    /// 正在自己填格数，填完了拿这块板做什么
    @State private var customSizeTarget: CustomSizeTarget?
    /// 刚填好、等这一屏关掉再用的那块板（连同它是给哪一条用的）。见 `applyCustomSize`。
    @State private var pendingCustomSize: PendingCustomSize?

    private enum Tab: Hashable { case parts, colors }

    private struct RepackTarget: Equatable {
        var size: BeadBoardSize
        var spacing: BoardSpacing
        /// 用户在这次操作里**亲手选了松紧**。只改板子尺寸时是 false ——
        /// 那种情况下 `spacing` 是这张图纸原本就带的，把它写回全局偏好等于
        /// 拿一张老图纸的 `.tight` 覆盖掉用户在别处选的档（见 `preferredSpacing`）。
        var pickedSpacing: Bool
        var layout: BoardLayout
    }

    /// 这一屏所有「放得下吗」的判断都得用这一档 —— 自动排、点零件条落位、拖动校验。
    ///
    /// 排过的板子认板子自己带的那一档，**不认用户当前偏好**：偏好可能是他在别的图纸上
    /// 改的，拿它去校验会让用户拖不回自己刚刚排出来的位置。
    ///
    /// `boardSpacing == nil` 只有一个意思：**还没排过**，那就听偏好的。老图纸的
    /// `.tight` 在 `PartsSheetFlowView.load` 里就落定了，不在这儿推 —— 早先这里写成
    /// `boards.isEmpty ? preferredSpacing : .tight`，于是「有没有板子」和「哪一档」
    /// 缠在一起：`pack()` 排出零块板时（零件全比板子大）状态变成「没板子却有档位」，
    /// 松紧菜单从此点了没反应。
    private var spacing: BoardSpacing {
        boardSpacing ?? preferredSpacing
    }

    /// 每个零件算哪一组（在零件清单、「量格子」两屏标的）。判板子归哪一组认它；
    /// 零件条上那个角标不走这里，直接读 `part.group`。
    /// 现算不缓存 —— 零件最多几十个，而缓存要跟着 `parts` 的每一次改动同步，
    /// 漏一次就是一块标错类的板。
    private var groups: [UUID: BoardPartsGroup] { PartsBoardPacker.groups(in: parts) }

    /// 有板子上几组零件混着摆。
    ///
    /// 自动排版不会排出这种板（见 `PartsBoardPacker.pack`），所以它的来源是用户自己
    /// 把别组的零件点到了这块板上，或者板早就排好了、事后才有零件换了组。
    /// 后一种是常事 —— 而这时候屏幕上不会有任何变化，用户以为那个标记没生效。
    private var hasMixedBoard: Bool {
        let groups = groups
        guard !groups.isEmpty else { return false }
        return boards.contains {
            if case .mixed = $0.partsKind(groups: groups) { return true }
            return false
        }
    }

    /// 一次拖动的现场。见 `session` 的注释。
    ///
    /// 挪了几格、放不放得下也记在这里，不去读 `drag`：手指抬起来那一下要用这两个值
    /// 决定是落位还是弹回，而整段拖动有时和抬手在同一轮里送达，@State 还没生效 ——
    /// 表现出来就是「零件弹回去了，也没告诉我为什么」。
    private final class DragSession {
        var active = false
        /// 正在挪的那个摆放；nil = 这一拖是在平移画布
        var placement: UUID?
        var originCol = 0
        var originRow = 0
        var deltaCol = 0
        var deltaRow = 0
        var valid = true
        /// 按下之前这个零件是不是已经选中了。用来实现「再点一下取消选中」。
        var wasSelected = false
        /// 落指时算好的占位表（已经把被拖的那个零件排除掉）。
        /// 拖动过程中板上别的东西不会变，没必要每帧重算。
        var occupancy: BoardOccupancy?
        /// 多选态下落指摸到的那个摆放。那时候拖动只平移画布（`placement` 一直是 nil），
        /// 勾不勾要等抬手才知道 —— 挪得够远就不算点按了（阈值见 `gestureCatcher` 的 onEnded）。
        var pickTarget: UUID?

        func reset() {
            active = false
            placement = nil
            pickTarget = nil
            deltaCol = 0
            deltaRow = 0
            valid = true
            wasSelected = false
            occupancy = nil
        }
    }

    private struct Drag: Equatable {
        let placement: UUID
        let originCol: Int
        let originRow: Int
        var deltaCol = 0
        var deltaRow = 0
        var valid = true
    }

    // MARK: - 主体

    var body: some View {
        VStack(spacing: 0) {
            boardBar
            Divider()
            // 横着的屏（Duo 横放、iPad 横屏、iPhone 横屏）上下叠放时，板子只剩中间一小块正方形、
            // 两边空着，所以左右分：左边板子，右边面板。
            // 不用 ArrangementView：Duo 合上横放时它会把副栏整个收掉，面板连同按钮都没了（实测）。
            // 竖着的屏照旧上下叠放，面板按内容定高、剩下的全给板子。
            GeometryReader { geo in
                if geo.size.width > geo.size.height {
                    HStack(spacing: 0) {
                        // 板子多半是方的，宽过高度的部分只会在两边空着，省下来给面板：
                        // Duo 合上横放时屏很矮，面板只有半屏宽的话，选中零件那排按钮的字会被截掉（实测）。
                        canvas
                            .frame(width: min(geo.size.height, geo.size.width / 2))
                        bottomPanel(fillsHeight: true)
                            .frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(spacing: 0) {
                        canvas
                        bottomPanel(fillsHeight: false)
                    }
                }
            }
        }
        .background(Theme.ColorToken.Surface.background)
        .navigationTitle("排布到拼豆板")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { boardMenu }
        }
        .task {
            colorCache = makeColorCache()
            partOrder = Dictionary(uniqueKeysWithValues: parts.enumerated().map { ($1.id, $0 + 1) })
            autoPackIfNeeded()
            // 排完（或者本来就有板子）之后先体检一遍：别处改过的格子可能已经把
            // 这块板改成非法的了，而用户看到板子就是在这儿。见 `revalidateBoards`。
            revalidateBoards()
        }
        // 板子一动就重算「还有谁站不住」。拖动、转向、拿下来、加一块、重排、切板子 ——
        // 每一处都得算，而它们分散在八九个函数里，所以认签名不认调用点。
        .onChange(of: layoutSignature) { _, _ in refreshInvalid() }
        // 选中谁就把谁的原图抠出来。抠在后台：高清工作图上一块零件几十万像素，
        // 主线程上裁，用户点一下零件界面就顿一下。
        //
        // **对照弹窗开着时听它的，不听板上的选中。** 弹窗里「上一个 / 下一个」翻到的
        // 那块并没有在板上被选中 —— 只认 `selectedPartId` 的话，翻过去那一边永远是
        // 一个转不完的圈（`originalState` 拿不到条目就当成还在抠）。
        // 关掉弹窗后键值退回选中的那块，而它早就是 `.ready` 了，不会重裁一遍。
        .task(id: inspecting?.id ?? selectedPartId) {
            await loadOriginal(for: inspecting?.id ?? selectedPartId)
        }
        // 送外屏必须跟在 footprints 算完之后 —— 外屏只有形状可画，没形状的摆放会被整个跳过
        // （见 BoardCanvas 里那句 `guard let footprint`）。这两件事分开写过一次，
        // 结果是新摆的零件在电视上根本不出现、重排一遍电视上整块空白。
        .task(id: shapeSignature) {
            let shapes = makeFootprints()
            footprints = shapes
            // 形状刚算完，这时候才知道每块板上现在到底有哪些色号。
            // 传值不读 `footprints`：写完同一轮读回来不保证拿到新值。
            pruneDoneColors(using: shapes)
            // 形状变了、板子却可能一点没改（比如擦掉的格子里没有勾过的色号），
            // 下面那个 `.onChange(of: boards)` 不会跑，这里得自己看一遍。
            // 刚进这一屏的第一次也是这里：那一次只记下各板现状，不进核对。
            // 这里读 `boards` 可能读到剪勾之前那份，不要紧：`isColorDone` 本来就要颗数对上，
            // 剪掉的正是颗数对不上的勾，剪不剪判出来一样。
            trackFinishedBoards(boards, shapes: shapes)
            publishToExternalDisplay()
            // 切页签也得等到这儿。`boardColors` 数的就是 `footprints`，形状没算出来之前
            // 切过去，色号条那一格写的是「这块板尚未放置任何零件。」—— 而板上刚摆满。
            // 判 `shapes` 不判 `footprints`：写完同一轮读回来不保证拿到新值。
            if !shapes.isEmpty { showColorsIfAllPlaced() }
        }
        // 形状没变、只是挪了位置或者换了高亮，也要重送。
        // 拖动过程中的临时状态不送 —— 外屏是给人抬头看「板子现在长什么样」的，
        // 跟着手指抖没有意义；但手一松、位置定下来就必须送过去。
        .onChange(of: castSignature) { _, _ in publishToExternalDisplay() }
        // 勾色、取消勾、零件挪走 / 取下、剪勾……改板子的路很多，都从这儿过一遍，
        // 看有没有哪块板刚拼完（见 `trackFinishedBoards`）。
        .onChange(of: boards) { _, new in trackFinishedBoards(new, shapes: footprints) }
        .onDisappear { BoardCastSession.shared.stop() }
        // 板子和外屏尺寸都得有才对得起来。按钮本来就只在接了外屏、且这一屏有板子时
        // 才画得出来，所以这里取不到值的情况只剩「刚好在这一瞬间拔了线」。
        // 校准的收尾挂在呈现方：那一屏自己 `onDisappear` 判不准「是真被关掉了，还是
        // 只是被『自定义尺寸』盖住了」，判错的代价是外屏上的角标再也不消失（而角标跟
        // 真正要按豆子的格子长得一模一样），下次进去也不会重新拍快照。
        .sheet(isPresented: $showingConnectSheet) { ProjectorConnectSheet() }
        // 遥控器长按确定键要求校准。人就站在投影仪跟前，这一下之后手机上必须真的
        // 有一页开着 —— 校准态的开和关都挂在这一页上（见 `remoteCalibrationRequest`）。
        //
        // **先把这一屏上别的 sheet 收掉。** 同一时刻只能呈现一个：别的开着时直接置真，
        // 页面弹不出来，而这个标志位不会被系统复位、就一直停在 true —— 之后用户回到
        // 手机上点那个投影 chip（做的事同样是置真）也没反应了，只能退出这一屏再进来。
        // 而「在连接页里配好、把手机搁桌上走到投影仪那头」正是第一次架机器的主路径。
        .onReceive(BoardProjector.shared.remoteCalibrationRequest) { _ in
            showingConnectSheet = false
            customSizeTarget = nil
            brushTarget = nil
            inspecting = nil
            showingProjectorSheet = true
        }
        .sheet(isPresented: $showingProjectorSheet, onDismiss: {
            if BoardProjector.shared.isCalibrating { BoardProjector.shared.cancelCalibrating() }
        }) {
            if let board = currentBoard, let screen = cast.externalScreenSize {
                // 多零件模式下这块板就是桌上那块实物豆板，格数直接填好，用户少答一个问题
                BoardProjectorSheet(suggestedBoard: board.size, screen: screen)
            }
        }
        // **填完的板等这一屏关掉再用**：「全部重排成」那条路要弹确认弹窗，而在 sheet
        // 还没收干净时挂上去的弹窗会被吞掉 —— 用户点了「确定」，屏幕上什么都没发生。
        .sheet(item: $customSizeTarget, onDismiss: applyCustomSize) { target in
            BoardSizeCustomSheet(
                initial: currentBoard?.size ?? BeadBoardSize(cols: savedCols, rows: savedRows)
            ) { size in
                pendingCustomSize = PendingCustomSize(target: target, size: size)
            }
        }
        .task(id: noteToken) {
            guard note != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { note = nil }
        }
        .sheet(item: $brushTarget) { target in
            PartCellBrushView(
                pages: pages,
                partId: target.id,
                parts: $parts,
                colorSystem: colorSystem,
                subject: { name(of: $0) },
                // 翻页按零件清单的顺序走，跟弹窗里那条「上一个 / 下一个」同一把尺
                siblings: parts.map(\.id),
                // 这一屏只有多零件模式走得到，「任意色」那一档是有的。显式写出来 ——
                // 靠默认值恰好对，是下一个人删掉这一屏的前提时才会发现的那种对。
                allowsAnyColor: true,
                onCommit: {
                    // **先修板子再落盘。** 反过来的话，「挪到旁边空地了」那一下只活在
                    // 内存里等下一次 persist —— 而屏幕上刚跟用户说完这句话，
                    // 他有理由认为已经定了。
                    afterCellsChanged()
                    onPersist()
                }
            )
            .environmentObject(inventoryManager)
            .patternWatermark()
        }
        // **按 `isPresented` 开，不按 `item` 开。** 弹窗里「上一个 / 下一个」换的是
        // `inspecting` 本身 —— `sheet(item:)` 换 item 走的是「关掉再开一个」，
        // 翻一次弹窗就闪一下、还得等它重新升起来。这样写弹窗一直在，只是里面的内容跟着变。
        .sheet(isPresented: Binding(
            get: { inspecting != nil },
            set: { if !$0 { inspecting = nil } }
        )) {
            if let part = inspecting {
                PartOriginalSheet(
                    title: name(of: part.id),
                    order: partOrder[part.id] ?? 0,
                    // 判「改过名没有」跟 displayName 用同一把尺（都要去掉空白），
                    // 否则名字里只打了个空格时，标题退回「零件 10」而这一行以为它有名字。
                    showsOrder: part.customName?.trimmingCharacters(in: .whitespaces).isEmpty == false,
                    original: originalState(of: part.id),
                    footprint: part.footprint(turns: 0),
                    colors: colorCache,
                    placement: placementInfo(of: part.id),
                    onPrevious: stepAction(from: part.id, by: -1),
                    onNext: stepAction(from: part.id, by: 1)
                )
                .patternWatermark()
            }
        }
        // 「拼完了」：把这个项目放进工作台的「拼完」。只看用户这一下，不看颜色勾了几个、
        // 零件组装了几块 —— 拼没拼完只有他自己知道。
        //
        // `onFinish` 推到下一轮再走：它背后的 `persist()` 存不上时会在父视图里置起
        // 「存盘失败」那句话，而从一个正在收尾的 alert 的按钮闭包里置起另一个 alert，
        // `.alert(item:)` 收尾那一下写回 nil 会把它吞掉（见 SinglePatternFlowView.requestClassification）。
        .alert("标记为拼完？", isPresented: $confirmFinish) {
            Button("取消", role: .cancel) {}
            Button("确定") { DispatchQueue.main.async { onFinish() } }
        }
        // 推到下一轮再翻，理由同上面「标记为拼完？」：走到这个弹窗说明板上有勾，
        // 翻完一定会 `onPersist()`，存不上时父视图要弹「存盘失败」，从正在收起的
        // alert 按钮里弹会被吞掉。
        .alert("镜像这块板？", isPresented: $confirmMirror) {
            Button("取消", role: .cancel) {}
            Button("镜像", role: .destructive) { DispatchQueue.main.async { mirrorCurrentBoard() } }
        } message: {
            Text("这块板上的已完成标记会清空。")
        }
        .alert("重新排列？", isPresented: Binding(
            get: { repackTarget != nil },
            set: { if !$0 { repackTarget = nil } }
        )) {
            Button("取消", role: .cancel) { repackTarget = nil }
            Button("重新排", role: .destructive) { repackAll() }
        } message: {
            // 重排造的是全新的板子，勾一律清空 —— 零件会被重新分到别的板上，而标记是
            // 按板记的，迁过去没有意义。所以这里要说清楚，不是想办法保留：用户按「确定」
            // 之前得知道自己同意的是「几个晚上的进度记录一起没」，不只是摆位。
            // 三条路都走这个弹窗（换尺寸、换间距、换排列方式），所以三样都得念一遍：
            // 从排列方式那一节进来时，尺寸和间距一个都没变，只说这两样等于把用户没动的
            // 东西念了一遍，而他真正要确认的那一下（连着几个晚上的已完成标记一起清空）
            // 屏幕上一个字都没有。
            Text("会按 \(repackTarget?.size.label ?? "") 的板子、\(repackTarget?.spacing.label ?? "")间距重新摆一遍，排列方式为「\(repackTarget?.layout.label ?? "")」。你手动挪过的位置和各块板上的已完成标记都会清空。")
        }
    }

    // MARK: - 上：第几块板

    private var boardBar: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Spacing.sm) {
                    ForEach(Array(boards.enumerated()), id: \.element.id) { index, item in
                        Button { switchTo(index) } label: {
                            boardChip(index: index, board: item)
                        }
                        .buttonStyle(.plain)
                    }

                    Menu {
                        BoardSizePicker(
                            recents: BeadBoardSize.decodeList(customSizes),
                            onPick: { addBoard(size: $0) },
                            // 清掉上一次的残留：那一份只在 onDismiss 里消费，万一哪次
                            // 没消费成（sheet 开着时整条流程被拆掉），下次划走取消
                            // 会替它执行上一次的动作 —— 凭空多一块板，或者弹一个没人要的重排确认。
                            onCustom: { pendingCustomSize = nil; customSizeTarget = .addBoard }
                        )
                    } label: {
                        Label("新增一块", systemImage: "plus")
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, Theme.Spacing.md)
                            .padding(.vertical, Theme.Spacing.sm)
                            .background(Capsule().fill(Theme.ColorToken.Surface.elevated))
                    }
                }
                .padding(.horizontal, Theme.Spacing.lg)
            }

            // 挨着的零件必须一直挂在眼前 —— 一句会消失的提示挡不住一块拼出来会粘连的板。
            if !invalidPlacements.isEmpty {
                Label("红边标出的 \(invalidPlacements.count) 个零件与相邻零件间距不足，熨烫后会粘连。请拖开间距，或点击上方「新增一块」新增板",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundColor(Theme.ColorToken.Status.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Theme.Spacing.lg)
            }

            // 分组是在三屏之前标的，而板子这边只有「多出来一块板」这一个变化 ——
            // 不说一句的话，用户看到的是自己标了分组、板子却没分开。
            if hasMixedBoard {
                // 说「重新选一次板子尺寸」不说「全部重新排列为」：那是菜单里的分组标题，
                // 底下挂的是一排尺寸，照着找按钮的人找不到。
                Text("不同分组的零件摆在同一块板上。在右上角菜单里重新选一次板子尺寸，可让各分组单独成板。")
                    .font(.caption)
                    .foregroundColor(Theme.ColorToken.Text.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Theme.Spacing.lg)
            }

            if let board = currentBoard {
                HStack(spacing: Theme.Spacing.sm) {
                    // 投屏那一行单独占一行：它那句话本身就够长，跟板子摘要挤在同一行的话
                    // 两边都会被截断，而这两句都是用来「扫一眼确认」的。
                    // 镜像按钮定宽挂在这两行右边，不跟它们抢同一行。
                    VStack(alignment: .leading, spacing: 0) {
                        Text(boardSummary(board))
                            .font(.caption.monospacedDigit())
                            .foregroundColor(Theme.ColorToken.Text.secondary)
                        // 状态标记 + 投影仪模式的入口，写法见 `ProjectorStatusChip`
                        if cast.externalConnected {
                            ProjectorStatusChip { showingProjectorSheet = true }
                        } else {
                            ProjectorConnectChip { showingConnectSheet = true }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // 直接摆在板头，不收进右上角菜单：照镜像拼的人每块板都要点一次，
                    // 藏进二级菜单就是每次多翻一层。
                    if !board.placements.isEmpty {
                        mirrorButton
                    }
                }
                .padding(.horizontal, Theme.Spacing.lg)
            }
        }
        .padding(.vertical, Theme.Spacing.sm)
        .background(Theme.ColorToken.Surface.background)
    }

    private var mirrorButton: some View {
        Button { requestMirrorCurrentBoard() } label: {
            // 字用主色、底用板号选中时那一档：淡紫字配淡紫底看着像灰掉的按钮
            Label("镜像", systemImage: "flip.horizontal")
                .font(.footnote.weight(.medium))
                .foregroundColor(Theme.ColorToken.Text.primary)
                .padding(.horizontal, Theme.Spacing.md)
                .padding(.vertical, Theme.Spacing.sm)
                .background(Capsule().fill(Theme.ColorToken.Morandi.mauve.opacity(0.22)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    /// 板头那一行摘要。插件板、分组的板要在最前面点出来 —— 板号和格数说不出这件事。
    private func boardSummary(_ board: PartsBoard) -> String {
        let base = String(localized:
            "\(board.size.label) · 摆了 \(board.placements.count) 个零件 · \(beadCount(of: board)) 颗豆子")
        switch board.partsKind(groups: groups) {
        case .only(.connector): return String(localized: "插件板 · \(base)")
        case .only(.custom(let name)): return "\(name) · \(base)"
        default: return base
        }
    }

    private func boardChip(index: Int, board: PartsBoard) -> some View {
        let isSelected = index == boardIndex
        // 插件板、分组的板在这一排里要认得出来，板号本身说不出这件事。
        let kind = board.partsKind(groups: groups)
        return HStack(spacing: 4) {
            Text("板 \(index + 1)")
            // 拼完的板在这一排里一眼能挑出来：几块板轮着拼，回来时要知道哪块已经收工了。
            if showsFinishedMark(board) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundColor(Theme.ColorToken.Status.success)
            }
            if kind == .only(.connector) {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.caption2)
                    .foregroundColor(Theme.ColorToken.Morandi.mauve)
            }
            if case .only(.custom(let name)) = kind {
                // 名字是用户起的，太长就截短，别把后面的板号挤出屏幕
                Text(name.count > 8 ? "\(name.prefix(8))…" : name)
                    .font(.caption)
                    .foregroundColor(Theme.ColorToken.Morandi.mauve)
            }
        }
            .font(.footnote.weight(.medium))
            .foregroundColor(Theme.ColorToken.Text.primary)
            .padding(.horizontal, Theme.Spacing.md)
            .padding(.vertical, Theme.Spacing.sm)
            .background(
                Capsule().fill(isSelected
                               ? Theme.ColorToken.Morandi.mauve.opacity(0.22)
                               : Theme.ColorToken.Surface.elevated)
            )
            .overlay(
                Capsule().stroke(isSelected ? Theme.ColorToken.Morandi.mauve : Color.clear, lineWidth: 1.5)
            )
    }

    private var boardMenu: some View {
        Menu {
            Section("零件间距") {
                ForEach(BoardSpacing.allCases) { option in
                    Button {
                        guard option != spacing else { return }
                        // 已经摆好的板子不会自己变松变紧 —— 那等于把用户挪过的位置
                        // 悄悄推翻。所以换档就是一次「全部重排」，走同一个确认弹窗。
                        let size = currentBoard?.size ?? BeadBoardSize(cols: savedCols, rows: savedRows)
                        if boards.contains(where: { !$0.placements.isEmpty }) {
                            repackTarget = RepackTarget(size: size, spacing: option,
                                                        pickedSpacing: true, layout: preferredLayout)
                            return
                        }
                        // 板上什么都没摆，没什么可重排的，直接改。
                        preferredSpacing = option
                        // 空板也要跟着改：不然屏幕上打着勾的是一档，
                        // 手动往这块空板上放零件时守的还是另一档。
                        if !boards.isEmpty { boardSpacing = option }
                        // 这一支不重排，屏幕上那块空板前后一模一样。不说一句的话，
                        // 用户唯一能看到的证据是下次打开菜单时那个勾 ——
                        // 一次点击要么有效果，要么有说法。
                        flash(String(localized: "接下来摆的零件按\(option.label)间距放"))
                    } label: {
                        if option == spacing {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                        Text(option.detail)
                    }
                }
            }
            Section("排列方式") {
                ForEach(BoardLayout.allCases) { option in
                    Button {
                        // 跟换松紧一样：板上已经摆着东西，换排法就是一次全部重排，
                        // 走同一个确认弹窗 —— 手动挪过的位置和已完成标记都要清空。
                        //
                        // **点已经打勾的那一档也照样重排。** 这个勾说的是「下次自动排按哪种来」，
                        // 不是「眼前这几块板当初是怎么排的」（排法不跟着图纸存，见 `preferredLayout`）：
                        // 在别的图纸上换过档之后回到这张，勾会打在一档跟板上看到的对不上的排法上。
                        // 那时候用户点的正是这个勾，拦住他就成了点了没反应，而唯一的出路
                        // （去「全部重新排列为」再选一遍同样的尺寸）没人想得到。
                        let size = currentBoard?.size ?? BeadBoardSize(cols: savedCols, rows: savedRows)
                        if boards.contains(where: { !$0.placements.isEmpty }) {
                            repackTarget = RepackTarget(size: size, spacing: spacing,
                                                        pickedSpacing: false, layout: option)
                            return
                        }
                        // 板上什么都没摆，没什么可重排的。这一支屏幕上不会有任何变化，
                        // 所以得说一句 —— 一次点击要么有效果，要么有说法。
                        // （点的就是已经勾着的那一档也照说：写回同一个值没有代价，
                        // 而静默返回正是这一屏刚修掉的毛病。）
                        preferredLayout = option
                        flash(String(localized: "接下来排到板上时用「\(option.label)」"))
                    } label: {
                        if option == preferredLayout {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                        Text(option.detail)
                    }
                }
            }
            Section("全部重新排列为") {
                BoardSizePicker(
                    current: currentBoard?.size,
                    recents: BeadBoardSize.decodeList(customSizes),
                    onPick: { size in
                        repackTarget = RepackTarget(size: size, spacing: spacing,
                                                    pickedSpacing: false, layout: preferredLayout)
                    },
                    onCustom: { pendingCustomSize = nil; customSizeTarget = .repack }
                )
            }
            if let board = currentBoard, !board.placements.isEmpty {
                Button("清空这块板", role: .destructive) { clearCurrentBoard() }
            }
            if boards.count > 1, currentBoard?.placements.isEmpty == true {
                Button("删除这块空板", role: .destructive) { removeCurrentBoard() }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }

    // MARK: - 中：板子

    private var canvas: some View {
        let showsCheckmark = currentBoard.map(showsFinishedMark) ?? false
        return GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Theme.ColorToken.Surface.subtle

                if let board = currentBoard {
                    Canvas { context, size in
                        renderer(for: board).draw(in: context, canvas: size,
                                                  layout: layout(for: board))
                    }
                } else {
                    ContentUnavailableView(
                        "还没有板子",
                        systemImage: "square.grid.3x3",
                        description: Text("请在上方「新增一块」中选择一个尺寸。")
                    )
                }

                gestureCatcher

                // 整块板的颜色都标完、用户也确认过了，画布正中叠一个大对号。
                // 不接点按：用户可能还要拖零件、放大核对，对号只是个标记。
                // 想回头核对时，在颜色页按「取消完成」收起它。
                if showsCheckmark {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 96, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Theme.ColorToken.Text.onAccent,
                                         Theme.ColorToken.Status.success)
                        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
                        .opacity(0.9)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                }

                if let note {
                    Text(note)
                        .font(.footnote)
                        .foregroundColor(Theme.ColorToken.Text.primary)
                        .padding(.horizontal, Theme.Spacing.md)
                        .padding(.vertical, Theme.Spacing.sm)
                        .background(Capsule().fill(.regularMaterial))
                        .padding(Theme.Spacing.md)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .onAppear { canvasSize = geo.size }
            .onChange(of: geo.size) { _, new in canvasSize = new }
        }
        .clipped()
        .patternWatermark()
        .animation(.easeInOut(duration: 0.2), value: note)
        .animation(.spring(response: 0.35, dampingFraction: 0.6), value: showsCheckmark)
    }

    private var gestureCatcher: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                SimultaneousGesture(
                    // 点按不再单独用 SpatialTapGesture：拖完手指抬起来时它也会跟着触发一次，
                    // 把刚拖过的零件又取消选中了。改成「几乎没动 = 点按」，一个手势说了算。
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            // 双指捏合的时候别顺手把零件也拖走
                            guard pinchContentAnchor == nil else { return }
                            if !session.active {
                                session.active = true
                                beginDrag(at: value.startLocation)
                            }
                            if session.placement != nil {
                                updateMove(value.translation)
                            } else {
                                pan = clampPan(CGSize(
                                    width: lastPan.width + value.translation.width,
                                    height: lastPan.height + value.translation.height
                                ))
                            }
                        }
                        .onEnded { value in
                            let moved = hypot(value.translation.width, value.translation.height)
                            // 捏合缩放最常见的手法是按住一点、另一根手指往外撑 —— 那一指
                            // 几乎没动，抬手就成了「点按」。onChanged 挡了，这儿也得挡：
                            // 不挡的话放大一下会顺手勾中/取消一个零件，而「已选 N 个」
                            // 那个数字没人盯着。
                            if moved < 10, pinchContentAnchor == nil {
                                endAsTap()
                            } else if session.placement != nil {
                                // 抬手这一下要按**最终**位置重算一次。手指移动的最后一段
                                // 常常只随抬手事件送达，onChanged 根本没见过它 ——
                                // 只信 onChanged 的话，快速一拖就是「零件没动，也没说为什么」。
                                updateMove(value.translation)
                                commitMove()
                            }
                            lastPan = pan
                            drag = nil
                            session.reset()
                        },
                    MagnifyGesture()
                        .onChanged { value in
                            if pinchContentAnchor == nil {
                                pinchScreenPoint = value.startLocation
                                pinchContentAnchor = unzoomed(value.startLocation)
                            }
                            guard let anchor = pinchContentAnchor else { return }
                            zoom = max(1, min(14, lastZoom * value.magnification))
                            let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                            pan = clampPan(CGSize(
                                width: pinchScreenPoint.x - center.x - (anchor.x - center.x) * zoom,
                                height: pinchScreenPoint.y - center.y - (anchor.y - center.y) * zoom
                            ))
                        }
                        .onEnded { _ in
                            lastZoom = zoom
                            lastPan = pan
                            pinchContentAnchor = nil
                        }
                )
            )
    }

    // MARK: - 下：零件 / 颜色

    /// 板子旁边的面板（竖屏在下面，横屏在右边）。**选中一个零件时，这里整个变成那个零件在图纸上的大图。**
    ///
    /// 早先是在原来那排按钮左边塞了个 42pt 的小图 —— 一个 20×18 格的零件缩到 42 点，
    /// 一格两个点，什么都看不清，等于没给。而选中一个零件时用户就一件事要做：
    /// 确认「板上这块 = 图纸上那块」。零件条和色号条那会儿一个都用不上，让位给图。
    /// - Parameter fillsHeight: 横屏分栏时为 true：面板分到固定的半边，铺满它、按钮沉到底。
    ///   竖屏为 false：面板跟板子在同一个 VStack 里抢高度，得按内容定高，剩下的全给板子。
    private func bottomPanel(fillsHeight: Bool) -> some View {
        let selectedPlacement = selection.flatMap { id in
            currentBoard?.placements.first(where: { $0.id == id })
        }
        return VStack(spacing: Theme.Spacing.md) {
            if boardPicking {
                boardPickPanel
            } else if let selectedPlacement {
                selectedPanel(selectedPlacement, fillsHeight: fillsHeight)
            } else {
                trayTabs(expanded: fillsHeight)
            }

            // 零件条 / 色号条、零件大图自己会铺满，只有板上多选那块内容短，靠这个把按钮压到底
            if fillsHeight && boardPicking { Spacer(minLength: 0) }

            HStack(spacing: Theme.Spacing.md) {
                // 不等板子全部标完才给进：几块板拼好了就可以先粘那几块上的零件
                Button(action: onAssemble) {
                    Label("组装", systemImage: "cube").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                if isFinished {
                    Button(action: onUnfinish) {
                        Label("移回正在拼", systemImage: "arrow.uturn.backward").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button { confirmFinish = true } label: {
                        Label("拼完了", systemImage: "checkmark").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding()
        .background(.regularMaterial)
    }

    /// 「零件 / 颜色」两个页签，连同当前那一页的内容。
    ///
    /// **「颜色」那一格上写着这块板的颜色拼完了几个。** 用户停在「零件」这一页时，
    /// 屏幕上原先没有一个字提到「标记已完成」这件事存在 —— 连「已完成 3 / 12 个颜色」
    /// 那行进度也写在色号条里面，切不过去就永远看不见。真实反馈是「我不知道那个按钮
    /// 在哪儿」，而他不是没找到按钮，是没有任何线索告诉他该往哪儿找。
    ///
    /// 写「完成 3/12」不写「3 / 12」：`·` 后面跟一个分数，中文最自然的读法是序数
    /// （「12 个颜色里的第 3 个」），而这一屏打完勾正好会自动跳到下一个色号，
    /// 那个误读在这里显得特别合理。段标题是用来一眼决定要不要切过去的，得零成本读懂。
    ///
    /// **`boardColors` 只算一次**：它要把板上每一颗豆子数一遍（一块 50×50 的板两千多格），
    /// 页签和色号条两边都要用。它只能待在「没选中零件」这一侧 —— 选中时面板整个换成
    /// 那块零件的大图，一颗豆子都不用数，所以别把它提到 `bottomPanel(fillsHeight:)` 顶上去。
    /// - Parameter expanded: 横屏分栏时面板分到了半边，零件和色号排成网格铺满，
    ///   不再挤成一条横着滚的长条 —— 一屏能看到的色号多得多，不用左右翻。
    private func trayTabs(expanded: Bool) -> some View {
        let colors = boardColors
        let board = currentBoard
        let done = colors.filter { board?.isColorDone($0.key, count: $0.count) ?? false }.count
        return VStack(spacing: Theme.Spacing.md) {
            Picker("", selection: $tab) {
                Text("零件").tag(Tab.parts)
                // 两句分开写，不写成 `Text(colors.isEmpty ? "A" : "B")`：三元里两个字面量
                // 会让 `Text` 挑到 `String` 那个重载，文案就不进本地化表了。
                if colors.isEmpty {
                    Text("颜色").tag(Tab.colors)
                } else {
                    Text("颜色 · 完成 \(done)/\(colors.count)").tag(Tab.colors)
                }
            }
            .pickerStyle(.segmented)

            switch tab {
            case .parts: partsTray(expanded: expanded)
            case .colors: colorTray(colors: colors, doneCount: done, expanded: expanded)
            }
        }
    }

    /// 选中之后的下半屏：这是几号 · 图纸上长什么样 · 能对它做什么。
    ///
    /// 板上的零件是一片纯色方块（判色的产物），跟图纸上那块带描边、带渐变的画差得很远 ——
    /// 拿错了零件、摆错了位置，只看板子是看不出来的，得跟原图对一眼。
    private func selectedPanel(_ placement: PartPlacement, fillsHeight: Bool) -> some View {
        VStack(spacing: Theme.Spacing.sm) {
            HStack(spacing: Theme.Spacing.sm) {
                orderBadge(placement.partId, size: 11)
                Text(name(of: placement.partId))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(Theme.ColorToken.Text.primary)
                    .lineLimit(1)
                Spacer(minLength: Theme.Spacing.sm)
                // 两个按钮之间比 HStack 的间距再宽一点，否则「多选 收起」挤在一起像一句话
                HStack(spacing: Theme.Spacing.md) {
                    // 入口放在这儿，不另起一处：想一起挪几个零件的人，手上正选着其中一个。
                    // 从他已经选中的这个开始勾，比让他先找一个「多选」开关再重新点一遍短。
                    Button("多选") { startBoardPicking(with: placement.id) }
                    // 明写一个出口。选中之后零件条和色号条都让位了，只靠「点板上空白处取消」
                    // 的话，用户想切回颜色高亮会以为那两条没了。
                    Button("收起") { selection = nil }
                }
                .font(.footnote)
            }

            partPreview(placement, fillsHeight: fillsHeight)

            // 两排：上面一排改这一份在板上怎么摆（转向、镜像），不增减份数；
            // 下面一排增减份数（复制、取下），外加改零件的格子 —— 编辑网格改的是零件本身，
            // 复制过的话所有份跟着变。
            HStack(spacing: Theme.Spacing.sm) {
                Button { reorientSelected(quarterTurns: 1) } label: {
                    Label("转 90°", systemImage: "rotate.right").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                // 按两次「转 90°」也能转过来，但中间那一下是横着的：细长件横过来原地放不下，
                // 会被挪去别处，再转一下就回不到原来的位置了。转 180° 包围盒不变，基本都能原地转。
                Button { reorientSelected(quarterTurns: 2) } label: {
                    Label("转 180°", systemImage: "arrow.uturn.down").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button { reorientSelected(quarterTurns: 0, mirror: true) } label: {
                    Label("镜像", systemImage: "flip.horizontal")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .font(.footnote)
            .lineLimit(1)

            HStack(spacing: Theme.Spacing.sm) {
                // 图纸上只画了一只耳朵、或者临时想多拼一个备用，都是这一下。
                // 复制出来的那份也要扣豆子（见 `PartsSheetUsage`）。
                Button { duplicateSelected() } label: {
                    Label("复制", systemImage: "plus.square.on.square").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                // 真拼起来才发现「这块边上多认了一颗」「这儿明明该有一颗」是常事。
                // 那一刻用户手上抓着豆子对着板子，退回核对页去几万格里找那一格是不现实的。
                Button { brushTarget = BrushTarget(id: placement.partId) } label: {
                    Label("编辑网格", systemImage: "eraser").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                // 写「取下」不写「移除」：零件是回到零件条里去了，随时能再摆上来，
                // 而「移除」听着像是把这个零件从图纸上删了。
                Button { takeOffSelected() } label: {
                    Label("取下", systemImage: "arrow.down.left").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .font(.footnote)
            .lineLimit(1)
            // Duo 合上横放时面板窄，「编辑网格」差几个点就被截成「编辑…」（实测）
            .minimumScaleFactor(0.85)
        }
    }

    /// 板上多选时的下半屏：勾了几个 · 拿它们怎么办。
    ///
    /// **不画缩略图**。这一屏勾中的零件在板上是描了亮边的，那才是用户正在看的地方；
    /// 底下再摆一排小图只会让他在两处之间来回对号。
    private var boardPickPanel: some View {
        let picked = boardPicked
        return VStack(spacing: Theme.Spacing.sm) {
            HStack {
                Text("已选 \(picked.count) 个")
                    .font(.footnote)
                    .foregroundColor(Theme.ColorToken.Text.secondary)
                Spacer(minLength: Theme.Spacing.sm)
                Button("取消") { endBoardPicking() }
                    .font(.footnote.weight(.medium))
            }

            HStack(spacing: Theme.Spacing.sm) {
                Button { takeOffPicked() } label: {
                    Label("取下", systemImage: "arrow.down.left").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button { movePickedToNewBoard() } label: {
                    Label("移到新板", systemImage: "square.on.square").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .font(.footnote)
            .lineLimit(1)
            .disabled(picked.isEmpty)
        }
    }

    /// 图纸上原来那块，尽量画大。
    ///
    /// **原图没到位时画的是识别结果，那就必须说出来。** 退回去画的
    /// `PartShapeThumbnail` 跟对照弹窗里标着「识别出来的样子」的是同一个 view，也跟
    /// 板子本身来自同一份 `cells` —— 不说明的话，用户为了核对「板上这块 = 图纸上那块」
    /// 点开它，看到的是同一份数据画的第二张图，两边**永远**一致。判错的零件会被读成
    /// 「核对通过」，然后照着它穿真豆子。这个功能存在的理由正是暴露识别错误，
    /// 让它自我确认比不做还糟。
    ///
    /// 所以角上那句话跟着状态走：有原图才说「点开对照」，没有就说清楚现在画的是什么、
    /// 还要不要等。
    /// - Parameter fillsHeight: 横屏分栏时为 true：大图占满面板里剩下的高度。Duo 合上横放时屏很矮，
    ///   写死 200pt 加上下面的按钮会把面板撑出屏幕，连左边的板子都被挤下去（实测）。
    private func partPreview(_ placement: PartPlacement, fillsHeight: Bool) -> some View {
        let state = originalState(of: placement.partId)
        return Button { inspect(placement.partId) } label: {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .fill(Theme.ColorToken.Surface.subtle)

                if case .ready(let image) = state {
                    GeometryReader { geo in
                        // 放大到超过原图分辨率时用最近邻，豆子边界是硬的；缩小时用默认插值，
                        // 否则一像素宽的格线会抖成摩尔纹。比的是图**真正画出来那块**的宽
                        // （`scaledToFit` 之后竖长的图只占中间一条），不是容器的宽。
                        let drawn = min(geo.size.width, geo.size.height * aspect(of: image))
                        Image(uiImage: image)
                            .resizable()
                            .interpolation(drawn >= image.size.width ? .none : .high)
                            .scaledToFit()
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                    .padding(Theme.Spacing.xs)
                } else if let part = parts.first(where: { $0.id == placement.partId }) {
                    PartShapeThumbnail(footprint: part.footprint(turns: 0), colors: colorCache)
                        .padding(Theme.Spacing.sm)
                }

                Label(previewCaption(state).text, systemImage: previewCaption(state).icon)
                    .font(.caption2.weight(.medium))
                    .foregroundColor(Theme.ColorToken.Text.secondary)
                    .padding(.horizontal, Theme.Spacing.sm)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(.regularMaterial))
                    .padding(Theme.Spacing.sm)
            }
            // 竖屏时板子和零件图上下分一屏：板子还得看得见（用户要照着它摆），
            // 零件图要大到一格豆子看得出颜色。200 点是两边都还成立的那个数。
            .frame(maxWidth: .infinity)
            .frame(height: fillsHeight ? nil : 200)
            .frame(maxHeight: fillsHeight ? .infinity : nil)
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .stroke(Theme.ColorToken.Border.default, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topLeading) {
            // 板上那块是转过 / 翻过的，跟这张图对不上不是判错了 —— 不说的话用户会以为识别坏了。
            if let text = orientationNote(placement) {
                Text(text)
                    .font(.caption2)
                    .foregroundColor(Theme.ColorToken.Text.secondary)
                    .padding(.horizontal, Theme.Spacing.sm)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(.regularMaterial))
                    .padding(Theme.Spacing.sm)
            }
        }
    }

    /// 板上这份跟图纸原图朝向不一样时，写在大图角上的那句话。朝向一样时是 nil。
    private func orientationNote(_ placement: PartPlacement) -> String? {
        switch (placement.isMirrored, placement.turns) {
        case (false, 0): return nil
        case (false, let turns): return String(localized: "板上转了 \(turns * 90)° 放")
        case (true, 0): return String(localized: "板上镜像放")
        case (true, let turns): return String(localized: "板上镜像、转了 \(turns * 90)° 放")
        }
    }

    /// 还没摆上板的零件。点一下就落到当前这块板上 ——
    /// 从这么小一个缩略图一路拖到放大了的板上，手指中途一抖就得重来。
    /// 落位之后再拖着挪，起手点是板上那个实实在在的零件。
    ///
    /// ## 为什么还要一个「选择」
    ///
    /// 单点只认**当前这块板**（见 `place`），而零件条里躺着的很多是刚从这块板上取下来
    /// 的 —— 用户取下它，往往就是因为不想让它待在这块板上；点一下它又落回去了，
    /// 想把它们凑成另起的一块板，之前一个办法都没有。取下只完成了一半，另一半在这里：
    /// 勾几个，一次摆到别处去。
    private func partsTray(expanded: Bool) -> some View {
        // 全摆完了就不该还停在多选态（那时条里一个零件都没有，「已选 0 个」没有意义）。
        // 状态本身留着不清，是为了让这一句成为唯一的判断口径。
        let picking = self.picking && !unplaced.isEmpty
        return VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack(spacing: Theme.Spacing.md) {
                Text(trayCaption(picking: picking))
                    .font(.footnote)
                    .foregroundColor(Theme.ColorToken.Text.secondary)
                Spacer(minLength: 0)
                if picking {
                    Button("取消") { endPicking() }
                        .font(.footnote.weight(.medium))
                } else if !unplaced.isEmpty {
                    Button("选择") { self.picking = true }
                        .font(.footnote.weight(.medium))
                    // 写「优先」不写「填入现有板」：这一条塞不下照样会开新板
                    // （见 PartsBoardPacker.placeOne），两条路的差别只是**先不先动
                    // 已经摆好的板** —— 而那在拼的时候是件大事：塞进空隙会让本来
                    // 已经拼了一半的板又多出几个零件。写成互斥的两条就是在骗人。
                    Menu {
                        Button("优先填入现有板") { fillRemaining() }
                        Button("摆到新板") { placeOnNewBoards(remainingPieces(of: unplaced)) }
                    } label: {
                        Label("自动排列", systemImage: "square.grid.3x3.fill")
                            .font(.footnote.weight(.medium))
                    }
                }
            }

            if unplaced.isEmpty {
                Text("拼完这块板后，可在上方切换到下一块。")
                    .font(.caption)
                    .foregroundColor(Theme.ColorToken.Text.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // 铺满时占住条子的位置，按钮才会留在底下
                    .frame(height: expanded ? nil : 76)
                    .frame(maxHeight: expanded ? .infinity : nil, alignment: .top)
            } else {
                trayStrip(expanded: expanded, cellWidth: 48) {
                    ForEach(unplaced) { part in
                        Button {
                            if picking { togglePick(part.id) } else { place(part) }
                        } label: {
                            trayCell(part, picking: picking, picked: picks.contains(part.id))
                        }
                        .buttonStyle(.plain)
                    }
                }

                if picking {
                    HStack(spacing: Theme.Spacing.sm) {
                        // 写「摆到板 3」不写「摆到当前板」：上面那排板子片就是按「板 N」
                        // 标的，用户按之前得知道东西会落到哪一块。
                        if currentBoard != nil {
                            Button { placePicked(onNewBoard: false) } label: {
                                Text("摆到板 \(boardIndex + 1)").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                        Button { placePicked(onNewBoard: true) } label: {
                            Text("摆到新板").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    .font(.footnote)
                    .lineLimit(1)
                    .disabled(pickedParts.isEmpty)
                }
            }
        }
    }

    /// 零件条、色号条的容器。竖屏是一条 76pt 高、横着滚的长条（面板得把高度让给板子）；
    /// `expanded`（横屏分栏）时排成网格、竖着滚，把面板分到的半边铺满。
    @ViewBuilder
    private func trayStrip<Cells: View>(expanded: Bool, cellWidth: CGFloat,
                                        @ViewBuilder cells: () -> Cells) -> some View {
        if expanded {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: cellWidth), spacing: Theme.Spacing.sm)],
                          spacing: Theme.Spacing.md) {
                    cells()
                }
                .padding(.horizontal, 2)
            }
            .frame(maxHeight: .infinity)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Spacing.sm) {
                    cells()
                }
                .padding(.horizontal, 2)
            }
            .frame(height: 76)
        }
    }

    private func trayCaption(picking: Bool) -> String {
        if picking {
            return String(localized: "已选 \(pickedParts.count) 个")
        }
        return unplaced.isEmpty
            ? String(localized: "零件已全部放置")
            : String(localized: "还有 \(unplacedCount) 个未摆放")
    }

    private func trayCell(_ part: BeadPart, picking: Bool = false, picked: Bool = false) -> some View {
        // 画点一下会摆上去的那一份：剩下的是镜像那份就画镜像的
        let footprint = part.footprint(turns: 0, mirrored: missingMirrors(of: part).first ?? false)
        let remaining = remainingCopies(of: part)
        return VStack(spacing: 2) {
            ZStack(alignment: .topLeading) {
                PartShapeThumbnail(footprint: footprint, colors: colorCache)
                    .frame(width: 48, height: 48)
                // 零件条上也写号：条里挑一个放上去、板上出现一个号，两边是同一个数字，
                // 用户才知道刚放上去的是哪一个。
                orderBadge(part.id, size: 9)
                    .padding(3)
                // 条里也要认得出插件和分了组的：点一下就落到当前这块板上（见 `place`），
                // 而那块板多半不是它那一组的。要不要放是用户的事，但他得看得见自己在放什么。
                if part.group != .regular {
                    Image(systemName: part.isConnectorPart ? "puzzlepiece.extension.fill" : "tag.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Theme.ColorToken.Morandi.mauve)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(3)
                }
                // 还差几份。写「×2」是因为图纸上多拼的零件就是这么标的，用户认得。
                if remaining > 1 {
                    Text("×\(remaining)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundColor(Theme.ColorToken.Text.primary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Theme.ColorToken.Surface.background))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .padding(3)
                }
                // 勾选圈画在右下角，避开左上角的号。没勾的也画一个空圈 ——
                // 不画的话，多选态和平时长得一模一样，用户会以为点了没反应。
                if picking {
                    Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(picked
                                         ? Theme.ColorToken.Morandi.mauve
                                         : Theme.ColorToken.Text.tertiary)
                        .background(Circle().fill(Theme.ColorToken.Surface.background))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(3)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                    .fill(Theme.ColorToken.Surface.subtle)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                    .stroke(picked ? Theme.ColorToken.Morandi.mauve : Theme.ColorToken.Border.default,
                            lineWidth: picked ? 2 : 1)
            )
            Text("\(footprint.width)×\(footprint.height)")
                .font(.caption2.monospacedDigit())
                .foregroundColor(Theme.ColorToken.Text.secondary)
        }
        .contentShape(Rectangle())
        // 复制过的零件点一下只摆一份，剩下的还留在条里。不写出来还差几份的话，
        // 用户点完看它还在，会以为没点上。
        .contextMenu {
            if part.copyCount > 1 {
                Button("不拼这一份", role: .destructive) { dropCopy(of: part.id) }
            }
        }
    }

    /// 编号胶囊。跟「零件清单」那屏缩略图上那个长一样 —— 同一个号在两屏之间
    /// 换个样子出现，用户就得先确认「这两个号是不是一回事」。
    private func orderBadge(_ partId: UUID, size: CGFloat) -> some View {
        Text("\(partOrder[partId] ?? 0)")
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(Theme.ColorToken.Text.onAccent)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Capsule().fill(Theme.ColorToken.Morandi.mauve))
    }

    /// 这块板上用到的颜色。点一下只剩它是亮的 —— 抓一把 H7 的时候，
    /// 眼睛要的是「哪几个坑」，不是「这一格是什么色号」。
    ///
    /// 拼完一个色就在这儿按一下「标记已完成」，色号上挂个勾，然后自动跳到下一个没拼的。
    /// 一块板十几个色号，拼上好几个晚上、中途还会被打断 —— 靠脑子记「刚才拼到哪个色」
    /// 是记不住的，而漏掉一个色往往要等整板烫完才发现。
    ///
    /// 色号和「拼完了几个」由 `trayTabs` 算好传进来 —— 页签上那个数跟这里必须是
    /// 同一份，各算各的就是把板上两千多格数两遍。
    private func colorTray(colors: [(key: String, count: Int)], doneCount done: Int, expanded: Bool) -> some View {
        let board = currentBoard
        return VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.sm) {
                Group {
                    if let key = highlightKey {
                        Text("仅高亮「\(label(for: key))」，再次点击可取消")
                    } else if let board, isReviewing(board) {
                        Text("已高亮整块板，核对无误后确认完成")
                    } else {
                        Text("选择一个颜色，仅高亮该颜色对应的格子")
                    }
                }
                    .font(.footnote)
                    .foregroundColor(Theme.ColorToken.Text.secondary)

                Spacer(minLength: Theme.Spacing.sm)

                doneControl(colors: colors, doneCount: done)
            }

            if colors.isEmpty {
                Text("这块板尚未放置任何零件。")
                    .font(.caption)
                    .foregroundColor(Theme.ColorToken.Text.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // 铺满时占住条子的位置，按钮才会留在底下
                    .frame(height: expanded ? nil : 76)
                    .frame(maxHeight: expanded ? .infinity : nil, alignment: .top)
            } else {
                trayStrip(expanded: expanded, cellWidth: 56) {
                    ForEach(colors, id: \.key) { entry in
                        Button {
                            highlightKey = highlightKey == entry.key ? nil : entry.key
                        } label: {
                            colorChip(key: entry.key, count: entry.count,
                                      isDone: board?.isColorDone(entry.key, count: entry.count) ?? false)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .haptic(.success, trigger: doneToggles)
    }

    /// 选中一个色号时才有：这个色拼完了没有。
    ///
    /// 放在提示行右边，不做成色块上的小按钮 —— 40 点的色块上再叠一个能点的勾，
    /// 手指点下去分不清是要高亮还是要打勾，而这两件事的后果差很远。
    @ViewBuilder
    private func doneControl(colors: [(key: String, count: Int)], doneCount: Int) -> some View {
        if let key = highlightKey, let count = colors.first(where: { $0.key == key })?.count {
            let isDone = currentBoard?.isColorDone(key, count: count) ?? false
            Button {
                toggleColorDone(key: key, count: count, wasDone: isDone, colors: colors)
            } label: {
                // 两句分开写，不写成 `Label(isDone ? "A" : "B", ...)`：三元里两个字面量
                // 会让 `Label` 挑到 `StringProtocol` 那个重载，文案就不进本地化表了。
                if isDone {
                    Label("标记未完成", systemImage: "arrow.uturn.backward").font(.footnote)
                } else {
                    Label("标记已完成", systemImage: "checkmark.circle").font(.footnote)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(isDone ? Theme.ColorToken.Text.secondary : Theme.ColorToken.Status.success)
        } else if let board = currentBoard, isBoardFinished(board) {
            // 整块板的颜色都勾完了。还没确认就给「确认完成」；确认过的给一个取消的入口：
            // 用户想回头核对时，对号不该一直压在板子上。两句分开写，理由同上。
            if unconfirmedBoards.contains(board.id) {
                Button {
                    unconfirmedBoards.remove(board.id)
                    doneToggles += 1
                } label: {
                    Label("确认完成", systemImage: "checkmark.circle").font(.footnote)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(Theme.ColorToken.Status.success)
            } else {
                Button {
                    unconfirmedBoards.insert(board.id)
                } label: {
                    Label("取消完成", systemImage: "arrow.uturn.backward").font(.footnote)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(Theme.ColorToken.Text.secondary)
            }
        } else if doneCount > 0 {
            // 没选色号时报个进度。回到这一屏第一眼要知道的就是「还剩几个色没拼」。
            Text("已完成 \(doneCount) / \(colors.count) 个颜色")
                .font(.footnote.monospacedDigit())
                .foregroundColor(Theme.ColorToken.Text.secondary)
                .fixedSize()
        }
    }

    private func colorChip(key: String, count: Int, isDone: Bool) -> some View {
        let isOn = highlightKey == key
        return VStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(colorCache[key] ?? Theme.ColorToken.Surface.strong)
                .frame(width: 40, height: 40)
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(isOn ? Theme.ColorToken.Morandi.honey : Theme.ColorToken.Border.default,
                                lineWidth: isOn ? 3 : 1)
                )
                // 勾挂在色块右上角，**色块本身一点都不能压暗**：用户就是靠这块颜色
                // 去认手上那袋豆子的，蒙一层灰它就跟旁边那个相近色分不开了。
                //
                // 压在色块里面、不往外探（早先 `offset` 探出去过）：色号外面套着 ScrollView
                // （竖屏是 76pt 高的横条，横屏分栏时是网格），探出上边的那半个勾会被它切掉。
                // 底下垫一圈白：绿勾落在绿豆子上时，不垫就跟底色糊成一团。
                .overlay(alignment: .topTrailing) {
                    if isDone {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Theme.ColorToken.Text.onAccent,
                                             Theme.ColorToken.Status.success)
                            .background(Circle().fill(Theme.ColorToken.Text.onAccent))
                            .padding(2)
                    }
                }
            Text(label(for: key))
                .font(.caption2.weight(.medium))
                .foregroundColor(isDone ? Theme.ColorToken.Text.secondary : Theme.ColorToken.Text.primary)
                .lineLimit(1)
            Text("\(count) 颗")
                .font(.caption2.monospacedDigit())
                .foregroundColor(Theme.ColorToken.Text.secondary)
        }
        .frame(width: 56)
        .contentShape(Rectangle())
    }

    /// 打勾 / 取消打勾。
    ///
    /// 打完勾自动跳到下一个还没拼的色号 —— 用户此刻手上刚放下一把豆子，下一步一定是
    /// 「那接着拼哪个」。让他自己回色号条上找的话，找的正是那几个颗数相同、看起来
    /// 差不多的色号。全部拼完就把整块板一起亮出来给用户核对，并说一声
    /// （进核对状态是 `trackFinishedBoards` 管的，这里不直接写）。
    private func toggleColorDone(key: String, count: Int, wasDone: Bool,
                                 colors: [(key: String, count: Int)]) {
        guard boards.indices.contains(boardIndex) else { return }
        if wasDone {
            boards[boardIndex].clearColorDone(key)
        } else {
            // **在本地这份拷贝上打勾，再拿它去找下一个**，不写完再从 `boards` 读回来 ——
            // 写完同一轮读回来不保证拿到新值（`DragSession` 就是栽在这上面），
            // 读回旧值的话「下一个」会挑中刚打完勾的这个，用户点一下等于原地没动。
            var board = boards[boardIndex]
            board.markColorDone(key, count: count)
            boards[boardIndex] = board
            // 手上正抓着一把豆子、眼睛在板子上，这一下值得有个手感 —— 不用抬头
            // 确认自己到底点着没有。取消那一下不给：那是撤销，本来就要看着屏幕做。
            doneToggles += 1
            if let next = colors.first(where: { !board.isColorDone($0.key, count: $0.count) }) {
                highlightKey = next.key
            } else {
                highlightKey = nil
                flash(String(localized: "这块板的颜色已全部完成"))
            }
        }
        onPersist()
    }

    // MARK: - 板子和零件

    private var currentBoard: PartsBoard? {
        boards.indices.contains(boardIndex) ? boards[boardIndex] : nil
    }

    /// 每个零件在所有板上摆了几份
    private var placedCounts: [UUID: Int] {
        var result: [UUID: Int] = [:]
        for board in boards {
            for placement in board.placements { result[placement.partId, default: 0] += 1 }
        }
        return result
    }

    /// 还有份没摆上板、而且**真的有豆子**的零件。
    ///
    /// 整块都是空的那种（框歪了框到一片背景上）不算 —— 它没有一颗豆子可放，
    /// 摆上去也什么都不会出现。之前没滤掉，零件条里就挂着一个 0×0 的空方块，
    /// 点它没反应，还一直写着「还有 1 个没摆」，用户永远摆不完。
    ///
    /// 复制过的零件按**份**算：摆了一份还差一份时，它照样留在条里，点一下再摆一份。
    private var unplaced: [BeadPart] {
        let placed = placedCounts
        return parts.filter { $0.beadCount > 0 && (placed[$0.id] ?? 0) < $0.copyCount }
    }

    /// 零件条里还差几份没摆
    private var unplacedCount: Int {
        let placed = placedCounts
        return unplaced.reduce(0) { $0 + $1.copyCount - (placed[$1.id] ?? 0) }
    }

    /// 这个零件还差几份没摆上板
    private func remainingCopies(of part: BeadPart) -> Int {
        max(0, part.copyCount - (placedCounts[part.id] ?? 0))
    }

    /// 这几个零件还差的那些份，交给 packer 用。复制过的零件还差两份就出现两次。
    /// 翻不翻见 `PartsBoardPacker.missingMirrors`。
    private func remainingPieces(of chosen: [BeadPart]) -> [PartsBoardPacker.Piece] {
        chosen.flatMap { part in
            missingMirrors(of: part).map { PartsBoardPacker.Piece(part: part, mirrored: $0) }
        }
    }

    /// 还没摆上板的那几份翻不翻
    private func missingMirrors(of part: BeadPart) -> [Bool] {
        PartsBoardPacker.missingMirrors(
            of: part, placed: PartCopyEdit.placedMirrors(of: part.id, in: boards))
    }

    /// 多选真正勾住的那几个。以零件条现在的内容为准，勾过之后又不在条里的自动作数没了。
    private var pickedParts: [BeadPart] {
        unplaced.filter { picks.contains($0.id) }
    }

    /// 当前选中的是哪个零件（选中态挂在「摆放」上，这里翻成零件）
    private var selectedPartId: UUID? {
        guard let id = selection else { return nil }
        return currentBoard?.placements.first(where: { $0.id == id })?.partId
    }

    /// 板上每个摆放身上写的号。零件已经不在图纸上了，号是它跟图纸之间唯一的线。
    private func labels(for board: PartsBoard) -> [UUID: String] {
        var result: [UUID: String] = [:]
        for placement in board.placements {
            guard let order = partOrder[placement.partId] else { continue }
            result[placement.id] = "\(order)"
        }
        return result
    }

    /// 这个零件摆在第几块板上、转了几次、翻没翻。没摆上板时是 nil。
    ///
    /// 复制过的零件不止一份，这时说的是**选中的那一份**：用户是点着它打开对照的，
    /// 报另一份的板号和朝向，他会以为自己这份摆错了。对照弹窗里翻到别的零件时没有选中的份，
    /// 报的是它在板上的第一份。
    private func placementInfo(of partId: UUID) -> PartOriginalSheet.Placement? {
        if let board = currentBoard,
           let hit = board.placements.first(where: { $0.id == selection && $0.partId == partId }) {
            return PartOriginalSheet.Placement(boardNumber: boardIndex + 1, turns: hit.turns,
                                               mirrored: hit.isMirrored)
        }
        for (index, board) in boards.enumerated() {
            guard let hit = board.placements.first(where: { $0.partId == partId }) else { continue }
            return PartOriginalSheet.Placement(boardNumber: index + 1, turns: hit.turns,
                                               mirrored: hit.isMirrored)
        }
        return nil
    }

    /// 打开大图对照。
    ///
    /// 这里**不再补裁一次**：能点开这个按钮就说明零件已经选中了，选中那一下的
    /// `.task(id: selectedPartId)` 早就在裁；而 `originals` 是 @State，裁完这一屏
    /// 连同弹窗都会跟着重画。补的那一刀只会让同一块被并发裁两遍。
    private func inspect(_ partId: UUID) {
        guard let part = parts.first(where: { $0.id == partId }) else {
            // 200pt 的大按钮点了没反应是最难受的一种坏 —— 至少要说一句、留一行日志。
            AppLogger.shared.warning("PartsBoard", "inspect_part_missing", metadata: [
                "partId": partId.uuidString
            ])
            flash(String(localized: "这块对不上任何零件了，回零件清单重新拆一次"))
            return
        }
        inspecting = part
    }

    /// 「上一个 / 下一个」按下去做什么。到头了就返回 nil —— 那一头的按钮变灰。
    ///
    /// 翻的是**零件清单的顺序**（也就是板上写的号），不是这块板上的顺序：
    /// 号是用户唯一记得住的线索，而翻到别的板上的零件时，弹窗里「摆在」那一行会说清楚。
    private func stepAction(from partId: UUID, by delta: Int) -> (() -> Void)? {
        guard parts.count > 1,
              let index = parts.firstIndex(where: { $0.id == partId }) else { return nil }
        let target = index + delta
        guard parts.indices.contains(target) else { return nil }
        let next = parts[target]
        return { inspecting = next }
    }

    /// 把这个零件在图纸上原来那块抠出来。四周留 6% 余量，跟零件清单那屏的小图一个裁法
    /// （`PartsThumbnailMaker.make`）—— 两屏裁得不一样的话，用户会以为自己看的是两个零件。
    ///
    /// **抠不出来要记成 `.unavailable`，不能一声不响地返回。** 裁失败是确定性的
    /// （同一张工作图、同一块 bounds，重开几次都是同一个结果），静默返回的话
    /// `originals[partId]` 停在 nil，屏幕上就是一个永远转下去的圈，而用户不知道该不该等。
    /// 顺带记一条日志：裁跑在后台，nil 本身不带原因，不记的话事后无从查起。
    private func loadOriginal(for partId: UUID?) async {
        guard let partId, let part = parts.first(where: { $0.id == partId }) else { return }
        if case .some(.ready) = originals[partId] { return }
        // 这次根本没有图纸可抠：立刻定论，别让用户等一个不会来的东西。
        guard let work = pages?.work(for: part) else {
            originals[partId] = .unavailable
            return
        }

        originals[partId] = .loading
        let bounds = part.bounds
        let source = work
        let cropped = await Task.detached(priority: .userInitiated) {
            PartsThumbnailMaker.crop(source, normalized: bounds.insetBy(
                dx: -bounds.width * 0.06, dy: -bounds.height * 0.06
            ))
        }.value

        // 取消 ≠ 失败：用户换选了别的零件而已，把这条退回「没试过」，下次选中重来。
        guard !Task.isCancelled else {
            if case .some(.loading) = originals[partId] { originals[partId] = nil }
            return
        }
        guard let cropped else {
            originals[partId] = .unavailable
            AppLogger.shared.warning("PartsBoard", "part_original_crop_failed", metadata: [
                "partId": partId.uuidString,
                "bounds": "\(bounds)",
                "region": "\(source.region)",
                "workSize": "\(source.image.size)"
            ])
            return
        }
        originals[partId] = .ready(cropped)
    }

    /// 大图角上写什么。三种状态三句话：只有真拿到图纸原图时才敢说「对照」，
    /// 另外两种都得先讲清楚现在画的是识别结果。
    private func previewCaption(_ state: PartOriginalSheet.Original)
    -> (text: String, icon: String) {
        switch state {
        case .ready:
            return (String(localized: "点开对照"), "rectangle.on.rectangle")
        case .loading:
            return (String(localized: "图纸原图还在抠，这是识别结果"), "clock")
        case .unavailable:
            return (String(localized: "图纸原图拿不到，这是识别结果"), "photo.badge.exclamationmark")
        }
    }

    private func aspect(of image: UIImage) -> CGFloat {
        guard image.size.height > 0 else { return 1 }
        return image.size.width / image.size.height
    }

    /// 这个零件的原图现在是什么状态。字典里还没有 = 选中那一下的裁图刚要开始 ——
    /// 但没有图纸时连开始都不会开始，那就直接说拿不到，别先闪一下转圈。
    private func originalState(of partId: UUID) -> PartOriginalSheet.Original {
        if let known = originals[partId] { return known }
        let part = parts.first(where: { $0.id == partId })
        return part.flatMap { pages?.work(for: $0) } == nil ? .unavailable : .loading
    }

    private func name(of partId: UUID) -> String {
        guard let index = parts.firstIndex(where: { $0.id == partId }) else {
            return String(localized: "零件")
        }
        return parts[index].displayName(order: index)
    }

    private func beadCount(of board: PartsBoard) -> Int {
        board.placements.reduce(0) { sum, placement in
            sum + (footprints[placement.id]?.beads.count ?? 0)
        }
    }

    /// 这块板上每个色号有多少颗，多的排前面。
    ///
    /// 顺序的规矩在 `BeadColorTally` —— 颗数一样时也得排得死死的。这条色号条是用户
    /// 一个色一个色往下拼的清单，两个颗数相同的色号换了位置，他会当成已经拼过的那个，
    /// 直接跳过去。
    private var boardColors: [(key: String, count: Int)] {
        guard let board = currentBoard else { return [] }
        var counts: [String: Int] = [:]
        for placement in board.placements {
            guard let footprint = footprints[placement.id] else { continue }
            for bead in footprint.beads { counts[bead.key, default: 0] += 1 }
        }
        return BeadColorTally.ordered(counts)
    }

    /// 这块板上的每个颜色都标记完成了。空板不算拼完。
    ///
    /// 颗数从 `footprints` 数。只要有一个摆放还没算出形状，就直接算没拼完，
    /// 判法同 `pruneDoneColors` 里的 `ready`。**别学 `boardColors` 跳过缺形状的摆放**：
    /// 跳过的话颗数偏少，对号会先冒出来，等形状算完又消失。
    private func isBoardFinished(_ board: PartsBoard) -> Bool {
        finishedState(board, shapes: footprints) == true
    }

    /// 同 `isBoardFinished`，但分得清「没拼完」和「形状还没算出来、判不了」（后者返回 nil）。
    /// 一个勾都没有的板不用数豆子，肯定没拼完。
    private func finishedState(_ board: PartsBoard, shapes: [UUID: PartFootprint]) -> Bool? {
        guard let done = board.doneColors, !done.isEmpty else { return false }
        var counts: [String: Int] = [:]
        for placement in board.placements {
            guard let footprint = shapes[placement.id] else { return nil }
            for bead in footprint.beads { counts[bead.key, default: 0] += 1 }
        }
        return !counts.isEmpty && counts.allSatisfy { board.isColorDone($0.key, count: $0.value) }
    }

    /// 哪块板刚从「没拼完」变成「拼完」，就让它进整板核对（放进 `unconfirmedBoards`）。
    ///
    /// **按状态变化判，不在「勾上最后一个颜色」那一处插**：让一块板变成拼完的不止那一条路。
    /// 唯一没勾的那个颜色所在的零件被取下、挪到别的板、或者被擦光，`pruneDoneColors`
    /// 之后剩下的颜色正好全勾着，板子一样变成拼完 —— 只在勾色那儿插的话，这几条路
    /// 对号直接冒出来，核对被跳过。
    ///
    /// 第一次看到的板只记下来、不进核对：刚进这一屏时已经拼完的板，照旧直接挂对号。
    /// `boards` / `shapes` 由调用方传：`.onChange` 里拿的是它给的新值，不回头读 `boards`。
    private func trackFinishedBoards(_ boards: [PartsBoard], shapes: [UUID: PartFootprint]) {
        var next = lastFinished
        for board in boards {
            guard let finished = finishedState(board, shapes: shapes) else { continue }
            if finished, next[board.id] == false { unconfirmedBoards.insert(board.id) }
            next[board.id] = finished
        }
        if next != lastFinished { lastFinished = next }
    }

    /// 板子上和板号旁边要不要显示对号：拼完了，而且用户已经确认过。
    private func showsFinishedMark(_ board: PartsBoard) -> Bool {
        !unconfirmedBoards.contains(board.id) && isBoardFinished(board)
    }

    /// 这块板正在「整板高亮、等确认」：颜色全勾完了还没确认，而且用户没在单看某一个色。
    ///
    /// 先看有没有单选一个色、再查集合，最后才数豆子：绝大多数时候前两步就返回了，
    /// `isBoardFinished` 那一遍就省了。
    private func isReviewing(_ board: PartsBoard) -> Bool {
        highlightKey == nil && unconfirmedBoards.contains(board.id) && isBoardFinished(board)
    }

    /// 板上（和电视上）点亮哪些色号。选了一个色就是那一个；整板核对时是板上所有色号 ——
    /// 全部按高亮的样子画：方块画满、粗格线压在豆子上面、零件编号让路，数格子核对最清楚。
    private func highlightKeys(for board: PartsBoard) -> Set<String> {
        if let highlightKey { return [highlightKey] }
        guard isReviewing(board) else { return [] }
        var keys: Set<String> = []
        for placement in board.placements {
            for bead in footprints[placement.id]?.beads ?? [] { keys.insert(bead.key) }
        }
        return keys
    }

    private func label(for key: String) -> String {
        key == "#any" ? String(localized: "任意色") : key
    }

    /// 高亮是给「当前这块板」选的，板上没这个色号了就得取消掉。
    ///
    /// 不取消的话：板上每颗豆子都不匹配，于是**整块板压成一片灰**（投到电视上就是一整面灰墙，
    /// 看着像崩了）；而色号条是按当前板算的，那个 chip 已经不在了 ——
    /// 提示还写着「再点一下取消」，却没有东西可以点。用户得随便选个别的颜色再取消才出得来。
    private func dropHighlightIfGone() {
        guard let key = highlightKey else { return }
        if !boardColors.contains(where: { $0.key == key }) { highlightKey = nil }
    }

    /// 形状缓存的失效条件：只跟「哪个零件、转了几次」有关。
    /// 位置故意不算进来 —— 拖动时每挪一格都重算一遍所有零件的形状，会直接卡住。
    ///
    /// 擦 / 补格子改的是格子内容，这里看不见，所以带上 `cellsRevision` 那个计数。
    /// 直接去数格子是不行的：这一句每渲染一帧都要算一次，而单图纸模式一张图纸七万格。
    private var shapeSignature: String {
        boards.flatMap { board in
            board.placements.map { "\($0.id)|\($0.partId)|\($0.turns)|\($0.isMirrored)" }
        }.joined(separator: ",") + "#\(cellsRevision)"
    }

    /// 板子的现状。任何一处摆放变了（位置、转向、增删、换板尺寸、松紧、格子内容）都会变，
    /// 拿它当「该重算一遍还站不站得住」的触发条件 —— 比在八个改板子的地方各记一笔可靠。
    private var layoutSignature: String {
        var signature = "\(spacing.rawValue)|\(cellsRevision)"
        for board in boards {
            signature += "|\(board.cols)x\(board.rows)"
            for placement in board.placements {
                signature += "|\(placement.id)@\(placement.col),\(placement.row),\(placement.turns),\(placement.isMirrored)"
            }
        }
        return signature
    }

    private func refreshInvalid() {
        let found = PartsBoardRepair.offendingPlacements(in: boards, parts: parts, spacing: spacing)
        if invalidPlacements != found { invalidPlacements = found }
    }

    /// 跟板上现在的颗数对不上的「已完成」标记，在这儿一并作废。
    ///
    /// 不作废的话那个勾会诈尸：零件被拿下来、色号被擦光、或者颗数改了又改回来之后，标记
    /// 还留在数据里，等颗数正好对上勾就自己回来了 —— 而用户根本没拼过它，照着勾跳过去
    /// 正好漏一色。
    private func pruneDoneColors(using shapes: [UUID: PartFootprint]) {
        var changed = false
        for index in boards.indices where boards[index].doneColors != nil {
            var counts: [String: Int] = [:]
            var ready = true
            for placement in boards[index].placements {
                guard let footprint = shapes[placement.id] else { ready = false; break }
                for bead in footprint.beads { counts[bead.key, default: 0] += 1 }
            }
            // 这块板上还挂着已经不在图纸里的零件（`makeFootprints` 找不到 partId 就跳过它），
            // 此刻数出来的颗数是缺的，照着它删等于把用户刚打的勾抹掉。`revalidateBoards` 里的
            // `PartsBoardRepair` 会把这种孤儿摆放摘掉，签名一变这里再跑一次 —— 这条依赖别断，
            // 断了这些标记就再也清不掉。
            guard ready else { continue }
            var board = boards[index]
            board.pruneDoneColors(matching: counts)
            // **没变就别写**：零件增删 / 转向 / 换板 / 擦补格子都会跑到这儿，无条件写回会把
            // 「有没有改过、要不要存盘」那个标记一直顶起来，白存一整张图纸的 JSON。
            guard board.doneColors != boards[index].doneColors else { continue }
            boards[index] = board
            changed = true
        }
        // 作废了就立刻落盘，理由同 `revalidateBoards`：库里那份跟屏幕上不一致本身就是坑
        //（投屏、导出、下次进来读到的都是旧的）。而「永久作废」不写下去就不叫永久。
        if changed { onPersist() }
    }

    /// 这个零件挪了位置 / 转了向，它用到的那几个色号的「已完成」标记跟着作废。
    ///
    /// 颗数一颗没变，所以 `pruneDoneColors` 那条路发现不了；而它认的 `shapeSignature`
    /// 又故意不含位置（见 `shapeSignature` 的注释），挪一下连跑都不会跑。可板上的豆子
    /// 是照着原来那个位置按上去的 —— 零件一挪，那片豆子整个要重摆，勾还挂着的话用户
    /// 下次接着拼时会直接跳过它。
    ///
    /// 只清这个零件用到的色号：同一块板上别的色跟这次挪动没关系，一并清掉的话用户
    /// 得重打一遍勾。
    ///
    /// 旋转那条路进来时 `footprints` 还是转之前那份（要等 `.task` 重算），不影响 ——
    /// 转向不改色号，前后用到的色号是同一批。
    private func clearDoneColors(touchedBy placementId: UUID) {
        guard boards.indices.contains(boardIndex),
              boards[boardIndex].doneColors != nil,
              let footprint = footprints[placementId] else { return }
        var board = boards[boardIndex]
        for key in Set(footprint.beads.map(\.key)) { board.clearColorDone(key) }
        guard board.doneColors != boards[boardIndex].doneColors else { return }
        boards[boardIndex] = board
        onPersist()
    }

    private func makeFootprints() -> [UUID: PartFootprint] {
        var result: [UUID: PartFootprint] = [:]
        for board in boards {
            for placement in board.placements {
                guard let part = parts.first(where: { $0.id == placement.partId }) else { continue }
                result[placement.id] = part.footprint(for: placement)
            }
        }
        return result
    }

    /// 色号 → 颜色。**MARD 不能走 `findColor(byCode:preferSystem:)`** ——
    /// 那个重载在 `preferSystem == .mard` 时直接返回 nil，走它的话整块板会是一片黑。
    private func makeColorCache() -> [String: Color] {
        var result: [String: Color] = ["#any": Theme.ColorToken.Morandi.mauve]
        for part in parts {
            for row in part.cells {
                for cell in row {
                    guard case .code(let code) = cell, result[code] == nil else { continue }
                    let bead = colorSystem == .mard
                        ? inventoryManager.findColor(byMardCode: code)
                        : inventoryManager.findColor(byCode: code, preferSystem: colorSystem)
                    result[code] = bead?.color ?? Theme.ColorToken.Surface.strong
                }
            }
        }
        return result
    }

    // MARK: - 排版

    /// 所有**能摆**的零件都上板之后（见 `unplaced`，它滤掉了一颗豆子都没有的空零件），
    /// 下半屏默认停在「颜色」。
    ///
    /// 到这一步零件条已经没什么可做了，而用户接下来干的事就是抓一把豆子按色往板上按
    /// —— 那正是「颜色」这一页。默认停在「零件」的话，他要先想到去切一下页签，
    /// 才看得见色号条和「标记已完成」。
    ///
    /// **只在形状算完那一下切，不在「最后一个零件落位」那一下切。** 零件条是点一下放
    /// 一个，用户是在同一个位置连着点的；落位当场换页的话，零件条（横条或分栏时的网格）
    /// 会原地从零件缩略图变成色号，他的下一下点击就落到色号上了 —— 轻则整块板莫名压成灰
    /// （连着电视的话那头也一起灰），重则落在「标记已完成」上，把一个从没拼过的色
    /// 标成拼完了。而这个标记本来就是为了防漏色。
    ///
    /// 页签上那个「完成 3/12」已经把线索给到了，不必再抢一次焦点：进这一屏时零件早就
    /// 全摆好是常态（自动排版一次排完），那一次切换覆盖的正是绝大多数情况。
    ///
    /// **只做一次**（`didAutoShowColors`，跟着这一屏走，不跟着图纸存）：形状每变一次
    /// `.task(id: shapeSignature)` 就重跑一次，不挡的话用户自己切回「零件」之后，
    /// 转一下零件、擦一格豆子就会把他推走。
    private func showColorsIfAllPlaced() {
        guard !didAutoShowColors, !parts.isEmpty, !boards.isEmpty, unplaced.isEmpty else { return }
        didAutoShowColors = true
        tab = .colors
    }

    private func autoPackIfNeeded() {
        guard !didAutoPack else { return }
        didAutoPack = true
        guard boards.isEmpty, !parts.isEmpty else { return }
        let size = BeadBoardSize(cols: savedCols, rows: savedRows)
        let used = spacing
        // 用 `keeping` 而不是「每个零件一份」：这一屏进来之前用户可能已经复制过零件
        //（复制完退出去、再进来），份数记在零件上，排的时候要按它排满。
        let packed = PartsBoardPacker.pack(pieces: PartsBoardPacker.Piece.keeping(parts.filter(\.hasCells), from: boards),
                                           size: size, spacing: used, layout: preferredLayout)
        boards = packed.boards
        // 一块板都没排出来（零件全都放不进去）就是「还没排过」，那一档不能落定 ——
        // 落定了 `spacing` 就不再听偏好，用户在菜单里换档会变成点了没反应。
        boardSpacing = packed.boards.isEmpty ? nil : used
        boardIndex = 0
        if !packed.unplaced.isEmpty {
            flash(unplacedNote(packed.unplaced.count, spacing: used))
        }
    }

    /// 「有几个零件没摆上去」该怎么说。
    ///
    /// 紧凑档放不下就是真的比板子大，只能换板。但默认/宽松档的可用区比板子小一圈，
    /// 一个 49 宽的零件在 50×50 板上紧凑放得下、默认放不下 —— 这时候让用户去买大板子
    /// 是把他往最贵的那条路上推，而最便宜的出路（退一档，板子不用换）反倒没人告诉他。
    private func unplacedNote(_ count: Int, spacing: BoardSpacing) -> String {
        spacing == .tight
            ? String(localized: "有 \(count) 个零件超出板子尺寸，请更换更大的板子")
            : String(localized: "有 \(count) 个零件在\(spacing.label)间距下无法放入，请调小间距或更换更大的板子")
    }

    private func repackAll() {
        guard let target = repackTarget else { return }
        repackTarget = nil
        savedCols = target.size.cols
        savedRows = target.size.rows
        // 理由同 `addBoard` —— 记在用户按下「重新排」之后，不记在他填完数的时候。
        customSizes = BeadBoardSize.remember(target.size, in: customSizes)
        // 只有用户亲手选了松紧才动偏好，理由见 `preferredSpacing` 和 `RepackTarget.pickedSpacing`。
        // 写在确认之后：弹窗上点「取消」不该改任何东西。
        if target.pickedSpacing { preferredSpacing = target.spacing }
        // 排法不跟着图纸存（见 `preferredLayout`），偏好照写不误：这一支下面就按它排，
        // 而别的路子里 `target.layout` 本来就是从它取的，写回去等于没动。
        preferredLayout = target.layout
        // 按板上现有的份数排：复制出来的那份、镜像过的那份都得留着（见 `PartsBoardPacker.Piece`）。
        let packed = PartsBoardPacker.pack(pieces: PartsBoardPacker.Piece.keeping(parts.filter(\.hasCells), from: boards),
                                           size: target.size, spacing: target.spacing,
                                           layout: target.layout)
        boards = packed.boards
        boardSpacing = packed.boards.isEmpty ? nil : target.spacing
        boardIndex = 0
        selection = nil
        highlightKey = nil
        // 零件全被重新分了一遍板，勾着的那几个已经不是用户当初勾的那件事了
        endPicking()
        endBoardPicking()
        resetView()
        // 说清「按哪一档排的、排成几块」：换松紧最直观的反馈就是板数变了几块，
        // 而看到板数之前用户得先确认自己换的那一档真的生效了。排列方式同理，而且更要紧
        // —— 多用一两块板正是「按编号排」换来的，不说的话这笔账会算到间距头上。
        // 有摆不下的也照样报板数 —— 这一下是销毁性的（手动挪的位置全没了），
        // 只说坏消息不说结果的话，用户不知道自己现在手上还剩什么。
        flash(packed.unplaced.isEmpty
              ? String(localized: "已按\(target.spacing.label)间距、\(target.layout.label)排好，共 \(packed.boards.count) 块板")
              : String(localized: "已按\(target.spacing.label)间距、\(target.layout.label)排好 \(packed.boards.count) 块板，还有 \(packed.unplaced.count) 个未能放入"))
    }

    /// 把还没摆的零件接着往板上放：先塞现有的板，塞不下再开新的。
    ///
    /// **这条路不认排列方式**（`preferredLayout`），一直是先大后小往空隙里塞。
    /// 往已经摆好的板的缝里塞东西，破坏的正是按编号排唯一保证的那件事 ——
    /// 「一块板装连着的一段号」：新塞进去的零件号比板上已有的都大，塞完那块板上的号
    /// 就断了。硬按号塞还比先大后小塞得少。选了按编号排还想要整齐的号，
    /// 走的是旁边那条「摆到新板」。
    private func fillRemaining() {
        let size = currentBoard?.size ?? BeadBoardSize(cols: savedCols, rows: savedRows)
        let used = spacing
        var occupancies = boards.map { PartsBoardPacker.occupancy(of: $0, parts: parts, spacing: used) }
        var added = 0
        // 认的是**全部**零件而不是待摆的那几个：板上归谁是由板上已经摆着的东西决定的。
        let groups = PartsBoardPacker.groups(in: parts)

        // 摆放规矩（先大后小、先原方向后转 90°、先塞现有板再开新板、不同组不同板）
        // 全在 packer 里。只有一条跟 `pack` 不一样：那边一组一组排，插件板落在最后；
        // 这里是各组混着按大小来的，板的次序不一定。
        for item in PartsBoardPacker.ordered(pieces: remainingPieces(of: unplaced)) {
            if PartsBoardPacker.placeOne(item.piece.part, mirrored: item.piece.mirrored, footprint: item.footprint, into: &boards,
                                         occupancies: &occupancies, size: size, spacing: used,
                                         groups: groups) != nil {
                added += 1
            }
        }
        if !boards.isEmpty { boardSpacing = used }

        flash(added > 0
              ? String(localized: "已新增摆放 \(added) 个")
              : unplacedNote(unplacedCount, spacing: used))
    }

    private func togglePick(_ id: UUID) {
        if picks.contains(id) { picks.remove(id) } else { picks.insert(id) }
    }

    private func endPicking() {
        picking = false
        picks = []
    }

    /// 多选之后落位。两条路只差一件事：动不动已经摆好的板。
    /// 多选之后落位。**摆上去的取消勾选，没摆上的原样勾着。**
    ///
    /// 早先是动手之前先 `endPicking()`：板子放不下时提示写着「可改为『摆到新板』」，
    /// 而那个按钮已经跟多选态一起消失了，勾也全没了 —— 用户要照着提示做，得重新
    /// 点「选择」再把刚才那几个一个个勾回来。留着没摆上的那几个还顺带回答了
    /// 「是哪几个没摆上」：条里同时躺着他本来就没勾的零件，长得一模一样。
    private func placePicked(onNewBoard: Bool) {
        let chosen = pickedParts
        guard !chosen.isEmpty else { return }
        picks = onNewBoard ? placeOnNewBoards(remainingPieces(of: chosen)) : placeOnCurrentBoard(chosen)
        if picks.isEmpty { picking = false }
    }

    /// 把这一批塞进当前这块板的空隙里。**塞不下的就留在零件条里，不替他开新板** ——
    /// 用户刚按的那个按钮上写着板号，东西却落到另一块板上，比放不下更难受。
    ///
    /// - Returns: 没摆上的那几个。
    @discardableResult
    private func placeOnCurrentBoard(_ chosen: [BeadPart]) -> Set<UUID> {
        guard boards.indices.contains(boardIndex) else { return Set(chosen.map(\.id)) }
        let used = spacing
        var occupancy = PartsBoardPacker.occupancy(of: boards[boardIndex], parts: parts, spacing: used)
        var added = 0
        var missed: Set<UUID> = []

        // 先大后小、原方向优先，跟自动排走的是同一套规矩。复制过的零件还差几份就摆几份。
        for item in PartsBoardPacker.ordered(pieces: remainingPieces(of: chosen)) {
            let options = PartsBoardPacker.candidates(for: item.piece.part, mirrored: item.piece.mirrored,
                                                      footprint: item.footprint)
            guard let hit = PartsBoardPacker.fit(options, in: occupancy) else {
                missed.insert(item.piece.part.id)
                continue
            }
            boards[boardIndex].placements.append(PartPlacement(
                partId: item.piece.part.id, col: hit.col, row: hit.row,
                turns: hit.candidate.turns, mirrored: hit.candidate.mirrored
            ))
            occupancy.add(hit.candidate.footprint, col: hit.col, row: hit.row)
            added += 1
        }
        if added > 0 { boardSpacing = used }

        if missed.isEmpty {
            flash(String(localized: "已摆上 \(added) 个"))
        } else if added == 0 {
            flash(String(localized: "板 \(boardIndex + 1) 已放不下这 \(missed.count) 个，可改为「摆到新板」"))
        } else {
            flash(String(localized: "已摆上 \(added) 个，还有 \(missed.count) 个这块板放不下"))
        }
        return missed
    }

    /// 另起板子摆这一批。**这里一格都不动已经摆好的板** —— 用户走这条路多半正是因为
    /// 不想让它们回到原来那块板上（从板上取下来的零件，单点回去还是落回这块板）。
    /// 从板上「移到新板」那条路要先摘走原摆放，那一步在调用方做，而且要等这里排完
    /// 才知道摘哪几个（见 `movePickedToNewBoard`）。
    /// 一块新板装不下就再开一块，摆法跟进屏自动排是同一条路。
    ///
    /// - Returns: 没摆上的那几个**零件 id**（比板子还大的）。同一个零件的几份只出现一次 ——
    ///   几份的包围盒一样大，要么全摆得下，要么全摆不下，所以按零件算不会漏。
    @discardableResult
    private func placeOnNewBoards(_ chosen: [PartsBoardPacker.Piece]) -> Set<UUID> {
        let size = currentBoard?.size ?? BeadBoardSize(cols: savedCols, rows: savedRows)
        let used = spacing
        // 按零件编号重排一遍再交给 packer。「按编号排」认的就是传进来的次序
        // （见 `PartsBoardPacker.numberedPack`），而从板上勾走的那几个是按**摆放**顺序来的
        // —— 直接传进去，新板装的就不是连着的一段号，用户刚选的那一档等于没选。
        // 同一个零件复制过的话会出现不止一份，所以是排序，不是按 id 从 `parts` 里筛。
        let ids = Set(chosen.map(\.part.id))
        let ordered = chosen.enumerated().sorted {
            let lhs = partOrder[$0.element.part.id] ?? 0, rhs = partOrder[$1.element.part.id] ?? 0
            return lhs != rhs ? lhs < rhs : $0.offset < $1.offset
        }.map(\.element)
        let packed = PartsBoardPacker.pack(pieces: ordered, size: size,
                                           spacing: used, layout: preferredLayout)
        guard !packed.boards.isEmpty else {
            flash(unplacedNote(ordered.count, spacing: used))
            return ids
        }

        let first = boards.count
        boards.append(contentsOf: packed.boards)
        boardSpacing = used
        // 切到新板里的第一块（一批可能开出好几块，拼是从第一块开始的）——
        // 不切的话屏幕上一点变化都没有，用户不知道东西去哪了
        switchTo(first)

        let placed = ordered.count - packed.unplaced.count
        var lines = [String(localized: "已新增 \(packed.boards.count) 块板，摆上 \(placed) 个零件")]
        if !packed.unplaced.isEmpty {
            lines.append(unplacedNote(packed.unplaced.count, spacing: used))
        }
        flash(lines.joined(separator: "；"))
        return Set(packed.unplaced)
    }

    /// 点了零件条里的一个零件：落到当前这块板上；这块满了就新开一块并切过去。
    ///
    /// **落位之后不选中它。** 选中会把整条零件条换成那个零件的大图（见 `bottomPanel(fillsHeight:)`），
    /// 于是「接着点下一个」变成「先点收起，再点下一个」—— 一次点击换来的是每放一个零件
    /// 多一次点击，而「还有 N 个没摆」那句恰好在它最该确认放成功的时候消失。
    /// 放成功的证据在板上：那儿多了一块带号的零件，条里少了一个。
    private func place(_ part: BeadPart) {
        // 这里只认**当前这块板**（用户点的时候看着的就是它），所以不走 packer 的
        // placeOne（那个会挨块板试过去）；「怎么摆」的规矩还是共用 packer 那一份。
        let options = PartsBoardPacker.candidates(for: part, mirrored: missingMirrors(of: part).first ?? false)
        let used = spacing

        if let board = currentBoard,
           let hit = PartsBoardPacker.fit(
               options, in: PartsBoardPacker.occupancy(of: board, parts: parts, spacing: used)) {
            boards[boardIndex].placements.append(PartPlacement(
                partId: part.id, col: hit.col, row: hit.row,
                turns: hit.candidate.turns, mirrored: hit.candidate.mirrored
            ))
            return
        }

        let size = currentBoard?.size ?? BeadBoardSize(cols: savedCols, rows: savedRows)
        guard let hit = PartsBoardPacker.fit(
            options, in: BoardOccupancy(cols: size.cols, rows: size.rows, spacing: used)) else {
            flash(unplacedNote(1, spacing: used))
            return
        }
        var board = PartsBoard(size: size)
        board.placements.append(PartPlacement(
            partId: part.id, col: hit.col, row: hit.row,
            turns: hit.candidate.turns, mirrored: hit.candidate.mirrored
        ))
        boards.append(board)
        boardSpacing = used
        // switchTo 顺手把选中清掉了，正是这里要的（理由见函数头注释）
        switchTo(boards.count - 1)
        flash(String(localized: "这块板已放不下，已新开一块。"))
    }

    /// 自己填的那块板落地：记进「自己填过的」，再按当初点的是哪一条走。
    ///
    /// 在 sheet 的 `onDismiss` 里跑（理由见挂载处），这时 `customSizeTarget` 已经被清成
    /// nil 了，所以「点的是哪一条」跟着填好的格数一起存进 `pendingCustomSize`。
    /// 直接划走没按「确定」时它是 nil，什么都不做。
    private func applyCustomSize() {
        guard let pending = pendingCustomSize else { return }
        pendingCustomSize = nil
        let size = pending.size
        switch pending.target {
        case .addBoard:
            addBoard(size: size)
        case .repack:
            // 跟菜单里点常见规格走同一个确认弹窗 —— 重排会把手动挪过的位置全抹掉，
            // 「自己填的」不该因为多打了两个数就跳过这一问。
            repackTarget = RepackTarget(size: size, spacing: spacing,
                                        pickedSpacing: false, layout: preferredLayout)
        }
    }

    private func addBoard(size: BeadBoardSize) {
        let used = spacing
        savedCols = size.cols
        savedRows = size.rows
        // 「最近使用」记的是**真的用上了哪几块板**，不是「填过哪几个数」：填完在确认弹窗上
        // 点了取消的那个尺寸不该被置顶，而菜单里点已有的那块该挪到最前。所以记在这儿，
        // 不记在填数那一屏关掉的时候。常见规格 `remember` 会自己跳过。
        customSizes = BeadBoardSize.remember(size, in: customSizes)
        boards.append(PartsBoard(size: size))
        boardSpacing = used
        switchTo(boards.count - 1)
    }

    private func switchTo(_ index: Int) {
        guard boards.indices.contains(index) else { return }
        boardIndex = index
        selection = nil
        // 勾的是这块板上的摆放，换一块板它们就不在眼前了
        endBoardPicking()
        dropHighlightIfGone()
        resetView()
    }

    private func clearCurrentBoard() {
        guard boards.indices.contains(boardIndex) else { return }
        boards[boardIndex].placements = []
        selection = nil
        highlightKey = nil
        // 板上一个摆放都没有了，多选面板会停在「已选 0 个」加两个灰按钮上，出不去
        endBoardPicking()
    }

    private func removeCurrentBoard() {
        guard boards.indices.contains(boardIndex), boards.count > 1 else { return }
        boards.remove(at: boardIndex)
        switchTo(min(boardIndex, boards.count - 1))
    }

    /// 整块板左右翻过来：每个零件按板上看到的样子翻（规则同 `reorientSelected`），
    /// 位置也左右对调。找不到零件、或者格子已经擦空的摆放原样不动：它们不画也不占格，
    /// 会被 `PartsBoardRepair` 摘掉。
    ///
    /// 有的用户就是照图纸的镜像拼。翻的是板子本身，不是只翻投影：
    /// 手机和投影要是一正一反，低头抬头左右对不上，肯定按错。
    ///
    /// 留边和间距左右对称，原来放得下，翻过来照样放得下，不用重排。
    ///
    /// 「已完成」的勾整块清掉。道理跟 `clearDoneColors` 一样：板上已经按好的豆子是照
    /// 原来的位置按的，零件一动，勾还挂着的话用户续拼会直接跳过那个色。区别在于
    /// `clearDoneColors` 只动了一个零件，所以只清它用到的色号；这里每个零件都动了，
    /// 只能整块清。颗数一颗没变，`pruneDoneColors` 认不出来，得在这里清。
    private func mirrorCurrentBoard() {
        guard boards.indices.contains(boardIndex) else { return }
        let hadDoneColors = boards[boardIndex].doneColors != nil
        boards[boardIndex].doneColors = nil
        let cols = boards[boardIndex].cols
        let affected = Set(boards[boardIndex].placements.map(\.partId))
        let before = boards
        boards[boardIndex].placements = boards[boardIndex].placements.map { old in
            guard let part = parts.first(where: { $0.id == old.partId }) else { return old }
            let oldFootprint = part.footprint(for: old)
            let newMirrored = !old.isMirrored
            let newTurns = 4 - old.turns
            let newFootprint = part.footprint(turns: newTurns, mirrored: newMirrored)
            guard !oldFootprint.isEmpty, !newFootprint.isEmpty else { return old }
            // 有豆子那一块原来占 [left, left + width)，翻过来占 [cols - left - width, cols - left)
            let left = old.col + oldFootprint.minCol
            let col = cols - left - oldFootprint.width - newFootprint.minCol
            let row = old.row + oldFootprint.minRow - newFootprint.minRow
            return PartPlacement(id: old.id, partId: old.partId, col: col, row: row,
                                 turns: newTurns, mirrored: newMirrored)
        }
        for id in affected { syncMirrors(of: id, before: before) }
        // 勾作废了就立刻落盘，同 `clearDoneColors`
        if hadDoneColors { onPersist() }
    }

    /// 有勾就先问一句再翻：几个晚上的进度标记一下子没了，用户得先知道。
    /// 没勾就直接翻，翻错了再点一次就回来，不用多一步。
    private func requestMirrorCurrentBoard() {
        if currentBoard?.doneColors != nil {
            confirmMirror = true
        } else {
            mirrorCurrentBoard()
        }
    }

    /// 板上翻过 / 复制过之后，零件上记的镜像情况跟着改（见 `PartCopyEdit.syncMirrors`）
    private func syncMirrors(of partId: UUID, before: [PartsBoard]) {
        guard let index = parts.firstIndex(where: { $0.id == partId }) else { return }
        var part = parts[index]
        PartCopyEdit.syncMirrors(
            of: &part, before: PartCopyEdit.placedMirrors(of: partId, in: before), boards: boards)
        if part != parts[index] { parts[index] = part }
    }

    // MARK: - 选中之后能干的事

    /// 转向 / 镜像当前选中的这份。
    ///
    /// 镜像是**按板上看到的样子左右翻**，不是在零件自己的方向上翻：零件躺倒放着的时候，
    /// 在它自己的方向上左右翻，板上看着是上下翻了，跟按钮上画的对不上。
    /// 形状的约定是「先翻、再转」（`BeadPart.footprint(turns:mirrored:)`），
    /// 板上左右翻一下等于 H·R^t·H^m = R^(-t)·H^(1-m)，所以翻的时候转向要跟着取反。
    private func reorientSelected(quarterTurns: Int, mirror: Bool = false) {
        guard let id = selection,
              boards.indices.contains(boardIndex),
              let index = boards[boardIndex].placements.firstIndex(where: { $0.id == id }),
              let part = parts.first(where: { $0.id == boards[boardIndex].placements[index].partId })
        else { return }

        let before = boards
        let old = boards[boardIndex].placements[index]
        let oldFootprint = part.footprint(for: old)
        let newMirrored = mirror ? !old.isMirrored : old.isMirrored
        let newTurns = (mirror ? 4 - old.turns : old.turns) + quarterTurns
        let newFootprint = part.footprint(turns: newTurns, mirrored: newMirrored)
        guard !newFootprint.isEmpty else { return }

        // 转完尽量还在原地：让新旧两块的中心对上，不然零件会莫名其妙跳到别处
        let centerCol = Double(old.col + oldFootprint.minCol) + Double(oldFootprint.width) / 2
        let centerRow = Double(old.row + oldFootprint.minRow) + Double(oldFootprint.height) / 2
        let col = Int((centerCol - Double(newFootprint.width) / 2).rounded()) - newFootprint.minCol
        let row = Int((centerRow - Double(newFootprint.height) / 2).rounded()) - newFootprint.minRow

        let occupancy = PartsBoardPacker.occupancy(of: boards[boardIndex], parts: parts,
                                                   spacing: spacing, ignoring: id)
        if occupancy.canPlace(newFootprint, col: col, row: row) {
            boards[boardIndex].placements[index] = PartPlacement(
                id: id, partId: old.partId, col: col, row: row, turns: newTurns, mirrored: newMirrored
            )
            if mirror { syncMirrors(of: old.partId, before: before) }
            clearDoneColors(touchedBy: id)
        } else if let spot = PartsBoardPacker.firstFit(newFootprint, occupancy: occupancy) {
            boards[boardIndex].placements[index] = PartPlacement(
                id: id, partId: old.partId, col: spot.col, row: spot.row, turns: newTurns, mirrored: newMirrored
            )
            if mirror { syncMirrors(of: old.partId, before: before) }
            clearDoneColors(touchedBy: id)
            flash(mirror
                  ? String(localized: "原位置无法镜像，已移至空余位置。")
                  : String(localized: "原位置无法旋转，已移至空余位置。"))
        } else {
            // 没转成 / 没翻成，板上什么都没变 —— 勾不能动。
            flash(mirror
                  ? String(localized: "镜像后放不下，请先移开其他零件。")
                  : String(localized: "旋转后放不下，请先移开其他零件。"))
        }
    }

    /// 选中的这份再摆一份，朝向和镜像跟它一样。
    ///
    /// 份数写在**零件**上（`BeadPart.copies`），不是靠数板上摆了几份：摆放随时会因为重排
    /// 放不下、格子被擦空、用户取下一份而消失，份数跟着丢的话，多拼的那份和它那份豆子
    /// 就一声不响地没了。板上那一份只是「这一份现在摆在这儿」。
    ///
    /// 先塞当前这块板，塞不下再开一块同样大的新板 —— 跟零件条点一下落位是同一个规矩
    /// （见 `place`）。朝向先试跟原来一样的，放不下再转 90°。
    ///
    /// **摆完选中新的那份**：跟 `place` 不选中正好相反。这里用户手上正选着一个零件，
    /// 复制完要是还选着原来那个，新的那份落在板上哪儿他得自己找；选中新的，亮边直接指给他看。
    private func duplicateSelected() {
        guard let id = selection,
              let source = currentBoard?.placements.first(where: { $0.id == id }),
              let index = parts.firstIndex(where: { $0.id == source.partId }) else { return }
        let part = parts[index]
        let options = [source.turns, source.turns + 1].map { turns in
            PartsBoardPacker.Candidate(turns: turns, mirrored: source.isMirrored,
                                       footprint: part.footprint(turns: turns, mirrored: source.isMirrored))
        }
        let used = spacing
        let total = part.copyCount + 1

        if let board = currentBoard,
           let hit = PartsBoardPacker.fit(
               options, in: PartsBoardPacker.occupancy(of: board, parts: parts, spacing: used)) {
            let copy = PartPlacement(partId: part.id, col: hit.col, row: hit.row,
                                     turns: hit.candidate.turns, mirrored: hit.candidate.mirrored)
            parts[index].copies = total
            let before = boards
            boards[boardIndex].placements.append(copy)
            syncMirrors(of: part.id, before: before)
            selection = copy.id
            flash(String(localized: "已复制，现在共 \(total) 份"))
            return
        }

        let size = currentBoard?.size ?? BeadBoardSize(cols: savedCols, rows: savedRows)
        guard let hit = PartsBoardPacker.fit(
            options, in: BoardOccupancy(cols: size.cols, rows: size.rows, spacing: used)) else {
            flash(unplacedNote(1, spacing: used))
            return
        }
        let copy = PartPlacement(partId: part.id, col: hit.col, row: hit.row,
                                 turns: hit.candidate.turns, mirrored: hit.candidate.mirrored)
        parts[index].copies = total
        let boardNumber = boards.count + 1
        var board = PartsBoard(size: size)
        board.placements.append(copy)
        let before = boards
        boards.append(board)
        syncMirrors(of: part.id, before: before)
        boardSpacing = used
        switchTo(boards.count - 1)
        selection = copy.id
        flash(String(localized: "这块板已放不下，已复制到新的第 \(boardNumber) 块板，现在共 \(total) 份"))
    }

    /// 少拼一份。零件条里长按复制过的零件走这条。
    ///
    /// 只减份数，不动板上的摆放：条里那几份本来就没摆上板。减到只剩一份时把字段清回 nil，
    /// 跟没复制过的零件存成同一个样子。
    private func dropCopy(of partId: UUID) {
        guard let index = parts.firstIndex(where: { $0.id == partId }),
              parts[index].copyCount > 1 else { return }
        let next = parts[index].copyCount - 1
        parts[index].copies = next > 1 ? next : nil
        // 剩下的都摆上了而朝向一样，说明不拼的是相反的那份，标记要跟着作废 ——
        // 留着的话，下次取下一份再摆，它会自己翻过来
        syncMirrors(of: partId, before: boards)
        flash(next > 1
              ? String(localized: "这个零件改为拼 \(next) 份")
              : String(localized: "这个零件改为只拼 1 份"))
    }

    /// 零件的格子被改过之后，板上跟着要处理的事。
    ///
    /// 判定本身在 `PartsBoardRepair`，这里只负责说人话。**判定必须只有一份**：
    /// 改格子的入口有两个（这一屏、以及核对颜色那屏），而只有这一屏看得见板子 ——
    /// 各写各的话，从核对页改出来的粘连没有任何地方会发现（见 `revalidateBoards`）。
    private func afterCellsChanged() {
        cellsRevision += 1
        colorCache = makeColorCache()
        let outcome = PartsBoardRepair.repair(boards: &boards, parts: parts, spacing: spacing)
        footprints = makeFootprints()
        refreshInvalid()
        if !boards.contains(where: { $0.placements.contains { $0.id == selection } }) {
            selection = nil
        }
        dropHighlightIfGone()
        if let note = note(for: outcome) { flash(note) }
    }

    /// 进这一屏就先给所有板子做一次体检。
    ///
    /// 这不是重复劳动：从**核对颜色**那屏擦 / 补过的格子，改完时人还在那一屏，板子
    /// 是在背后被改的 —— 那条路上没有任何地方会发现「这两个零件现在贴上了」。
    /// 用户下次看到板子就是在这儿，那就在这儿兜住，并且说清楚动了什么。
    private func revalidateBoards() {
        guard !boards.isEmpty else { return }
        let outcome = PartsBoardRepair.repair(boards: &boards, parts: parts, spacing: spacing)
        refreshInvalid()
        // **没动过就别写盘。** 挪不开的那种（`outcome` 是空的、但板上还有站不住的）
        // 每次进屏都会走到这儿，而写一次是整张图纸的 JSON —— 白写，还每次都把
        // `dirty` 顶起来。
        guard !outcome.isEmpty else { return }
        footprints = makeFootprints()
        dropHighlightIfGone()
        if let note = note(for: outcome) { flash(note) }
        // 修完就存。屏幕上已经跟用户说「挪到旁边空地了」，库里却还是那份挨着的布局 ——
        // 下次进来虽然会再修一遍（这一句是幂等的），但两边不一致本身就是个坑：
        // 备份、投屏、导出读到的都是没修过的那份。
        onPersist()
    }

    /// 体检动过什么，就跟用户说什么。
    ///
    /// **三件事各说各的，不挑一件说。** 早先是按「挨着 > 挪走 > 拿下来」只说最要紧的一条，
    /// 而「拿下来」恰恰是唯一没有别的地方看得见的：零件从板上消失，也不会回到零件条
    ///（那条只列还有豆子的），板头的计数悄悄少一个。挨着的那种反而有红边和常驻提示，
    /// 根本不缺这一句 —— 所以它压根不进这条提示。
    private func note(for outcome: PartsBoardRepair.Outcome) -> String? {
        var lines: [String] = []
        // 数的是零件不是摆放：复制过的零件一次会摘掉好几份，说「有 2 个零件已无豆子」
        // 而清单里只有 1 个，用户会去找那个不存在的零件。
        let removed = Set(outcome.removed).count
        let orphaned = Set(outcome.orphaned).count
        if removed > 0 {
            lines.append(String(localized: "有 \(removed) 个零件已无豆子，已从板上移除（如需恢复，请返回「核对颜色」页面补充格子）"))
        }
        if orphaned > 0 {
            // 这种回核对页也补不回来 —— 零件本身已经不在图纸上了，说法必须跟上面那条分开
            lines.append(String(localized: "有 \(orphaned) 块无法匹配任何零件，已从板上移除"))
        }
        if Set(outcome.moved).count == 1, let moved = outcome.moved.first {
            // 挪的是用户自己摆的位置，能报名字就报名字 —— 「1 个零件」他还得自己找是哪个
            lines.append(String(localized: "「\(name(of: moved))」原地放不下，挪到旁边空地了"))
        } else if !outcome.moved.isEmpty {
            lines.append(String(localized: "有 \(outcome.moved.count) 个零件原地放不下，挪到旁边空地了"))
        }
        return lines.isEmpty ? nil : lines.joined(separator: "；")
    }

    /// 取下一份：只是从板上拿下来，回零件条待会儿再摆。**不动零件要拼几份** ——
    /// 用户取下它多半是不想让它待在这块板上，不是不拼了。真要少拼一份，走零件条里的长按菜单。
    private func takeOffSelected() {
        guard let id = selection, boards.indices.contains(boardIndex) else { return }
        boards[boardIndex].placements.removeAll { $0.id == id }
        selection = nil
        dropHighlightIfGone()
        tab = .parts
    }

    // MARK: - 板上多选

    /// 板上勾中、而且确实还在这块板上的那些摆放。格子被擦空的零件会被体检摘掉，
    /// `boardPicks` 里的 id 就过期了 —— 跟零件条那边的 `pickedParts` 是同一个路数。
    private var boardPicked: Set<UUID> {
        guard let board = currentBoard else { return [] }
        return boardPicks.intersection(board.placements.map(\.id))
    }

    private func startBoardPicking(with id: UUID) {
        boardPicks = [id]
        boardPicking = true
        // 清掉选中态，决定的是**退出多选之后回哪儿**：回零件条，不是回这块零件的
        // 大图。（面板和亮边不靠它 —— 那两处都先判 `boardPicking`。）
        selection = nil
    }

    private func endBoardPicking() {
        boardPicking = false
        boardPicks = []
    }

    private func toggleBoardPick(_ id: UUID) {
        if boardPicks.contains(id) { boardPicks.remove(id) } else { boardPicks.insert(id) }
    }

    /// 一起取下来，回零件条。
    ///
    /// **要说一句。** 单个取下不用说（板上少一块，眼睛跟着那一块走），批量不行：
    /// 零件条那行写的是全量（8 个变 11 个，没人做这个减法），而且板子放大着的时候
    /// 取下的那几块可能压根不在视野里。
    private func takeOffPicked() {
        guard boards.indices.contains(boardIndex) else { return }
        let picked = boardPicked
        guard !picked.isEmpty else { return }
        boards[boardIndex].placements.removeAll { picked.contains($0.id) }
        endBoardPicking()
        dropHighlightIfGone()
        tab = .parts
        flash(String(localized: "已取下 \(picked.count) 个，回到零件条"))
    }

    /// 一起挪到另起的一块板上。摆法走的是零件条那边同一条路（见 `placeOnNewBoards`），
    /// 所以「一块新板装不下就再开一块」是现成的。
    ///
    /// **先排再摘，而且只摘真的落到新板上的那几个。** 反过来写（先摘干净再排）看着更
    /// 顺，但排是会失败的：板上现在就可能有比板子还大的零件（体检挪不动，只描了红边），
    /// 它放不进任何一块空板。那时候先摘的写法就是 —— 零件从板上消失了，屏幕上只剩
    /// 一句「请更换更大的板子」，而它一秒钟前就在这块板上，用户手动摆的位置也没了。
    ///
    /// 按零件筛而不是按摆放筛（`movedIds`）：找不到零件的孤儿摆放压根没进 `moving`，
    /// 也就没被排过，不能跟着一起摘走（它归进屏那道体检管）。
    private func movePickedToNewBoard() {
        let source = boardIndex
        guard boards.indices.contains(source) else { return }
        let picked = boardPicked
        // 带着镜像走：翻过的那份挪到新板上还得是翻过的，不然左耳右耳就成了两只左耳
        let moving = boards[source].placements
            .filter { picked.contains($0.id) }
            .compactMap { placement in
                parts.first { $0.id == placement.partId }
                    .map { PartsBoardPacker.Piece(part: $0, mirrored: placement.isMirrored) }
            }
        guard !moving.isEmpty else { return }
        endBoardPicking()

        // placeOnNewBoards 会切到新板，boardIndex 从这里开始就不是原来那块了
        let movedIds = Set(moving.map(\.part.id)).subtracting(placeOnNewBoards(moving))
        boards[source].placements.removeAll {
            picked.contains($0.id) && movedIds.contains($0.partId)
        }
    }

    // MARK: - 手势

    /// 手指几乎没动 = 点按。选中 / 取消选中；多选态下是勾 / 取消勾。
    private func endAsTap() {
        if boardPicking {
            // 点空白处什么都不做：这时候一勾之差就是重勾一遍，不能让手指划歪一下就清空
            if let id = session.pickTarget { toggleBoardPick(id) }
            return
        }
        guard session.placement != nil else {
            selection = nil
            return
        }
        // 按下时 beginDrag 已经把它选上了，所以这里只处理「本来就选着，再点一下取消」
        if session.wasSelected { selection = nil }
    }

    private func beginDrag(at point: CGPoint) {
        guard let board = currentBoard, let hit = placement(at: point) else { return }
        // 多选态下不挪零件：这时候手指落在零件上是要勾它，而拖动一律留给平移画布 ——
        // 勾几个之前多半要先把板子拖到看得见的地方。
        if boardPicking {
            session.pickTarget = hit.id
            return
        }
        session.placement = hit.id
        session.originCol = hit.col
        session.originRow = hit.row
        session.wasSelected = selection == hit.id
        session.occupancy = PartsBoardPacker.occupancy(of: board, parts: parts,
                                                       spacing: spacing, ignoring: hit.id)
        selection = hit.id
        drag = Drag(placement: hit.id, originCol: hit.col, originRow: hit.row)
    }

    private func updateMove(_ translation: CGSize) {
        guard let id = session.placement,
              let board = currentBoard,
              let footprint = footprints[id] else { return }
        let cell = layout(for: board).cell
        guard cell > 0 else { return }
        session.deltaCol = Int((translation.width / cell).rounded())
        session.deltaRow = Int((translation.height / cell).rounded())
        session.valid = session.occupancy?.canPlace(
            footprint,
            col: session.originCol + session.deltaCol,
            row: session.originRow + session.deltaRow
        ) ?? false

        var current = Drag(placement: id, originCol: session.originCol, originRow: session.originRow)
        current.deltaCol = session.deltaCol
        current.deltaRow = session.deltaRow
        current.valid = session.valid
        // 手指移动一像素就来一次 onChanged，但吸到格子上之后多半还是原来那一格。
        // 只有真的换了格子、或者「放不放得下」变了才写 @State，否则整块板白重画一遍。
        if drag != current { drag = current }
    }

    private func commitMove() {
        guard let id = session.placement, boards.indices.contains(boardIndex) else { return }
        guard session.deltaCol != 0 || session.deltaRow != 0 else { return }
        guard session.valid else {
            flash(dropRejectionNote(id))
            return
        }
        guard let index = boards[boardIndex].placements.firstIndex(where: { $0.id == id }) else { return }
        boards[boardIndex].placements[index].col = session.originCol + session.deltaCol
        boards[boardIndex].placements[index].row = session.originRow + session.deltaRow
        clearDoneColors(touchedBy: id)
    }

    /// 松手弹回去了，为什么。
    ///
    /// 三种原因用户要做的事完全不同：往里挪一点、先把旁边的挪开、或者压根不该挪到这儿。
    /// 都甩一句「这儿放不下」的话，用户只能靠试 —— 而每试一次都要重新拖一遍。
    private func dropRejectionNote(_ id: UUID) -> String {
        if let occupancy = session.occupancy, let footprint = footprints[id],
           occupancy.blockedByEdge(footprint,
                                   col: session.originCol + session.deltaCol,
                                   row: session.originRow + session.deltaRow) {
            return spacing.margin > 0
                ? String(localized: "此处放不下：板子最外圈需留空，豆子不能超出边界。")
                : String(localized: "此处放不下：已超出板子范围。")
        }
        return spacing.gap >= 2
            ? String(localized: "此处放不下：该档位零件间需留两格间距，请先移开相邻零件。")
            : String(localized: "此处放不下：零件间需留一格间距，熨烫时才不会粘连。")
    }

    /// 屏幕上这一点落在哪个零件上。按摆放顺序倒着找 —— 后摆的画在上面，也就该先被摸到。
    ///
    /// **先按豆子找，找不到才按外接矩形找。** 零件是不规则的，外接矩形之间会互相盖住；
    /// 只看矩形的话，手指明明按在 A 上，动的却是躺在它凹口里的 B。
    private func placement(at point: CGPoint) -> PartPlacement? {
        guard let board = currentBoard else { return nil }
        let layout = layout(for: board)
        guard layout.cell > 0 else { return nil }
        let col = Int(floor((point.x - layout.rect.minX) / layout.cell))
        let row = Int(floor((point.y - layout.rect.minY) / layout.cell))

        for placement in board.placements.reversed() {
            guard let footprint = footprints[placement.id] else { continue }
            if footprint.hasBead(col: col - placement.col, row: row - placement.row) {
                return placement
            }
        }
        // 小零件、细窄处按不准时的兜底：落在外接矩形里也算
        for placement in board.placements.reversed() {
            guard let footprint = footprints[placement.id] else { continue }
            let box = layout.boundingRect(of: footprint, col: placement.col, row: placement.row)
            if box.contains(point) { return placement }
        }
        return nil
    }

    // MARK: - 画布坐标

    /// 送到外屏的东西变了没有。
    ///
    /// **位置必须算进来**：挪一个零件只改 `col`/`row`，别的什么都不变
    /// （见 `commitMove`）。这里要是复用 `shapeSignature`，用户拖完一个零件放下，
    /// 电视上那个零件就一直停在旧位置 —— 而他正抬头照着电视摆豆子。
    /// `shapeSignature` 故意不含位置是为了别在拖动时重算形状，两者要求正相反，不能共用。
    ///
    /// 只看当前这块板：送出去的本来就只有它。
    private var castSignature: String {
        let reviewing = currentBoard.map(isReviewing) ?? false
        var signature = "\(boardIndex)|\(boards.count)|\(highlightKey ?? "")|\(reviewing)|\(colorCache.count)|\(cellsRevision)"
        // 描红的是哪几块也要送 —— 只送个数的话，一红一好地换人时电视上标错块。
        signature += "|" + invalidPlacements.map(\.uuidString).sorted().joined(separator: ",")
        for placement in currentBoard?.placements ?? [] {
            signature += "|\(placement.id)@\(placement.col),\(placement.row),\(placement.turns)"
        }
        return signature
    }

    private func publishToExternalDisplay() {
        guard let board = currentBoard else {
            BoardCastSession.shared.stop()
            return
        }
        BoardCastSession.shared.update(.init(
            board: board,
            footprints: footprints,
            colorCache: colorCache,
            highlightKeys: highlightKeys(for: board),
            caption: String(localized: "第 \(boardIndex + 1) / \(boards.count) 块"),
            labels: labels(for: board),
            invalid: invalidPlacements
        ))
    }

    /// 这一屏当前要画的东西。板子的画法在 `BoardCanvas.swift`，跟外接屏幕共用一份。
    private func renderer(for board: PartsBoard) -> BoardCanvasRenderer {
        BoardCanvasRenderer(
            board: board,
            footprints: footprints,
            colorCache: colorCache,
            highlightKeys: highlightKeys(for: board),
            labels: labels(for: board),
            selected: boardPicking ? boardPicked : selection.map { [$0] } ?? [],
            moving: drag.map {
                .init(placement: $0.placement, deltaCol: $0.deltaCol,
                      deltaRow: $0.deltaRow, valid: $0.valid)
            },
            invalid: invalidPlacements
        )
    }

    private func layout(for board: PartsBoard) -> BoardCanvasLayout {
        .fitting(board, in: canvasSize, zoom: zoom, pan: pan)
    }

    private func unzoomed(_ point: CGPoint) -> CGPoint {
        guard zoom > 0 else { return point }
        let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
        return CGPoint(x: center.x + (point.x - pan.width - center.x) / zoom,
                       y: center.y + (point.y - pan.height - center.y) / zoom)
    }

    /// 平移能走多远。按**板子**放大后的尺寸算，不按画布算：
    /// 板子多半跟画布不是一个比例（板子是正方的，画布是竖长条），放大 10 倍之后
    /// 它仍然比画布窄 —— 按画布算的话手指能一路把整块板推出屏幕，眼前只剩一片空白。
    /// 现在最多推到「板子那条边刚好贴着画布边」，板子始终在眼前。
    private func clampPan(_ offset: CGSize) -> CGSize {
        var content = canvasSize
        if let board = currentBoard {
            let fitted = BoardCanvasLayout.fitting(board, in: canvasSize)
            content = CGSize(width: fitted.rect.width * zoom, height: fitted.rect.height * zoom)
        }
        let limitX = max(0, (content.width - canvasSize.width) / 2)
        let limitY = max(0, (content.height - canvasSize.height) / 2)
        return CGSize(width: min(max(offset.width, -limitX), limitX),
                      height: min(max(offset.height, -limitY), limitY))
    }

    private func resetView() {
        zoom = 1; lastZoom = 1
        pan = .zero; lastPan = .zero
    }

    private func flash(_ text: String) {
        note = text
        noteToken = UUID()
    }
}

// MARK: - 零件条里的小图

/// 直接按格子画，不去原图上抠 —— 这里要认的是「零件长什么形状」，
/// 而形状就在 cells 里，抠图反而糊。
///
/// 对照弹窗（`PartOriginalSheet`）里画「识别出来的样子」用的也是它：
/// 那一屏就是要拿这张图跟图纸原图并排比，两张不是同一套画法的话比出来的差别不作数。
struct PartShapeThumbnail: View {
    let footprint: PartFootprint
    let colors: [String: Color]

    var body: some View {
        Canvas { context, size in
            guard footprint.width > 0, footprint.height > 0 else { return }
            let cell = min(size.width / CGFloat(footprint.width),
                           size.height / CGFloat(footprint.height))
            let originX = (size.width - cell * CGFloat(footprint.width)) / 2
            let originY = (size.height - cell * CGFloat(footprint.height)) / 2
            for bead in footprint.beads {
                let rect = CGRect(
                    x: originX + CGFloat(bead.col - footprint.minCol) * cell,
                    y: originY + CGFloat(bead.row - footprint.minRow) * cell,
                    width: cell, height: cell
                )
                context.fill(
                    Path(rect),
                    with: .color(colors[bead.key] ?? Theme.ColorToken.Surface.strong)
                )
            }
        }
    }
}
