//
//  PartsSheetFlowView.swift
//  BeadInventory
//
//  多零件模式（立体图纸）- 整条流程的容器
//
//  七屏，一屏一件事。顺序就是下面这个表，也就是 `Step` 的顺序 ——
//  屏号只写在这里，各屏自己的文件里不再写「第 ③ 屏」，免得插一屏就得挨个改注释：
//
//      圈零件区     把中间那一大块框住（排除顶部色号表 / 底部成品图）。这是根视图。
//      零件清单     找出来的零件，能删、能合并、能拆开、能补、能改名
//      量格子       每张图纸各定一张网格：格子多大、格线在哪。一次对一张
//      底色和任意色 在图上指认这两样「不是色号」的颜色，判色前必须先摘出去
//      核对颜色     每个色号有多少颗、分别是哪几格，用户逐条校对
//      拼豆板       零件分别摆在第几块板的第几格
//      组装         板子拼好了，照着图纸粘零件：点图纸上哪块，告诉你它在哪块板上
//
//  ## 分区对齐模式
//
//  整张图、或者图上的一个区里，零件都画在同一张网格上时，不用一个零件一个零件地对格子。那是单独的一种模式
//  （`PatternMode.aligned`，这里是 `alignsSheet`），跟多零件模式共用这个容器，步骤上的差别有两处：
//
//      圈零件区之后不找零件，先去「分区对齐」（`PartsSheetGridStepView`）：用户圈出每个区，
//      每个区对准一次格子，再按连通区切出零件，然后到零件清单
//      清单之后直接去底色，不逐个看零件；分组和镜像复制在清单里框选一批来做。
//      不在任何区里的零件先各自自动对一次格线，对不上的才要去「量格子」手动对
//
//  多零件模式的步骤一步都不受影响。两种模式的数据存在同一列，用 `isSheetAligned` 区分是谁做的；
//  一个项目只留一份，换模式重新识别之前要先问（见 `replacesOtherMode`）。
//
//  ## 这里曾经有一屏「图纸调色板」（排在零件清单后面），已经删掉
//
//  那一屏按像素占比列出图上的十几种颜色（「H7 占 10.6%」）让用户认领色号。
//  它是错的：拼豆用户是一颗一颗放豆子的，「占 10.6%」对他没有任何意义，
//  他要知道的是「这个色号有多少颗、分别是哪几格」。而那一屏统计的是**像素**，
//  当时连「格子」这个概念都还不存在 —— 网格还没对齐。
//
//  正确的顺序是：量出一格多大 → 每个零件切成 rows × cols → 每格判一个色号 →
//  按色号把格子摆出来让用户校对。色号认领这件事属于那一屏，不该提前到这里。
//
//  单图纸模式（`SinglePatternFlowView`）走的是同一套屏：量格子、底色、核对颜色三屏
//  是共用的代码，只是它没有「零件」这一层，所以少了「零件清单」「拼豆板」「组装」三屏。
//

import SwiftUI

struct PartsSheetFlowView: View {
    let project: ProjectRecord
    /// 分区对齐模式。false = 多零件模式。
    var alignsSheet = false
    /// 点了「拼完了」，存好之后、关掉之前调用。
    /// 入口那边拿它问一句「要扣减库存吗」，见 `PatternModeLauncher`。
    var onFinished: (() -> Void)? = nil

    @EnvironmentObject var inventoryManager: InventoryManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    /// 整张图纸那一版，给第一屏「圈零件区」用。一张图纸一份，下标是第几张（见 `BeadPart.page`）。
    ///
    /// 零件分在好几张图纸上时（识别时「追加图纸」），每张各看各的，**从来不拼成一张** ——
    /// 拼成长图的话，用户在手机上框零件、对零件时看到的就是一长条。
    @State private var overviews: [UIImage?] = []
    /// 第 0 张。只有一张图纸时就是它。
    private var overview: UIImage? { overviews.first ?? nil }
    /// 一共几张图纸
    private var pageCount: Int { max(1, overviews.count) }
    /// 圈零件区、量格子、底色这三屏各自停在第几张
    @State private var regionPage = 0
    @State private var cellSizePage = 0
    @State private var baseColorPage = 0
    /// 分区对齐停在第几张
    @State private var sheetGridPage = 0
    /// 分区对齐时每张图纸分了哪几块、各自的网格。跟着进度一起存，下次打开不用重新量、重新圈。
    @State private var sheetBlocks: [Int: [PartsGridBlock]] = [:]
    /// 现有的零件是照哪些分区切出来的
    @State private var appliedBlocks: [Int: [PartsGridBlock]] = [:]
    /// 每个区逐格看过的结果，按区的 id。不存盘，缺了就在零件清单里重看一遍
    @State private var surveys: [UUID: PartsSheetCells] = [:]
    /// 每张图纸上切出来过、已经进过清单的零件。再切时靠它分清：清单里没有的那些，
    /// 是用户删掉或合并掉的，还是这次新切的（见 `applying`）。
    @State private var listedIds: [Int: Set<UUID>] = [:]
    /// 重切零件要先问过用户时，切好的先放在这里
    @State private var pendingCut: (page: Int, parts: [BeadPart])?
    /// 有字节但解不出图。跟「这个项目本来就没有图」是两回事，说法也不一样。
    @State private var imageUnreadable = false
    /// 零件区的高清版。圈完区之后现裁，后面所有步骤（找零件 / 量格子 / 判色 / 抠格子）都用它。
    ///
    /// 单独裁一版而不是直接用整图那份：零件区往往只占整张图的一半，把预算全花在真正要看的
    /// 那块上，一格豆子的像素能翻好几倍 —— 而量格子、判色、核对色号看的全是这一块。
    ///
    /// 一张图纸一份，下标是第几张。
    @State private var works: [PartsWorkImage?] = []
    private var pages: PartsPages { PartsPages(works) }
    /// 第 0 张的工作图
    private var work: PartsWorkImage? { works.first ?? nil }
    @State private var didLoadOnce = false

    @State private var path: [Step] = []

    /// 零件区（归一化），一张图纸一个。第 0 张首次进来给一个「中间大半张」的初值，
    /// 比从 0.1~0.9 开始少拖几下；追加的那几张在识别时已经裁到只剩零件了，默认整张。
    @State private var rois: [CGRect] = [Self.defaultROI]
    private static let defaultROI = CGRect(x: 0.05, y: 0.18, width: 0.90, height: 0.52)
    private static let wholeROI = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// 第 0 张的零件区
    private var roi: CGRect { rois.first ?? Self.defaultROI }
    @State private var parts: [BeadPart] = []
    @State private var palette: [PartsPaletteEntry] = []
    /// 格子标定，一张图纸一份（标定是相对那张图归一化的，见 `BeadPartsSheet.pageCalibrations`）
    @State private var calibrations: [PartsGridCalibration?] = [nil]
    /// 第 0 张的标定
    private var calibration: PartsGridCalibration? { calibrations.first ?? nil }
    @State private var anyColorCode: String?
    /// 用户在图上指认的底色和任意色（`RRGGBB`）。判色前必须知道这两样，
    /// 否则它们会被硬套到最近的色号上（见 PartsBaseColorStepView 的头注释）。
    @State private var emptyHex: String?
    @State private var anyColorHex: String?
    /// 只在图例的色号里判色，见 `BeadPartsSheet.legendOnly`
    @State private var legendOnly = false

    /// 零件摆在拼豆板上的位置。最后一屏的产物。
    @State private var boards: [PartsBoard] = []
    /// 这套板子是按哪一档松紧排的。跟 `boards` 一起存，理由见 `BeadPartsSheet.boardSpacing`。
    @State private var boardSpacing: BoardSpacing?
    /// AI 读色号表读出来的原始用量。计划用量会被格子颗数换掉，核对页的参照得读这一份，
    /// 理由见 `BeadPartsSheet.legendUsage`。`load()` 里定下来，之后不改。
    @State private var legendUsage: [BeadUsage]?
    /// 上次把计划用量换成格子颗数时的颗数，见 `BeadPartsSheet.syncedCellCounts`。
    @State private var syncedCellCounts: [String: Int]?
    /// 网站图纸的下载者，见 `BeadPartsSheet.ownerQQ`。存进度时必须原样写回，丢了水印就没了。
    @State private var ownerQQ: String?
    /// 组装模式里勾掉的零件，见 `BeadPartsSheet.assembledPartIds`
    @State private var assembled: Set<UUID> = []
    /// 用户点「拼完了」的时间，打开时从项目上读（见 `PatternFinishLoader`）。只管按钮显示哪个，不存进零件数据。
    @State private var finishedAt: Date?
    /// 还没搬到项目上的老拼完时间，存进度时原样写回零件数据（见 `PatternFinishLoader.Result.legacyToKeep`）。
    @State private var legacyFinishedAtToKeep: Date?

    @State private var busy: String?

    /// 核对页点「看零件 → 回去重对这一块」跳过去的那一块。
    ///
    /// 非 nil 时「量格子」那屏一进去就翻到它，主按钮也变成「对好了，回核对颜色」——
    /// 用户是为一块回来的，让他把剩下四十八块再翻一遍才走得掉是说不过去的。
    @State private var regridTarget: UUID?
    /// 返回清单改过框之后，继续查看离开时的零件；用身份避免增删后串号。
    @State private var lastGridPartId: UUID?
    /// 量格子时按编号跳去别的图纸的那一块。离开那一屏时清掉。
    @State private var jumpPartId: UUID?

    /// 这次会话真的改过东西。
    ///
    /// 后面几屏都是通过 binding 直接改这里的 @State，容器这边看不见「改了什么」，
    /// 所以交出去的 binding 都包一层 `tracked` 来标记。早先是拿 `parts.isEmpty`
    /// 当代理判断「有没有东西要存」—— 用户在清单页把零件全删光恰好也是空，
    /// 那次删除于是静默地存不进去，下次进来零件原封不动全回来了。
    @State private var dirty = false
    /// 库里那份读不出来 → **禁止覆写**，直到用户明说要重做。
    ///
    /// 刻意跟 `prompt` 分开：它是「能不能写」的开关，不是一句提示。早先它同时充当
    /// alert 的 `isPresented`，于是「重新做一遍」那个按钮体是空的 `{}` —— 解锁靠的是
    /// 关闭 alert 的副作用，一旦弹窗改成别的形式它就真成了空按钮。
    @State private var overwriteBlocked = false
    /// 项目里现在存的是另一种模式的进度。重新识别出零件之前一个字节都不写，
    /// 用户只是进来看一眼就退出，那份进度还得在。
    @State private var replacesOtherMode = false
    /// 现在这批零件是按哪几块零件区找出来的。用来判断「用户是不是只是退回来看看」。
    @State private var detectedROIs: [CGRect]?
    /// 工作图换过几次源。补完原图会 +1，让「零件区没变就不用重找」那条判断知道
    /// 底下的图其实换了 —— 否则用户刚补完原图想重新识别，会被直接送去零件清单。
    @State private var sourceGeneration = 0
    /// 这批零件是在第几代工作图上找出来的。
    @State private var detectedGeneration = 0

    enum Step: Hashable { case sheetGrid, list, cellSize, baseColor, review, board, assembly }

    /// 现在要跟用户说的那一句话。
    ///
    /// 以前几个弹窗平铺在同一个 view 上时，`runClassification` 能在同一轮里置起两个，
    /// SwiftUI 只 present 一个、另一个的标志停在 true 却没有界面 —— 要是被吞的是
    /// 「没存上」，`关闭` 和 `完成` 都会因为它停在 true 而**没反应也没有任何解释**。
    /// 收成一个值之后，「同时只有一句话」变成类型层面的事实。
    private enum Prompt: Identifiable {
        /// 存不进去。手上这些东西只活在内存里，得拦住他别关。
        ///
        /// 带着「第几次」：id 要是个常数，弹窗被吞掉一次之后 `prompt` 就永远停在这个值，
        /// 之后每次失败都赋成同一个 —— `.alert(item:)` 认不出变化，那句话再也不出现，
        /// 而「关闭」「完成」会因为 `persist()` 一直返回 false 变成两个既不响应也不解释的按钮。
        case saveFailed(Int)
        /// 「拼完了 / 移回正在拼」没写进去。跟 `saveFailed` 分开：这时进度已经存好了，
        /// 没存上的只是拼完状态，而且之后的自动保存也不会替他补上 —— 那句「继续往下每一步都会自动保存」在这里是错的。
        /// 带着「第几次」，理由同 `saveFailed`。
        case finishFailed(markingFinished: Bool, attempt: Int)
        /// 库里有东西但打不开。接着做等于拿新的盖掉旧的，要他自己点头。
        case loadFailed
        /// 重新找零件会洗掉已有的成果。
        case confirmRedetect
        /// 项目里有另一种模式的进度，在这个模式里识别零件会盖掉它。
        case confirmReplaceOtherMode
        /// 改了分区，重切会丢掉已经判好的颜色和摆放。
        case confirmRecut
        /// 有几个零件自动对不上格子，得手动对。
        case alignFailed(Int)
        /// 重新判色会洗掉用户在核对页一格一格改过的色号。
        case confirmReclassify
        /// 判色时有零件的框里取不到图。出路是回零件清单改那几个框。
        case classifyNote(String)
        /// 图纸色号表里有色库对不上的色号（见 `PartsCellClassifier.Result.unknownLegendNote`）。
        /// 出路是去核对页看那几组，所以**不跟上面那条共用** —— 那条的默认按钮是「回零件清单」，
        /// 而这件事在零件清单上是解不了的。
        case legendNote(String)
        /// 有零件所在的那张图纸在这台设备上没有原图，这次没判、原样保留。
        /// 回零件清单改框解决不了，所以不跟 `classifyNote` 共用（那条的默认按钮是回清单）。
        case skippedPagesNote(String)
        /// 这块范围里一个零件都没找到。出路是**留在这一屏**把框挪一挪，
        /// 所以刻意不跟上面那条共用 —— 标题和按钮都不一样，混用会出现
        /// 「标题说有零件没看成、正文说一个也没找到」，而且默认按钮会把人送进一个空清单。
        case detectFoundNothing
        /// 库存已经扣过了，这时多拼一份不会补扣，得让他知道。
        case copyNotDeducted

        var id: String {
            switch self {
            case .saveFailed(let attempt): return "save\(attempt)"
            case .finishFailed(_, let attempt): return "finish\(attempt)"
            case .loadFailed: return "load"
            case .confirmRedetect: return "redetect"
            case .confirmReplaceOtherMode: return "replaceOtherMode"
            case .confirmRecut: return "recut"
            case .alignFailed: return "alignFailed"
            case .confirmReclassify: return "reclassify"
            case .classifyNote(let text): return "note:\(text)"
            case .legendNote(let text): return "legend:\(text)"
            case .skippedPagesNote(let text): return "skipped:\(text)"
            case .detectFoundNothing: return "empty"
            case .copyNotDeducted: return "copyNotDeducted"
            }
        }
    }

    @State private var prompt: Prompt?
    /// 分区对齐模式里有零件自动对不上格子，要去「量格子」手动对那几个，见 `continueFromList`
    @State private var alignsPending = false
    /// 存盘失败了几次。只用来让 `Prompt.saveFailed` 每次都是一个新身份，见那里。
    @State private var saveAttempt = 0

    /// 把一个交给子屏的 binding 包成「改了就记一笔」。
    private func tracked<Value>(_ binding: Binding<Value>) -> Binding<Value> {
        Binding(get: { binding.wrappedValue },
                set: { dirty = true; binding.wrappedValue = $0 })
    }

    /// 给零件清单用。已经排好板的，摆放跟着零件的外框挪
    private var listParts: Binding<[BeadPart]> {
        tracked(Binding(get: { parts }, set: { next in
            if !boards.isEmpty { PartsBoardRepair.follow(boards: &boards, from: parts, to: next) }
            parts = next
        }))
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if !didLoadOnce {
                    ProgressView("加载图纸…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if overview != nil {
                    // 某一张读不出来就说读不出来，**不拿别的张顶上**：框改的是这一张的零件区，
                    // 摆着别的张的图，他会在错的图上框，而且看不出来。
                    if let pageImage = pageOverview(regionPage) {
                        PartsRegionStepView(
                            image: pageImage,
                            roi: tracked(roiBinding(page: regionPage)),
                            onContinue: { startDetection() },
                            projectId: project.id,
                            onSourceLoaded: { Task { await reloadFromSource() } },
                            actionTitle: alignsSheet ? "下一步：划分区域" : "开始识别零件",
                            actionIcon: alignsSheet ? "rectangle.split.1x2" : "square.on.square.dashed",
                            pageCount: pageCount,
                            page: $regionPage
                        )
                    } else {
                        VStack(spacing: 0) {
                            PartsPagePicker(count: pageCount, selection: $regionPage)
                            unreadablePage
                        }
                    }
                } else if imageUnreadable {
                    // 「读不出来」不等于「没有」—— 这跟 partsSheet 那边 `.unreadable` /
                    // `.missing` 分开处理是同一件事，图片这条路当初漏了。报成「还没有图纸」
                    // 的话用户跑去详情页，图明明就在那儿，然后他没有任何下一步可走。
                    ContentUnavailableView(
                        "本次无法读取此图纸",
                        systemImage: "photo.badge.exclamationmark",
                        description: Text("图纸仍保留在项目中，只是本次无法打开。请退出后重新进入再试；若持续失败，请前往详情页重新选择一张。")
                    )
                } else {
                    ContentUnavailableView(
                        "项目还没有图纸",
                        systemImage: "photo.badge.exclamationmark",
                        description: Text("请先在项目详情中添加一张图纸，再使用多零件模式。")
                    )
                }
            }
            .navigationTitle(alignsSheet ? "分区对齐模式" : "多零件模式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { exitButton }
            }
            // 拼图模式每一屏都不给键盘让位。页面上没有直接摆着的输入框，打字都在弹窗（改名、
            // 跳转零件）和 sheet 里，sheet 自成一层不受影响。不关的话弹窗一打字，背后整页被压扁、
            // 底部按钮顶到键盘上沿；窗口要是还按键盘在让出位置（见 PatternModeLauncher.open），
            // 底下也会空一截。挂在 NavigationStack 外面管不到推进去的页面，所以根页面和
            // navigationDestination 各挂一次。
            .ignoresSafeArea(.keyboard)
            .navigationDestination(for: Step.self) { step in
                // 高清工作图还没裁好时给一个明确的「正在准备」——
                // 早先这里是 `if let work { ... }`，work 为 nil 就整页空白，
                // 用户看到的是一块什么都没有的黑屏，不知道是在转还是坏了。
                Group {
                    // 拼豆板那屏只用格子数据，不用图 —— 图裁失败也不该把它挡在外面。
                    if step == .board {
                        PartsBoardStepView(
                            parts: tracked($parts),
                            // 给它图不等于要求它有图：拿到了就能点开零件跟图纸原图对一眼，
                            // 没拿到（裁失败）这一屏照常摆板子。
                            pages: pages,
                            boards: tracked($boards),
                            boardSpacing: tracked($boardSpacing),
                            colorSystem: project.colorSystem,
                            projectId: project.id,
                            onPersist: { persist() },
                            onFinish: { markFinished() },
                            isFinished: finishedAt != nil,
                            onUnfinish: { markUnfinished() },
                            onAssemble: {
                                persist()
                                path = steps([.list, .cellSize, .baseColor, .review, .board, .assembly])
                            }
                        )
                        .environmentObject(inventoryManager)
                    } else if step == .assembly {
                        // 跟拼豆板那屏一样不拦着等图：没图时照样画框、能点，板子位置照样能看
                        PartsAssemblyStepView(
                            parts: parts,
                            pages: pages,
                            boards: boards,
                            assembled: tracked($assembled),
                            colorSystem: project.colorSystem,
                            projectId: project.id,
                            onPersist: { persist() },
                            onFinish: { markFinished() },
                            isFinished: finishedAt != nil,
                            onUnfinish: { markUnfinished() }
                        )
                        .environmentObject(inventoryManager)
                    } else if work != nil {
                        switch step {
                        case .sheetGrid:
                            sheetGridStep()
                        case .list:
                            PartsListStepView(
                                pages: pages,
                                rois: rois,
                                parts: listParts,
                                onContinue: { continueFromList() },
                                onPersist: { persist() },
                                projectId: project.id,
                                onSourceLoaded: { Task { await reloadFromSource() } },
                                gridsReady: alignsSheet,
                                onEditCopies: alignsSheet ? { editCopies(of: $0, $1) } : nil,
                                zones: alignsSheet ? appliedBlocks : [:],
                                surveys: $surveys,
                                // 手动建的项目，每个色号默认填一颗占位。全是一颗的不拿来对照
                                legendTotal: legend.contains { $0.quantity > 1 } ? legend.reduce(0) { $0 + $1.quantity } : 0,
                                judge: judgeColors
                            )
                        case .cellSize:
                            // 单拎出去，不是为了好看：这几个参数一多，整个
                            // `navigationDestination` 的闭包就超出类型检查器的耐心
                            //（"unable to type-check this expression in reasonable time"）。
                            cellSizeStep()
                        case .baseColor:
                            baseColorStep()
                        case .review:
                            PartsColorReviewStepView(
                                pages: pages,
                                parts: tracked($parts),
                                colorSystem: project.colorSystem,
                                legendCounts: legendCounts,
                                onPersist: { persist() },
                                onFinish: {
                                    persist()
                                    path = steps([.list, .cellSize, .baseColor, .review, .board])
                                },
                                zones: alignsSheet ? appliedBlocks : [:],
                                onRegridPart: { id in
                                    persist()
                                    regridTarget = id
                                    // 量格子一次只对一张，得先翻到这一块所在的那张
                                    if let part = parts.first(where: { $0.id == id }) {
                                        cellSizePage = part.pageIndex
                                    }
                                    path = steps([.list, .cellSize])
                                },
                                onGroupRecolored: { from, to in recolorPalette(from: from, to: to) }
                            )
                            .environmentObject(inventoryManager)
                            .patternWatermark()
                            // 重对过格子的那一块回来时是空的，进这一屏先把它补判上。
                            .task { await classifyMissingParts() }
                        case .board, .assembly:
                            EmptyView()   // 上面已经拦掉了
                        }
                    } else {
                        ProgressView("正在准备图纸…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Theme.ColorToken.Surface.background)
                    }
                }
                // 每一屏左上角都能直接退出，不用一屏一屏退回第一页。
                .toolbar { ToolbarItem(placement: .topBarLeading) { exitButton } }
                // 同根页面：不给键盘让位
                .ignoresSafeArea(.keyboard)
            }
        }
        // 放在最外层，推进去的页面和弹出来的 sheet 都读得到
        .environment(\.patternOwnerQQ, ownerQQ)
        // **盖在整个 NavigationStack 上，不是盖在根视图上。** 判色是从「底色和任意色」
        // 那一屏按下去的，而那一屏是被 push 上来的 —— 转圈要是挂在根视图上，就整个被压在
        // 底下看不见：用户按完判色屏幕上什么都没发生，几十秒里他只能反复按。
        .overlay {
            if let busy {
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    ProgressView(busy)
                        .padding(Theme.Spacing.lg)
                        .background(.regularMaterial)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                }
                .transition(.opacity)
            }
        }
        .task { await load() }
        // 离开「量格子」就等于这一趟结束了，不管是按了回程按钮还是直接返回。
        // 不收的话，用户下次自己走到「量格子」还会看到一个「对好了，回核对颜色」——
        // 而他这次根本不是从核对页来的。
        .onChange(of: path) { _, new in
            if new.last != .cellSize { regridTarget = nil }
        }
        // 切出去接个电话不该丢掉刚改的色号 —— 核对页的修改是直接落在 parts 上的，
        // 不等到「完成」那一下。
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { persist() }
        }
        // 一个弹窗口子，所有要跟用户说的话轮流用它。见 Prompt 的注释。
        .alert(item: $prompt) { prompt in
            switch prompt {
            // 存不上必须让他看见。五十几个零件框、几万格色号、拼豆板摆位，
            // 存不进去就只活在内存里，而屏幕上看起来跟存好了一模一样。
            case .saveFailed:
                return Alert(
                    title: Text("此步骤未保存"),
                    message: Text("刚完成的操作尚未写入项目，现在关闭将会丢失。请勿关闭，继续往下每一步都会自动保存。"),
                    primaryButton: .cancel(Text("知道了")),
                    secondaryButton: .destructive(Text("仍然关闭")) { dismiss() }
                )
            case .finishFailed(let markingFinished, _):
                return Alert(
                    title: markingFinished ? Text("无法标记为拼完") : Text("无法移回正在拼"),
                    message: Text("这个项目的数据暂时读写不了，请稍后再试。"),
                    dismissButton: .cancel(Text("好"))
                )
            // 有进度但打不开：接着做等于拿新结果盖掉旧的那份，得他自己点头。
            case .loadFailed:
                return Alert(
                    title: Text("之前的进度本次无法打开"),
                    message: Text("此项目上次的零件数据本次无法读取。建议先退出，稍后重新进入再试；若现在重做，原有数据将被本次结果覆盖。"),
                    primaryButton: .cancel(Text("先退出")) { dismiss() },
                    secondaryButton: .destructive(Text("重新开始")) { overwriteBlocked = false }
                )
            case .confirmRedetect:
                return Alert(
                    title: Text("重新查找零件？"),
                    message: Text("将按当前框选范围重新查找零件。已识别的零件框、网格、颜色及排布结果都将作废，需要重新完成整个流程。"),
                    primaryButton: .cancel(Text("取消")),
                    secondaryButton: .destructive(Text("重新查找")) { runDetection() }
                )
            case .confirmReplaceOtherMode:
                return Alert(
                    title: alignsSheet ? Text("覆盖多零件模式的进度？") : Text("覆盖分区对齐模式的进度？"),
                    message: Text("每个项目只保留一种模式的零件数据。继续后，原有的零件、颜色及排布结果将被本次识别结果替换。"),
                    primaryButton: .cancel(Text("取消")),
                    secondaryButton: .destructive(Text("继续")) {
                        if alignsSheet { commitCut() } else { runDetection() }
                    }
                )
            case .confirmRecut:
                return Alert(
                    title: Text("更新零件？"),
                    message: Text("区域或网格已更改。继续后，受影响零件的名称、分组、颜色、手动修改过的格子及排布结果将被清除，其余零件保持不变。"),
                    primaryButton: .cancel(Text("取消")),
                    secondaryButton: .destructive(Text("继续")) { commitCut() }
                )
            case .alignFailed(let count):
                return Alert(
                    title: Text("部分零件未能对齐网格"),
                    message: Text("有 \(count) 个零件未能自动对齐，请手动对齐。"),
                    primaryButton: .cancel(Text("取消")),
                    secondaryButton: .default(Text("手动对齐")) { alignPending() }
                )
            // 判色是从头重算每一格，用户在核对页一格一格改过的色号会被整片盖掉 ——
            // 那是几天的活，而在这个改动之前，触发它只要在这一屏点一下。
            case .confirmReclassify:
                return Alert(
                    title: Text("重新识别颜色？"),
                    message: Text("将按当前底色和任意色重新识别每一格颜色，核对页中修改过的色号将全部作废，需要重新核对。如需继续之前的核对，请点「取消」，再点上方「返回核对颜色」。"),
                    primaryButton: .cancel(Text("取消")),
                    secondaryButton: .destructive(Text("重新判色")) { runClassification() }
                )
            case .classifyNote(let text):
                return Alert(
                    title: Text("部分零件未识别"),
                    message: Text(text),
                    primaryButton: .default(Text("返回零件清单")) { path = steps([.list]) },
                    secondaryButton: .cancel(Text("知道了"))
                )
            case .legendNote(let text):
                return Alert(
                    title: Text("有几个色号色库里没有"),
                    message: Text(text),
                    dismissButton: .default(Text("知道了"))
                )
            case .skippedPagesNote(let text):
                return Alert(
                    title: Text("部分零件未重新识别"),
                    message: Text(text),
                    dismissButton: .default(Text("知道了"))
                )
            case .detectFoundNothing:
                return Alert(
                    title: Text("该范围内未找到零件"),
                    message: Text("请将框移动到有零件的区域后重试，原有零件数据仍会保留。"),
                    dismissButton: .cancel(Text("知道了"))
                )
            case .copyNotDeducted:
                return Alert(
                    title: Text("新增零件未扣减库存"),
                    message: Text("此项目已扣减过库存，多拼的零件请在库存中手动调整。"),
                    dismissButton: .cancel(Text("知道了"))
                )
            }
        }
    }

    // MARK: - 载入

    private func load() async {
        let id = project.id
        let loader = inventoryManager.imageLoader
        // 有原图就用原图 —— 它是上传时另存的全分辨率副本（见 PatternSourceStore）。
        // 没有就退回 SwiftData 里那份压缩图，流程完全一样，只是一格豆子的像素少一半。
        //
        // 读盘和解码都扔到后台：这个 View 是 @MainActor，而原图是几十 MB 的文件，
        // `Data(contentsOf:)` 加解码放在主线程上，就是打开这个模式时界面先僵一下。
        var data = await Task.detached(priority: .userInitiated) { PatternSourceStore.data(for: id) }.value
        if data == nil { data = await loader?.thumbnail(for: id) }
        let bytes = data
        // 追加的那几张（第 1 张起）。它们没有压缩图可退，没有原图就是没有。
        let extras = await Task.detached(priority: .userInitiated) { () -> [Data?] in
            let count = PatternSourceStore.pageCount(for: id)
            return count > 1 ? (1..<count).map { PatternSourceStore.data(for: id, page: $0) } : []
        }.value
        let budget = Self.overviewBudget(pageCount: 1 + extras.count)
        let lows = await Task.detached(priority: .userInitiated) { () -> [UIImage?] in
            ([bytes] + extras).map { page in
                page.flatMap { ImageDownsampler.downsampleToUIImage($0, maxPixelSize: Self.decodeMaxPixel(for: $0, budget: budget)) }
            }
        }.value
        let low = lows.first ?? nil
        // `?? .unreadable` 而不是 `.missing`：loader 为 nil 意味着连 modelContext 都没有，
        // 那是「我根本没法读你的数据」—— 最不该被当成「这个项目本来就没做过」的情况。
        let loaded = await loader?.partsSheet(for: id) ?? .unreadable
        var legacyFinishedAt: Date?
        if case .loaded(let sheet) = loaded {
            legacyFinishedAt = sheet.finishedAt
            ownerQQ = sheet.ownerQQ
        } else if case .unreadable = loaded {
            // 用户可能会点「重新开始」盖掉这份数据，水印得接着留
            ownerQQ = BeadPartsSheet.ownerQQ(in: inventoryManager.fetchProjectPartsSheetData(for: id))
        }
        let finish = await PatternFinishLoader.load(id, mode: .parts, ownLegacy: legacyFinishedAt, using: inventoryManager)
        guard !Task.isCancelled else { return }
        self.finishedAt = finish.finishedAt
        self.legacyFinishedAtToKeep = finish.legacyToKeep

        self.overviews = lows
        self.imageUnreadable = (bytes != nil && low == nil)
        // 先拿整张图那一版兜底，保证后面每一屏立刻有图可用。
        // 高清版是「更好」，不是「必需」—— 早先把它做成必需，一旦裁失败或者还没裁完，
        // 用户面对的就是一个永远转不完的 spinner，没有任何出路。
        self.works = lows.map { $0.map(PartsWorkImage.whole) }
        let count = lows.count
        self.rois = [Self.defaultROI] + Array(repeating: Self.wholeROI, count: max(0, count - 1))
        self.calibrations = Array(repeating: nil, count: count)
        self.highResRegions = Array(repeating: nil, count: count)
        self.highResGenerations = Array(repeating: -1, count: count)

        switch loaded {
        case .unreadable:
            // 「读不出来」不等于「没做过」。当成没做过的话用户被扔回第一屏，
            // 他以为要重来，一按「开始找零件」就把那份只是暂时打不开的数据永久盖掉。
            self.overwriteBlocked = true
            self.prompt = .loadFailed
        case .missing:
            // 第一次进来，计划里的用量还是 AI 读的那份，趁没被换掉先留下来。
            self.legendUsage = project.beadUsage
        case .loaded(let saved) where saved.isSheetAligned != alignsSheet && !saved.parts.isEmpty:
            // 另一种模式做的。圈好的零件区、指认过的颜色、AI 读的用量两边是一回事，接着用；
            // 零件和格子不能混着用。
            self.replacesOtherMode = true
            self.rois = Self.fitted(saved.pageROIs ?? [saved.roi], count: count, filler: Self.wholeROI)
            // 补齐时不截断（理由见下），标定要跟零件区一样长
            self.calibrations = Array(repeating: nil, count: self.rois.count)
            self.emptyHex = saved.emptyHex
            self.anyColorHex = saved.anyColorHex
            self.legendOnly = saved.legendOnly ?? false
            self.anyColorCode = saved.anyColorCode
            self.legendUsage = inventoryManager.legendUsage(of: project, sheet: saved)
            self.syncedCellCounts = saved.syncedCellCounts
        case .loaded(let saved):
            // 只补齐，**不截断**。这台设备上的原图可能比存档里的张数少（原图不走 iCloud，
            // 换一台设备打开、或者点过「拼好了」），但那几张的零件区和格子标定还是有用的数据：
            // 截掉之后一存盘就永久没了，还会同步回原来那台设备。
            self.rois = Self.fitted(saved.pageROIs ?? [saved.roi], count: count, filler: Self.wholeROI)
            // 编号还没被用上（一个零件都没对齐过、没判过色）的，每次打开都按位置重排：
            // 早先拆开 / 补框会让编号在两行之间来回跳，这样老图纸也能顺过来。
            // 用上了就不动：后面几屏、板子上的「零件 N」都是按这个次序叫的，做到一半改号认不出来。
            self.parts = PartsListStepView.numberingInUse(saved.parts)
                ? saved.parts : PartsListStepView.ordered(saved.parts)
            self.palette = saved.palette
            self.calibrations = Self.fitted(saved.pageCalibrations ?? [saved.calibration], count: count, filler: nil)
            self.anyColorCode = saved.anyColorCode
            self.detectedGeneration = sourceGeneration
            self.emptyHex = saved.emptyHex
            self.anyColorHex = saved.anyColorHex
            self.legendOnly = saved.legendOnly ?? false
            self.detectedROIs = self.rois
            for (page, blocks) in (saved.sheetZones ?? []).enumerated() where !blocks.isEmpty {
                self.sheetBlocks[page] = blocks
            }
            for (page, blocks) in (saved.appliedZones ?? saved.sheetZones ?? []).enumerated() where !blocks.isEmpty {
                self.appliedBlocks[page] = blocks
            }
            self.listedIds = Dictionary(grouping: saved.parts, by: \.pageIndex).mapValues { Set($0.map(\.id)) }
            let unappliedPage = zip(saved.sheetZones ?? [], saved.appliedZones ?? saved.sheetZones ?? [])
                .enumerated().first { $0.element.0 != $0.element.1 }?.offset

            // 剔掉指向已经不存在的零件的摆位。早先「重新找零件」只清标定不清板子，
            // 存量数据里可能留着一板子孤儿：板上画不出任何东西，又因为 boards 非空
            // 进不了自动排版，用户在那一屏完全没有出路。一个活的摆位都不剩 = 等于没摆过。
            let liveIds = Set(saved.parts.map(\.id))
            var live = (saved.boards ?? []).map { board -> PartsBoard in
                var cleaned = board
                cleaned.placements.removeAll { !liveIds.contains($0.partId) }
                return cleaned
            }
            if live.allSatisfy(\.placements.isEmpty) { live = [] }
            self.boards = live
            // 老图纸的 `.tight` 在这里一次性落定，别留给下游每次读的时候再推一遍 ——
            // 那样「nil」就同时是「没排过」和「老数据」两个意思，判一次漏一次。
            // 落定之后 nil 只剩一个意思：还没排过，用用户偏好。
            //
            // 板子清空了就等于没排过，那一档也跟着作废：留着的话下次进去自动排会照着
            // 一套已经不存在的板子的松紧排，而不是用户当前的偏好。
            self.boardSpacing = live.isEmpty ? nil : (saved.boardSpacing ?? .tight)

            // 上次出去之后，用户可能在计划里补了色号
            let legend = inventoryManager.legendUsage(of: project, sheet: saved)
            self.legendUsage = legend
            self.syncedCellCounts = saved.syncedCellCounts
            self.assembled = Set(saved.assembledPartIds ?? []).intersection(liveIds)

            // 以前就判完色的图纸，这次不改任何东西退出去的话，计划里还是 AI 读的数。
            // 所以进来就同步一次。格子和份数都没变过的不会动计划（见 `syncPlannedUsageFromPartsSheet`）。
            // 局部变量组一份图纸去同步，不读刚写的 @State：同一轮里读回来不保证是新值。
            var current = saved
            current.legendUsage = legend
            if let counts = inventoryManager.syncPlannedUsageFromPartsSheet(project.id, sheet: current) {
                current.boards = live.isEmpty ? nil : live
                current.boardSpacing = live.isEmpty ? nil : (saved.boardSpacing ?? .tight)
                current.syncedCellCounts = counts
                self.syncedCellCounts = counts
                // 记下这次同步时的颗数。写不进去也不要紧：下次进来再比一遍，计划已经是这个数，不会重复改。
                inventoryManager.updateProjectPartsSheet(project.id, sheet: current)
            }

            // 上次做到哪儿，这次就从哪儿接着来。
            //
            // 之前只认「拆过零件 → 回到清单」这一档，于是判完色、改完色号退出去再进来，
            // 落点还是零件清单 —— 而从清单往下走会重新判一遍色，用户改过的色号全被盖掉。
            // 他看到的就是「填好的颜色不见了」。判过色的（格子里有内容）直接回到核对页。
            //
            // 已经开始摆板子的，直接回到板子那屏 —— 那时候用户是真拿着豆子在拼，
            // 每次进来还要从核对颜色再点一下过去，纯属白点。已经开始组装的，同理回到组装。
            if let unappliedPage, low != nil {
                // 改了分区、还没重切就退出的，回到那一张接着做
                self.sheetGridPage = unappliedPage
                self.path = [.sheetGrid]
            } else if !saved.parts.isEmpty, low != nil {
                if !live.isEmpty, !self.assembled.isEmpty {
                    self.path = steps([.list, .cellSize, .baseColor, .review, .board, .assembly])
                } else if !live.isEmpty {
                    self.path = steps([.list, .cellSize, .baseColor, .review, .board])
                } else {
                    self.path = saved.parts.contains(where: \.hasCells)
                        ? steps([.list, .cellSize, .baseColor, .review])
                        : steps([.list])
                }
            } else if !self.sheetBlocks.isEmpty, low != nil {
                // 圈了区还没切零件就退出的，接着圈
                self.path = [.sheetGrid]
            }
        }
        self.didLoadOnce = true

        // 高清版在后台换上去，换好之后界面自己刷新，用户不用等
        await prepareWorkImage()
    }

    /// AI 读色号表读出来的那份用量。`load()` 之前还没定下来时退回计划里的，
    /// 那时候计划还没被这一趟同步改过。
    private var legend: [BeadUsage] {
        legendUsage ?? project.beadUsage
    }

    /// 录入的色号里，色库认得的那些
    private var legendColors: [BeadColor] {
        let (codes, colors) = inventoryManager.judgingPalette(for: legend, system: project.colorSystem)
        return PartsCellClassifier.resolveLegend(
            codes: codes, availableColors: colors, colorSystem: project.colorSystem
        ).colors
    }

    /// 上一步 AI 读色号表得到的「这张图纸每个色号多少颗」。核对颜色那屏拿它当参照，
    /// 也拿它当「改色号时优先给哪几个候选」的依据 —— 图纸上就用了这么些颜色。
    /// 同一个色号被记了多次时相加 —— 表格识别偶尔会把一个色号拆成两行。
    ///
    /// **key 必须翻成当前体系的显示码**：`beadUsage.colorCode` 存的是 canonical mardCode
    /// （ScanView.recognizeImage 的约定），而核对页格子里存的是 `displayCode(for: colorSystem)`。
    /// 不翻这一道，COCO / 卡卡这些非 MARD 图纸上两边永远对不上 —— 色号胶囊上那句
    /// 「认出 X 颗 / 图纸写 Y 颗」于是一个字都不显示，用户没有任何参照物判断判色对不对。
    ///
    /// **有一种情况翻不对，暂时没有干净的解法**：那个约定的另一半是「AI 没匹配上时存的是
    /// 原始字符串」。非 MARD 图纸上，一个恰好长得像合法 MARD 码的原始串会在这里查到
    /// **另一个颜色**，然后被翻成那个颜色的本体系码，于是图纸上某个色号会显示一个
    /// 来路不明但看着很确定的对照数。在这个调用点上，原始串和真 mardCode 无法区分 ——
    /// 要根治得在扫描那步给 beadUsage 记一个「匹配上了没有」的标记。
    /// 查不到色号的那一支反而是安全的：key 原样留着，匹配不上任何一组，只是不显示对照数。
    private var legendCounts: [String: Int] {
        legend.reduce(into: [:]) { result, usage in
            let key = inventoryManager.findColor(byMardCode: usage.colorCode)?
                .displayCode(for: project.colorSystem) ?? usage.colorCode
            result[key, default: 0] += usage.quantity
        }
    }

    /// 整张图纸那一版的像素预算。**这一版会一直留在内存里**（第一屏随时要用），
    /// 所以给的是「够铺满画布」的量，不是原图。1200 万像素解出来约 48 MB。
    ///
    /// 主要给圈零件区那屏用（整张图在手机上撑死一千多点宽，1200 万像素是它的四五倍），
    /// 同时也是后面几屏的兜底 —— 零件区那一版裁好之前，它们先拿这张顶着。
    ///
    /// 这里以前是写死「长边砍到 1600」，理由是「圈零件区只要看个轮廓」。那是错的：
    /// 3600×5200 的图纸砍成 1108×1600 再铺满 1320×1911 的画布，用户进多零件模式第一眼
    /// 看到的就是一张放大过的低清图 —— 而他刚刚才特地保留了原图。
    private static let overviewPixelBudget = 12_000_000

    /// 好几张图纸时每张分一份：整张那一版是**常驻**的，三张各给 1200 万像素就是一百四十多 MB。
    /// 圈零件区一次只摆一张，分到的也还是铺满画布的好几倍。
    private static func overviewBudget(pageCount: Int) -> Int {
        max(4_000_000, overviewPixelBudget / max(1, pageCount))
    }

    /// 存下来的「每张一份」按现在有几张补齐。比现在的张数多也原样留着，理由见 `load`。
    private static func fitted<T>(_ values: [T], count: Int, filler: T) -> [T] {
        values + Array(repeating: filler, count: max(0, count - values.count))
    }

    /// 零件区那一版的像素预算。**这一版决定用户能不能看清一颗豆子**：量格子、判色、
    /// 核对色号全靠它，放大之后一格有多少像素就是这里定的。
    ///
    /// 所以给得很高 —— 常见的图纸和手机照片（4800 万像素以内）**一个像素都不降**。
    /// 解码峰值确实大，但只是瞬时的：`upgradeWorkImage` 把零件区重画成一张独立位图，
    /// 整图那份当场还回去，常驻的只有零件区那块（**重画那一步不能省**，理由见那里）。
    /// 上限仍然留着，免得几亿像素的扫描件把 App 撑爆。
    private static let workPixelBudget = 60_000_000

    /// 按原图实际大小决定解码尺寸：够小就用原图，太大才按预算等比缩。
    private static func decodeMaxPixel(for data: Data, budget: Int) -> Int {
        guard let native = ImageDownsampler.pixelSize(of: data) else { return 3600 }
        let total = Double(native.width) * Double(native.height)
        let long = Double(max(native.width, native.height))
        guard total > Double(budget) else { return Int(long.rounded(.up)) }
        return max(1600, Int((long * (Double(budget) / total).squareRoot()).rounded()))
    }

    /// 已经裁到高清版的那块区域。用来判断「要不要重裁」，
    /// 不能拿 `work.region` 判 —— 兜底那版的 region 是整张图，会被误认成没裁过。
    @State private var highResRegions: [CGRect?] = []
    /// 现在这份高清版是拿第几代源裁的。跟 `highResRegions` 同一张的那一格一起比，缺一不可 ——
    /// 用户补了原图之后区域没变但源变了，只比区域会以为「已经是最新的了」。
    @State private var highResGenerations: [Int] = []
    /// 正在进行的那次高清升级。存着它是为了让别人**等得到**它，见 `prepareWorkImage`。
    @State private var upgradeTask: Task<Void, Never>?

    /// 用户刚补了一张原图：整张那一版和零件区那一版都要重出一次，
    /// 界面上立刻能看出变清楚了 —— 否则他选完图什么都没发生，只能怀疑是不是没选上。
    private func reloadFromSource() async {
        let id = project.id
        // 同 load()：读盘和解码都不放主线程，否则刚选完原图界面会僵住。
        guard let data = await Task.detached(priority: .userInitiated, operation: {
            PatternSourceStore.data(for: id)
        }).value else { return }
        let budget = Self.overviewBudget(pageCount: pageCount)
        if let low = await Task.detached(priority: .userInitiated, operation: {
            ImageDownsampler.downsampleToUIImage(data, maxPixelSize: Self.decodeMaxPixel(for: data, budget: budget))
        }).value, !overviews.isEmpty {
            overviews[0] = low
        }
        // 换源用「代」来记，**不能靠清空 highResRegions**：清空之后
        // `prepareWorkImage` 第一句会去等已经在跑的那次升级，而那次跑完又会把
        // highResRegions 设回来，紧接着的判断就以为「已经是最新的了」——
        // 用户刚补的原图于是永远不会被重新裁一次。
        sourceGeneration += 1
        await prepareWorkImage()
    }

    /// 确保高清工作图是当前零件区、当前这一代源的那一版；已经在升级就**等它做完**。
    ///
    /// 「已经是最新」和「正在升级」不能共用一个 return：`runDetection` 全靠
    /// `await prepareWorkImage()` 保证检测跑在高清图上。早先合成一个 return 之后，
    /// 用户刚在提示条里补完原图就点「开始找零件」，检测跑的还是 1600px 的兜底版，
    /// 而提示条这时已经消失 —— 他连「是不是没生效」都没法验证。
    private func prepareWorkImage() async {
        // 判断必须放在等待**之后**：等待期间那次升级会改 highResRegions / Generations。
        if let running = upgradeTask { await running.value }
        // 哪几张的高清版不是当前零件区、当前这一代的
        let stale = rois.indices.filter { page in
            highResRegions.indices.contains(page) && highResGenerations.indices.contains(page)
                && (highResRegions[page] != rois[page] || highResGenerations[page] != sourceGeneration)
        }
        guard !stale.isEmpty else { return }
        let regions = rois
        let generation = sourceGeneration
        let task = Task {
            // 一张一张来：每张解码的峰值是好几百 MB，并发的话会叠在一起
            for page in stale {
                await upgradeWorkImage(page: page, region: regions[page], generation: generation)
            }
        }
        upgradeTask = task
        await task.value
        if upgradeTask == task { upgradeTask = nil }
    }

    /// 从原图裁出零件区那一版（零件区只占整张图一小块，同样的像素预算全花在这儿），
    /// 换掉兜底的整图版。失败就什么都不做 —— 兜底那版还在，流程照样往下走。
    private func upgradeWorkImage(page: Int, region: CGRect, generation: Int) async {
        let id = project.id
        let loader = inventoryManager.imageLoader
        // 读盘放后台：原图是几十 MB 的文件，`Data(contentsOf:)` 在主线程上会卡住界面。
        var source = await Task.detached(priority: .userInitiated) { PatternSourceStore.data(for: id, page: page) }.value
        // 只有第 0 张有压缩图可退（封面就是它）
        if source == nil, page == 0 { source = await loader?.thumbnail(for: id) }
        guard let data = source else { return }
        // 几张的高清版会同时留在内存里（翻页不用重新解码），预算按张数分
        let budget = max(20_000_000, Self.workPixelBudget / max(1, pageCount))
        let built = await Task.detached(priority: .userInitiated) { () -> PartsWorkImage? in
            // 实测这一整段（取字节 + 解码 + 裁切）只要 0.10s，所以它从来不是「慢」的来源；
            // 早先那次界面卡死是因为把它做成了进入下一屏的必需条件，失败就没有退路。
            autoreleasepool {
                let maxPixel = Self.decodeMaxPixel(for: data, budget: budget)
                guard let full = ImageDownsampler.downsampleToUIImage(data, maxPixelSize: maxPixel),
                      let crop = PartsThumbnailMaker.cropExact(.whole(full), normalized: region) else { return nil }
                let cropped = crop.image
                // **必须重画一份。** `CGImage.cropping(to:)` 不复制像素，它跟整图共享
                // data provider —— 只要裁剪结果活着，整图那份解码就一直躺在内存里。
                // 而解码是 `kCGImageSourceShouldCacheImmediately`，6000 万像素就是 240 MB，
                // 会在多零件模式整个会话期间常驻（autoreleasepool 对此无能为力）。
                // 重画一次之后留下的只有零件区那块，整图当场就能还回去。
                let format = UIGraphicsImageRendererFormat.default()
                format.scale = 1
                format.opaque = true
                let detached = UIGraphicsImageRenderer(size: cropped.size, format: format).image { _ in
                    cropped.draw(in: CGRect(origin: .zero, size: cropped.size))
                }
                return PartsWorkImage(image: detached, region: crop.rect)
            }
        }.value
        guard let built else {
            AppLogger.shared.warning("PartsSheet", "work_image_upgrade_failed", metadata: [
                "projectId": id.uuidString, "page": page
            ])
            return
        }
        guard works.indices.contains(page) else { return }
        self.works[page] = built
        self.highResRegions[page] = region
        self.highResGenerations[page] = generation
    }

    // MARK: - 拆零件

    /// 「开始找零件」这个按钮按下去之后的事。
    ///
    /// 第一屏是从后面任何一屏一路返回就能到的地方，而它唯一的主按钮就是「开始找零件」。
    /// 直接重跑的话，判过色的几万格、摆好的拼豆板一声不响全没了。
    private func startDetection() {
        if alignsSheet {
            // 分区对齐模式不在这里找零件：先圈区、对格子，再切
            busy = String(localized: "正在准备图纸…")
            Task {
                await prepareWorkImage()
                busy = nil
                sheetGridPage = 0
                path = [.sheetGrid]
            }
            return
        }
        // 零件还在、零件区没动过、底下的图也还是同一张：他多半只是退回来看一眼框。
        // 送回零件清单，别重跑。
        //
        // 「图还是同一张」这条不能漏：用户在这一屏的提示条里补了张原图，正是想在清晰的图上
        // 重新识别一次，这时候把他直接推去零件清单，他手里还是低清图上找出来的零件，
        // 而唯一的出路是把框挪一个像素 —— 没人猜得到。
        if !parts.isEmpty, detectedROIs == rois, detectedGeneration == sourceGeneration {
            path = [.list]
            return
        }
        // 已经有零件了就先问一句，说清楚会丢什么。
        //
        // 门槛是「有零件」而不是「判过色」：零件清单页删 / 补 / 合并 / 拆开框，
        // 在五十几个零件的图纸上就是半小时的活，它一样不能被一次误碰洗掉。
        if !parts.isEmpty {
            prompt = .confirmRedetect
            return
        }
        if replacesOtherMode {
            prompt = .confirmReplaceOtherMode
            return
        }
        runDetection()
    }

    /// 找零件只有这一个入口，也没有任何可调的旋钮 —— 阈值是算法的事，不是用户要理解的东西。
    /// 结果不对，用户在清单页直接改图上的框（删 / 补 / 合并 / 拆开）；
    /// 要是连零件区都圈错了，返回上一屏挪一下框再点一次就是重来。
    private func runDetection() {
        let currentROIs = rois
        busy = "正在识别零件…"

        Task {
            await prepareWorkImage()
            let source = pages
            guard work != nil else {
                busy = nil
                AppLogger.shared.error("PartsSheet", "detect_without_work_image", metadata: [
                    "projectId": project.id.uuidString
                ])
                return
            }
            let generation = sourceGeneration
            // 一张一张找，各在各的零件区里，按张拼进清单。行号接着往下排只是让存档里不重号，
            // 清单顺序不看它（见 `PartsListStepView.ordered`）。
            let detected = await Task.detached(priority: .userInitiated) { () -> [BeadPart] in
                var all: [BeadPart] = []
                var bandOffset = 0
                for page in 0..<source.count {
                    guard let work = source[page], currentROIs.indices.contains(page) else { continue }
                    let found = PartsDetector.detect(in: work, roi: currentROIs[page], options: PartsDetectionOptions())
                    all += found.map {
                        BeadPart(rowBand: $0.rowBand + bandOffset, bounds: $0.bounds,
                                 page: page == 0 ? nil : page)
                    }
                    bandOffset += (found.map(\.rowBand).max() ?? -1) + 1
                }
                return all
            }.value
            // 一个零件都没找到就**别写回去**。框拖到空白边距上是很容易的事，
            // 而写回去等于把库里那份（可能是几天的活）换成一张空清单，用户面对的是
            // 一个空零件清单，没有任何提示，也没有回头路。
            guard !detected.isEmpty else {
                self.busy = nil
                self.prompt = .detectFoundNothing
                // 用户是特地圈了一块才按的按钮，这里一个都没找到，多半是框圈歪了 ——
                // 但检测器自己退化时也是这个现象，留个带范围的日志才分得清。
                AppLogger.shared.info("PartsSheet", "detect_found_nothing", metadata: [
                    "projectId": project.id.uuidString,
                    "rois": "\(currentROIs)"
                ])
                return
            }
            self.parts = detected
            self.replacesOtherMode = false
            lastGridPartId = nil
            // 换了零件区就等于换了一张图纸，之前量的格子、判的色、摆好的板子全部作废。
            // 板子必须一起清：placement 指的是旧零件的 id，留着就是一板子孤儿 ——
            // 板上画不出东西，又因为 boards 非空进不了自动排版，那一屏成了死胡同。
            self.calibrations = Array(repeating: nil, count: currentROIs.count)
            self.cellSizePage = self.firstPageWithParts
            self.boards = []
            self.boardSpacing = nil
            self.palette = []
            self.detectedROIs = currentROIs
            self.detectedGeneration = generation
            self.busy = nil
            self.dirty = true
            self.persist()
            if self.path.isEmpty { self.path = [.list] }
        }
    }

    // MARK: - 逐格判色

    /// 已经判过色了。核对页的修改全落在 `parts` 的格子里，所以「有格子」就等于
    /// 「这儿有东西可丢」。
    private var hasClassified: Bool { parts.contains(where: \.hasCells) }

    /// 「开始判色 / 重新判色」这个按钮按下去之后的事。
    ///
    /// 判色是从头重算每一格 —— 第一次走到这儿这正是用户要的，但从核对页返回之后
    /// 再按一次，用户一格一格改过的色号会被整片盖掉。所以判过色的先问一句。
    ///
    /// **能不能判得成，必须在弹确认框之前就问清楚。** `runClassification` 开头那道
    /// 守卫是直接 return 的，从确认框里撞上它，用户看到的是「点了红色确认之后什么都没发生」——
    /// 他只会认为东西已经没了、只是界面没刷新，比这次要修的死按钮还难受。
    /// 没有标定就直接送回量格子，那一屏的标题本身就是说法。
    private func requestClassification() {
        // 每张有零件的图纸都得量过格子。哪张没量，就送回量格子并翻到那一张
        if let missing = pagesMissingCalibration.first {
            cellSizePage = missing
            path = steps([.list, .cellSize])
            return
        }
        if hasClassified {
            prompt = .confirmReclassify
            return
        }
        runClassification()
    }

    /// 有零件、却还没量过格子的那几张
    ///
    /// 读不出图的那张不算：那一张在这台设备上本来就量不了，送他过去只会看到「无法读取」。
    /// 那张上的零件判色时原样保留（见 `PartsCellClassifier.classify`）。
    private var pagesMissingCalibration: [Int] {
        (0..<pageCount).filter { page in
            pages[page] != nil
                && parts.contains(where: { $0.pageIndex == page })
                && !(calibrations.indices.contains(page) && calibrations[page]?.isUsable == true)
        }
    }

    private func runClassification() {
        guard work != nil else { return }
        let source = pages
        let currentCalibrations = calibrations
        let snapshot = parts
        let currentROI = roi
        let colorSystem = project.colorSystem
        let (legend, colors) = inventoryManager.judgingPalette(for: self.legend, system: colorSystem)
        let base = emptyHex
        let any = anyColorHex
        let legendOnly = self.legendOnly
        let fillsMasks = alignsSheet
        busy = "正在看每格什么颜色…"

        Task.detached(priority: .userInitiated) {
            let result = PartsCellClassifier.classify(
                pages: source,
                parts: fillsMasks ? PartsSheetGrid.fillMissingMasks(snapshot, all: snapshot, pages: source) : snapshot,
                roi: currentROI,
                calibrations: currentCalibrations,
                colorSystem: colorSystem,
                legendCodes: legend,
                availableColors: colors,
                emptyHex: base,
                anyColorHex: any,
                legendOnly: legendOnly,
                progress: { done, total in
                    Task { @MainActor in busy = "正在看每格什么颜色…（\(done)/\(total)）" }
                }
            )
            await MainActor.run {
                self.busy = nil
                // 一个零件都没看成 = 图根本没抠出来（框太小 / 图坏了），
                // **不是**「这张图纸上没有豆子」。这时候写回去会把所有零件的格子清成空，
                // 核对页只会显示「一共 0 颗」，用户完全不知道该改哪儿。
                let judged = result.parts.count - result.skippedParts
                if result.unreadableParts == judged, judged > 0 {
                    self.prompt = .classifyNote(String(
                        localized: "所有零件的框选区域均无法读取到图像，未能识别出任何颜色。可能是框选范围过小，请返回零件清单调整后重试。"
                    ))
                    return
                }
                self.parts = result.parts
                self.palette = result.palette
                self.dirty = true
                // 存不上会自己弹「这一步没存上」。那句话比「有几个零件没看成」要紧，
                // 所以只在存住了的前提下才覆盖提示 —— 两句话抢同一个口子时，
                // 丢掉的必须是次要的那句。
                let saved = self.persist()
                if saved, result.unreadableParts > 0 {
                    self.prompt = .classifyNote(String(
                        localized: "有 \(result.unreadableParts) 个零件的选框内无法取得图像，格子为空。请返回零件清单，检查这些选框是否过小"
                    ))
                } else if saved, result.skippedParts > 0 {
                    self.prompt = .skippedPagesNote(String(
                        localized: "有 \(result.skippedParts) 个零件所在的图纸原图不在此设备上，这些零件未重新识别颜色，已有结果保持不变。"
                    ))
                } else if saved, let note = result.unknownLegendNote {
                    // 出路不一样（这条是「去核对页看一眼」，上面那条是「回零件清单改框」），
                    // 所以两句话不共用一个弹窗。抢同一个口子时让掉的是这条 ——
                    // 零件没看成会让整块零件空着，比色号写得对不对要紧。
                    self.prompt = .legendNote(note)
                }
                self.path = steps([.list, .cellSize, .baseColor, .review])
            }
        }
    }

    /// 分区对齐。一次对一张图纸，最后一张对完去零件清单。
    @ViewBuilder
    private func sheetGridStep() -> some View {
        let page = min(sheetGridPage, pageCount - 1)
        VStack(spacing: 0) {
            if pageCount > 1 {
                PartsPagePicker(count: pageCount, selection: $sheetGridPage)
            }
            if let pageWork = pages[page] {
                PartsSheetGridStepView(
                    work: pageWork,
                    roi: rois.indices.contains(page) ? rois[page] : roi,
                    page: page,
                    keptParts: parts.filter { $0.pageIndex == page },
                    keptBlocks: appliedBlocks[page] ?? [],
                    blocks: Binding(get: { sheetBlocks[page] ?? [] }, set: { sheetBlocks[page] = $0; dirty = true }),
                    surveys: $surveys,
                    hasNextPage: nextReadablePage(after: page) != nil,
                    onContinue: { finishZones(page: page, cut: $0) }
                )
                .id(page)
            } else {
                unreadablePage
            }
        }
    }

    /// 多零件模式没有「分区对齐」那一屏；分区对齐模式里它总在零件清单前面，按返回能回去。
    private func steps(_ after: [Step]) -> [Step] {
        guard alignsSheet else { return after }
        // 没有要手动对的零件就不经过「量格子」，从后面按返回时也不该冒出来。
        // 它就是要去的那一屏时留着：从核对颜色回来重对一块、缺格距被送回来，都要能进
        let kept = after.enumerated().filter { $0.element != .cellSize || alignsPending || $0.offset == after.count - 1 }
        return [.sheetGrid] + kept.map(\.element)
    }

    private func nextReadablePage(after page: Int) -> Int? {
        ((page + 1)..<max(pageCount, page + 1)).first { pages[$0] != nil }
    }

    /// 这一张的区都圈好了。会丢东西的先问一句。
    private func finishZones(page: Int, cut: [BeadPart]) {
        pendingCut = (page, cut)
        let kept = Set(applying(cut, page: page).map(\.id))
        if replacesOtherMode {
            prompt = .confirmReplaceOtherMode
        } else if parts.contains(where: {
            $0.pageIndex == page && !kept.contains($0.id)
                && ($0.hasCells || $0.customName != nil || $0.group != .regular || $0.copyCount > 1 || $0.handShaped == true)
        }) {
            prompt = .confirmRecut
        } else {
            commitCut()
        }
    }

    /// 切完之后这一张上该有哪些零件。
    ///
    /// **`cut` 里没动过的零件不能直接用。** 分区那一屏压在清单底下没销毁，手里还是进清单之前的那份，
    /// 用户后来在清单里标的分组、改的名、判的颜色都不在里面。规则见 `PartsSheetGrid.recut`。
    private func applying(_ cut: [BeadPart], page: Int) -> [BeadPart] {
        PartsSheetGrid.recut(cut, over: parts.filter { $0.pageIndex == page }, listed: listedIds[page] ?? [],
                             from: appliedBlocks[page] ?? [], to: sheetBlocks[page] ?? [])
    }

    /// 把切好的零件换进清单。没动过的区里那些零件还是原来那一份，颜色和摆放都留着。
    private func commitCut() {
        guard let (page, cut) = pendingCut else { return }
        pendingCut = nil
        let before = parts.map(\.id)
        let updated = parts.filter { $0.pageIndex != page } + applying(cut, page: page)
        listedIds[page, default: []].formUnion(cut.map(\.id))
        if Set(before) != Set(updated.map(\.id)) || before.isEmpty {
            parts = PartsListStepView.ordered(updated)
            let live = Set(parts.map(\.id))
            // 板上指着旧零件的摆放必须一起清，理由见 `runDetection`
            for index in boards.indices { boards[index].placements.removeAll { !live.contains($0.partId) } }
            if boards.allSatisfy(\.placements.isEmpty) {
                boards = []
                boardSpacing = nil
            }
            assembled.formIntersection(live)
        }
        replacesOtherMode = false
        appliedBlocks[page] = sheetBlocks[page]
        if calibrations.indices.contains(page) {
            // 区外面自己补的框用这个格距：自动对格线、去「量格子」、判色时兜底
            calibrations[page] = sheetBlocks[page]?.compactMap(\.calibration).first
        }
        detectedROIs = rois
        detectedGeneration = sourceGeneration
        dirty = true
        persist()
        if let next = nextReadablePage(after: page) {
            sheetGridPage = next
        } else if parts.isEmpty {
            prompt = .detectFoundNothing
        } else {
            path = steps([.list])
        }
    }

    /// 清单里按框改出来的零件（没有格子可用的才改框）：落在某个区里的，按那个区的网格定好格子。
    /// 按格子改的早就定好了，不到这里。
    private func fillEditedParts() async {
        let targets = parts.filter { !$0.isGridConfirmed && !$0.hasCells }
        guard !targets.isEmpty else { return }
        busy = String(localized: "正在识别零件…")
        let source = pages, zones = appliedBlocks, all = parts
        let filled = await Task.detached(priority: .userInitiated) { () -> [BeadPart] in
            PartsSheetGrid.fillAll(targets, all: all) { target, others in
                guard let work = source.work(for: target),
                      let calibration = zones[target.pageIndex]?.first(where: { $0.contains(target) })?.calibration
                else { return nil }
                return PartsSheetGrid.fill(target, others: others, work: work, calibration: calibration)
            }
        }.value
        busy = nil
        for part in filled {
            if let index = parts.firstIndex(where: { $0.id == part.id }) { parts[index] = part }
        }
        if !filled.isEmpty { dirty = true }
    }

    /// 从零件清单往下走。多零件模式去量格子。
    ///
    /// 分区对齐模式：清单里改过框的先按所在区的网格定好格子，不在区里的各自对一次格线，
    /// 然后直接去底色。有对不上的才要先去手动对那几个。
    private func continueFromList() {
        guard alignsSheet else {
            persist()
            cellSizePage = firstPageWithParts
            path = steps([.list, .cellSize])
            return
        }
        Task {
            await fillEditedParts()
            await fitPendingParts()
            // 只认确认过没有，不看 `gridRect`：「量格子」一打开就会写一张没对过的进去
            let failed = parts.filter { needsAlign($0) }.count
            let saved = persist()
            if failed == 0 {
                alignsPending = false
                path = steps([.list, .baseColor])
            } else if saved {
                prompt = .alignFailed(failed)
            } else {
                // 「此步骤未保存」更要紧，不能盖掉。照样往下走：一直存不上时不能把他卡在清单里
                alignPending()
            }
        }
    }

    /// 手动对自动对不上的那几个零件
    private func alignPending() {
        alignsPending = true
        lastGridPartId = nil
        cellSizePage = nextPageToAlign(from: 0) ?? firstPageWithParts
        path = steps([.list, .cellSize])
    }

    /// 不在任何区里的零件：各自自动对一次格线。格距沿用这一张第一个量出网格的区，单独找格线在哪；
    /// 旁边那几个区的网格也试一遍，区外的零件常常跟它们在同一张网格上。
    /// 哪张都压不准的 `gridRect` 仍是 nil，由调用方处理：硬套一张，边上的豆子会多认、漏认。
    private func fitPendingParts() async {
        let targets = parts.filter { needsAlign($0) && $0.gridRect == nil }
        guard !targets.isEmpty else { return }
        busy = String(localized: "正在测量…")
        let source = pages, pitches = calibrations, zones = appliedBlocks
        let fitted = await Task.detached(priority: .userInitiated) { () -> [UUID: PartsGrid] in
            var found: [UUID: PartsGrid] = [:]
            for part in targets {
                guard let work = source.work(for: part) else { continue }
                var candidates = (zones[part.pageIndex] ?? []).compactMap(\.calibration)
                if pitches.indices.contains(part.pageIndex), var own = pitches[part.pageIndex],
                   let origin = PartsPitchEstimator.fitOrigin(work: work, bounds: part.bounds, calibration: own) {
                    own.originX = Double(origin.x)
                    own.originY = Double(origin.y)
                    candidates.append(own)
                }
                if let best = PartsSheetGrid.align(part.bounds, candidates: candidates, work: work) {
                    found[part.id] = part.grid(for: best)
                }
            }
            return found
        }.value
        busy = nil
        for index in parts.indices {
            guard let grid = fitted[parts[index].id] else { continue }
            parts[index].gridRect = grid.rect
            parts[index].rows = grid.rows
            parts[index].cols = grid.cols
            parts[index].beadMask = nil
            // 四边都压着线才会有结果，算对好了，手动对齐时不用再看它
            parts[index].gridConfirmed = true
        }
        if !fitted.isEmpty { dirty = true }
    }

    private func needsAlign(_ part: BeadPart) -> Bool {
        pages[part.pageIndex] != nil && !part.isGridConfirmed && !part.hasCells
    }

    /// 量格子这一张对完去哪一张。分区对齐模式里只看没对上的零件时，已经全对上的那几张不用再翻。
    private func nextCellSizePage(after page: Int) -> Int? {
        alignsSheet && alignsPending ? nextPageToAlign(from: page + 1) : nextPageWithParts(after: page)
    }

    /// 从第几张起，还有零件没对过格子的那一张
    private func nextPageToAlign(from start: Int) -> Int? {
        guard start < pageCount else { return nil }
        return (start..<pageCount).first { page in
            parts.contains { $0.pageIndex == page && needsAlign($0) }
        }
    }

    /// 量格子。**一次只对一张图纸**：标定是相对那张图的，两张图大小不一样就不是同一个数，
    /// 而这一屏的「格距全图共用、一改全改」只在同一张图里成立。上面的翻页条换张；
    /// 对完这一张的最后一个零件，主按钮接着翻到下一张有零件的图纸，最后一张对完才去底色。
    @ViewBuilder
    private func cellSizeStep() -> some View {
        let page = min(cellSizePage, pageCount - 1)
        VStack(spacing: 0) {
            if pageCount > 1 {
                PartsPagePicker(count: pageCount, selection: $cellSizePage)
            }
            if let pageWork = pages[page] {
                PartsCellSizeStepView(
                    work: pageWork,
                    parts: tracked(partsBinding(page: page)),
                    calibration: tracked(calibrationBinding(page: page)),
                    onConfirmPart: { persist() },
                    onContinue: {
                        persist()
                        if let next = nextCellSizePage(after: page) {
                            cellSizePage = next
                        } else {
                            path = steps([.list, .cellSize, .baseColor])
                        }
                    },
                    groupNames: BoardPartsGroup.customNames(in: parts),
                    onEditCopy: { editCopies(of: [$0], $1) },
                    isCopyMirrored: { PartCopyEdit.isCopyMirrored($0, boards: boards) },
                    focusPartId: regridTarget,
                    resumePartId: lastGridPartId,
                    onLeavePart: {
                        lastGridPartId = $0
                        jumpPartId = nil
                    },
                    // 从核对页跳过来的才有回程按钮。**闭包在，就说明是那一趟** ——
                    // 用 `regridTarget != nil` 现算，别缓存成一个 Bool：
                    // 那样退出去再进来会剩一个通向空处的按钮。
                    onReturn: regridTarget == nil ? nil : {
                        persist()
                        path = steps([.list, .cellSize, .baseColor, .review])
                    },
                    // 多零件模式回核对页会自动补判空着的那一块，所以格线一挪就能放心
                    // 把旧颜色作废，见那个参数的注释。
                    clearsColorsWhenGridMoves: true,
                    orderOffset: parts.filter { $0.pageIndex < page }.count,
                    hasNextPage: regridTarget == nil && nextCellSizePage(after: page) != nil,
                    skipsAligned: alignsSheet && alignsPending,
                    totalPartCount: pageCount > 1 ? jumpableParts.count : nil,
                    onJumpToOtherPage: pageCount > 1 ? { jumpToPart(number: $0) } : nil,
                    jumpPartId: jumpPartId
                )
                // 换一张就是一套新的状态（看到第几个、放大多少）
                .id(page)
            } else {
                unreadablePage
            }
        }
    }

    /// 底色和任意色。在哪一张上点都行（同一个作者的图纸底色一样），翻页条只是让他挑一张看得清的。
    @ViewBuilder
    private func baseColorStep() -> some View {
        let page = min(baseColorPage, pageCount - 1)
        VStack(spacing: 0) {
            if pageCount > 1 {
                PartsPagePicker(count: pageCount, selection: $baseColorPage)
            }
            if let pageWork = pages[page] {
                PartsBaseColorStepView(
                    work: pageWork,
                    roi: rois.indices.contains(page) ? rois[page] : roi,
                    calibration: calibrations.indices.contains(page) ? calibrations[page] : calibration,
                    emptyHex: tracked($emptyHex),
                    anyColorHex: tracked($anyColorHex),
                    legendOnly: tracked($legendOnly),
                    legendColorCount: legendColors.count,
                    onContinue: { requestClassification() },
                    // 非 nil 就是「判过色了」。原样回去，一格都不重算。
                    onKeepExisting: hasClassified
                        ? { path = steps([.list, .cellSize, .baseColor, .review]) }
                        : nil
                )
                .id(page)
            } else {
                unreadablePage
            }
        }
    }

    /// 某一张图纸读不出来（原图被删了、或者坏了）。别的张照常能用。
    private var unreadablePage: some View {
        ContentUnavailableView(
            "无法读取这张图纸",
            systemImage: "photo.badge.exclamationmark",
            description: Text("这张图纸的原图已删除或无法打开。其他图纸不受影响。")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 清单里给判过色的零件添了格子：按上次定下来的那套颜色给它重判一遍，
    /// 调用方只拿新添那几格的，核对过的留着。没判过色，或者取不到图时返回 nil。
    private func judgeColors(_ part: BeadPart) -> BeadPart? {
        let legendLabs = legendOnly ? PartsCellClassifier.legendLabs(legendColors) : nil
        return pages.work(for: part).flatMap {
            PartsCellClassifier.reclassify(work: $0, part: part, palette: palette, onlyNear: legendLabs)
        }
    }

    // MARK: - 每张图纸各自的那一份

    private func pageOverview(_ page: Int) -> UIImage? {
        overviews.indices.contains(page) ? overviews[page] : nil
    }

    private func roiBinding(page: Int) -> Binding<CGRect> {
        Binding(
            get: { rois.indices.contains(page) ? rois[page] : roi },
            set: { if rois.indices.contains(page) { rois[page] = $0 } }
        )
    }

    private func calibrationBinding(page: Int) -> Binding<PartsGridCalibration?> {
        Binding(
            get: { calibrations.indices.contains(page) ? calibrations[page] : nil },
            set: { if calibrations.indices.contains(page) { calibrations[page] = $0 } }
        )
    }

    /// 「量格子」和零件清单里的镜像复制。零件和板上的摆放一起改，见 `PartCopyEdit`。
    private func editCopies(of partIds: Set<UUID>, _ edit: PartCopyEdit) {
        var updatedParts = parts
        var updatedBoards = boards
        for index in updatedParts.indices where partIds.contains(updatedParts[index].id) {
            edit.apply(to: &updatedParts[index], boards: &updatedBoards)
        }
        dirty = true
        parts = updatedParts
        boards = updatedBoards
        if case .addMirrored = edit {
            // 多出来的那份还没拼，这些零件就不算组装完了
            assembled.subtract(partIds)
        }
        let saved = persist()
        if case .addMirrored = edit, saved,
           inventoryManager.projects.first(where: { $0.id == project.id })?.isPlanned == false {
            prompt = .copyNotDeducted
        }
    }

    /// 只有这一张图纸上的零件。写回时换掉这一张的那一段，别的张原样不动、顺序不变。
    private func partsBinding(page: Int) -> Binding<[BeadPart]> {
        Binding(
            get: { parts.filter { $0.pageIndex == page } },
            set: { onPage in
                var merged: [BeadPart] = []
                var placed = false
                for part in parts {
                    if part.pageIndex == page {
                        if !placed { merged += onPage; placed = true }
                    } else {
                        merged.append(part)
                    }
                }
                if !placed { merged += onPage }
                parts = merged
            }
        )
    }

    /// 能按编号跳过去的零件。`parts` 本来就按图纸排好，编号跟 `orderOffset` 一致。
    /// 本机原图比存档少时，后面几张上的零件到不了，不算进去（它们排在最后，前面的编号不变）。
    private var jumpableParts: [BeadPart] {
        parts.filter { $0.pageIndex < pageCount }
    }

    /// 量格子时按编号跳到别的图纸上的零件：翻到那一张，停在那个零件上。
    /// 那张图纸读不出来就不翻，返回 false。
    private func jumpToPart(number: Int) -> Bool {
        let ordered = jumpableParts
        guard ordered.indices.contains(number - 1) else { return false }
        let target = ordered[number - 1]
        guard pages[target.pageIndex] != nil else { return false }
        jumpPartId = target.id
        cellSizePage = target.pageIndex
        return true
    }

    private func nextPageWithParts(after page: Int) -> Int? {
        guard page + 1 < pageCount else { return nil }
        return ((page + 1)..<pageCount).first { next in
            pages[next] != nil && parts.contains { $0.pageIndex == next }
        }
    }

    /// 量格子从哪一张开始。第 0 张常常只有色号表、零件全在追加的几张上，
    /// 从第 0 张开始的话，他面对的是一张没有零件、两个按钮都点不了的空屏。
    private var firstPageWithParts: Int {
        (0..<pageCount).first { page in
            pages[page] != nil && parts.contains { $0.pageIndex == page }
        } ?? 0
    }

    /// 用户在核对页把一整类改成了别的色号：调色板跟着改。
    ///
    /// **不改的话补判会把他的修正原样抹掉。** 核对页改的是 `parts` 里的格子，
    /// 一个字节都不会回到 `palette`；而 `classifyMissingParts` 沿用的正是 `palette`。
    /// 于是「把一整类从 H8 纠正成 H7」之后再回去重对一块格子，那一块又变回 H8 ——
    /// 核对页上同一种颜色出现两个色号，用户得自己发现、自己再改一次。
    ///
    /// 交回去的是「怎么改回来」：只把这一次动过的那几条放回原样。撤销不能反着再调一遍
    /// （新 → 旧）—— 调色板里本来就可能有别的条目是「新」那个角色（比如底色本来就是空），
    /// 反着调会把它们一起改掉，下次补判那一块的底色就整片成了豆子。
    private func recolorPalette(from: PartCellFill, to: PartCellFill) -> (() -> Void)? {
        let fromRole = Self.paletteRole(of: from)
        let toRole = Self.paletteRole(of: to)
        guard fromRole != toRole else { return nil }
        var before: [(index: Int, entry: PartsPaletteEntry)] = []
        for index in palette.indices where palette[index].role == fromRole {
            before.append((index, palette[index]))
            palette[index].role = toRole
            // 这一条不再是自动匹配的结果了，那个距离没有意义
            palette[index].matchDeltaE = nil
        }
        guard !before.isEmpty else { return nil }
        dirty = true
        return {
            for (index, entry) in before where palette.indices.contains(index) {
                palette[index] = entry
            }
            dirty = true
        }
    }

    private static func paletteRole(of fill: PartCellFill) -> PartsPaletteEntry.Role {
        switch fill {
        case .empty: return .empty
        case .anyColor: return .anyColor
        case .code(let code): return .code(code)
        }
    }

    /// 进核对页时，把「有网格、却没有格子」的零件补判一遍。
    ///
    /// 这是用户报的那个 bug 的正面：他在核对页点开一块、跳回「量格子」重对格线，
    /// 回来时那一块的旧格子已经作废清掉了（格线一挪，每格盖住的就是别的豆子），
    /// **而新的没人去判** —— 那一块从此在所有色号组里一格都不占，看起来像是被吞了。
    ///
    /// 只补这几块，不碰别人：`runClassification` 是从头重算整张图纸并整个替换 `parts`，
    /// 走那条路等于把另外四十八块手工核对过的色号全洗掉，为修一块赔上几天的活。
    ///
    /// 颜色身份沿用上一次判色留下的调色板（见 `PartsCellClassifier.reclassify`），
    /// 补出来的这块跟旁边那些说的是同一套色号。
    private func classifyMissingParts() async {
        // 不看别的张量没量过：要补判的这几块自己带着格子（rows / cols），用不到标定。
        // 所在那张没图的也不补 —— 取不到像素，补出来是一片空格子。
        guard work != nil else { return }
        let source = pages
        let currentCalibrations = calibrations
        let pending = parts.filter {
            $0.rows > 0 && $0.cols > 0 && !$0.hasCells && source.work(for: $0) != nil
        }
        guard !pending.isEmpty else { return }

        busy = pending.count == 1
            ? String(localized: "正在看这一块每格什么颜色…")
            : String(localized: "正在看这 \(pending.count) 块每格什么颜色…")

        let table = palette
        let currentROI = roi
        let colorSystem = project.colorSystem
        let (legend, colors) = inventoryManager.judgingPalette(for: self.legend, system: colorSystem)
        let base = emptyHex
        let any = anyColorHex
        let legendOnly = self.legendOnly
        let legendLabs = legendOnly ? PartsCellClassifier.legendLabs(legendColors) : nil
        let fillsMasks = alignsSheet, all = parts
        let judged = await Task.detached(priority: .userInitiated) { () -> [BeadPart] in
            let pending = fillsMasks ? PartsSheetGrid.fillMissingMasks(pending, all: all, pages: source) : pending
            // 没有调色板可沿用（从没判过色 / 老数据）：这几块单独走一遍完整判色。
            // 聚类只看这几块，色号可能跟别处对不齐 —— 但那是退化情形下的次优解，
            // 比让用户面对一块永远空着的零件强。
            guard !table.isEmpty else {
                return PartsCellClassifier.classify(
                    pages: source, parts: pending, roi: currentROI, calibrations: currentCalibrations,
                    colorSystem: colorSystem, legendCodes: legend, availableColors: colors,
                    emptyHex: base, anyColorHex: any, legendOnly: legendOnly
                ).parts
            }
            return pending.map { part in
                source.work(for: part).flatMap {
                    PartsCellClassifier.reclassify(work: $0, part: part, palette: table, onlyNear: legendLabs)
                } ?? part
            }
        }.value

        busy = nil

        // 按 id 写回，不按下标 —— 判色跑在后台的这几秒里，用户在别的屏（比如画笔）
        // 完全可能已经删掉 / 补过零件了。
        var updated = parts
        var unreadable = 0
        for part in judged {
            guard let index = updated.firstIndex(where: { $0.id == part.id }) else { continue }
            guard part.hasCells else {
                // 图没抠出来。**也要写一片空格子进去**，否则下次进这一屏又会重判一遍，
                // 用户每进一次核对页都白等一次转圈，而结果永远是空的。
                unreadable += 1
                updated[index].cells = Array(
                    repeating: Array(repeating: PartCellFill.empty, count: max(part.cols, 0)),
                    count: max(part.rows, 0)
                )
                updated[index].deletedCells = nil
                continue
            }
            updated[index] = part
        }
        parts = updated
        dirty = true
        let saved = persist()
        // 存不上会自己弹「这一步没存上」，那句话比这条要紧（同 `runClassification`）。
        if saved, unreadable > 0 {
            prompt = .classifyNote(String(
                localized: "有 \(unreadable) 个零件的框里取不到图，它们的格子是空的。回零件清单看看这几个框是不是太小了。"
            ))
        }
    }

    // MARK: - 保存

    /// 把当前进度写回项目。
    ///
    /// **每走完一步就存一次**，而不是等用户点「完成」。拆五十几个零件、量格子、
    /// 一个色号一个色号地核对，这是个能横跨好几天的活；中途退出去（甚至只是被电话打断）
    /// 就全部作废，没有人受得了。
    /// - Returns: 这次调用之后，内存里的东西是不是都已经在库里了。
    ///   **调用方一律用返回值判断，不要另存一个「上次失败了吗」的 @State 再读回来** ——
    ///   @State 写完同一轮读回来不保证拿到新值（`PartsBoardStepView.DragSession` 就是栽在这上面）。
    @discardableResult
    private func persist() -> Bool {
        guard dirty else { return true }
        // 还没在这个模式里识别出零件，别动另一种模式的那份
        guard !replacesOtherMode else { return true }
        // 进来的时候就没读出旧数据：那份字节还在库里，只是这次打不开。
        // 这时候写回去等于拿现在这份（多半是空的）把它永久盖掉。用户点过
        // 「重新做一遍」之后 overwriteBlocked 会被显式清掉。
        guard !overwriteBlocked else {
            AppLogger.shared.error("PartsSheet", "persist_blocked_unreadable", metadata: [
                "projectId": project.id.uuidString
            ])
            // 再问一次，别让「关闭」变成一个既不响应也不解释的按钮 ——
            // 一次点击要么有效果，要么有说法。
            prompt = .loadFailed
            return false
        }
        var sheet = BeadPartsSheet(
            roi: roi,
            workingImageSize: work?.image.size ?? .zero,
            colorSystem: project.colorSystem,
            parts: parts,
            palette: palette,
            calibration: calibration,
            anyColorCode: anyColorCode,
            emptyHex: emptyHex,
            anyColorHex: anyColorHex,
            boards: boards.isEmpty ? nil : boards,
            boardSpacing: boards.isEmpty ? nil : boardSpacing,
            legendUsage: legendUsage,
            syncedCellCounts: syncedCellCounts
        )
        // 存的时候按现有零件过一遍，删掉的零件不带进去
        let liveAssembled = parts.map(\.id).filter(assembled.contains)
        sheet.assembledPartIds = liveAssembled.isEmpty ? nil : liveAssembled
        sheet.finishedAt = legacyFinishedAtToKeep
        sheet.ownerQQ = ownerQQ
        sheet.legendOnly = legendOnly ? true : nil
        if alignsSheet {
            let zones = rois.indices.map { sheetBlocks[$0] ?? [] }, applied = rois.indices.map { appliedBlocks[$0] ?? [] }
            sheet.sheetZones = zones
            sheet.appliedZones = applied == zones ? nil : applied
        }
        // 按存档里有几张判断，不按这台设备上有几个原图文件（见 `load`）
        if rois.count > 1 || calibrations.count > 1 {
            sheet.pageROIs = rois
            sheet.pageCalibrations = calibrations
        }
        guard inventoryManager.updateProjectPartsSheet(project.id, sheet: sheet) else {
            // 没写进去。这里绝不能算了 —— 用户手上这些东西全在内存里，
            // 而屏幕上跟存好了长得一模一样，他关掉就再也找不回来。
            //
            // 也要记一笔：弹窗是给用户看的，日志是事后查「他那次到底为什么丢了」用的。
            // 隔壁 `persist_blocked_unreadable` 一直有，这条一直没有。
            AppLogger.shared.error("PartsSheet", "persist_write_failed", metadata: [
                "projectId": project.id.uuidString,
                "parts": "\(parts.count)",
                "boards": "\(boards.count)"
            ])
            saveAttempt += 1
            prompt = .saveFailed(saveAttempt)
            return false
        }
        // 格子对完是多少颗，扣库存就扣多少颗。该不该改由方法自己判断（见方法注释）。
        // 同步的结果不参与这里的返回值：图纸已经存上了，计划没改成也不回滚它。
        if let counts = inventoryManager.syncPlannedUsageFromPartsSheet(project.id, sheet: sheet) {
            syncedCellCounts = counts
            var synced = sheet
            synced.syncedCellCounts = counts
            // 再写一次把颗数记进图纸。写不进去时下次存进度会再比一遍，计划已经是这个数，不会重复改。
            inventoryManager.updateProjectPartsSheet(project.id, sheet: synced)
        }
        dirty = false
        return true
    }

    // MARK: - 退出 / 拼完了

    /// 存好，离开拼图模式。下次接着拼。
    private var exitButton: some View {
        // 退出就是退出，不是丢掉 —— 每一步的结果都已经存过了（见 persist）。
        // 唯一的例外是这次真的没存进去：那就先别关，alert 会告诉他为什么。
        Button {
            if persist() { dismiss() }
        } label: {
            PatternToolbarLabel("退出", systemImage: "xmark")
        }
        // 字号封顶：跟着放大会把右上角的按钮挤掉（见 PartsColorReviewStepView.toolbarLabel）
        .dynamicTypeSize(...DynamicTypeSize.large)
    }

    /// 用户点了「拼完了」并确认：存好进度，记下拼完的时间，离开。
    /// 工作台把它挪进「拼完」；没扣减的项目，入口那边接着问要不要扣（见 `PatternModeLauncher`）。
    ///
    /// 拼完时间只写项目上那一列，不跟着进度数据走（理由见 `SDProjectRecord.patternFinishedAt`）。
    private func markFinished() {
        // 进度没存上：「此步骤未保存」persist 自己会弹，按钮别变
        guard persist() else { return }
        let now = Date()
        guard inventoryManager.updateProjectPatternFinishedAt(project.id, finishedAt: now) else {
            saveAttempt += 1
            prompt = .finishFailed(markingFinished: true, attempt: saveAttempt)
            return
        }
        finishedAt = now
        legacyFinishedAtToKeep = nil
        onFinished?()
        dismiss()
    }

    /// 「移回正在拼」：清掉拼完的时间，留在拼图模式里接着拼。
    /// 走工作台那个同名操作，老版本记在进度数据里的拼完时间也一起清掉。
    private func markUnfinished() {
        guard PatternWorkStore.shared.moveBackToInProgress(project.id, using: inventoryManager) else {
            // 没写进去就把按钮留在「拼完」，界面跟库保持一致
            saveAttempt += 1
            prompt = .finishFailed(markingFinished: false, attempt: saveAttempt)
            return
        }
        finishedAt = nil
        legacyFinishedAtToKeep = nil
    }
}
