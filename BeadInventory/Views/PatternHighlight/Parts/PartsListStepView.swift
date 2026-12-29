//
//  PartsListStepView.swift
//  BeadInventory
//
//  多零件模式 · 第二屏；屏序见 PartsSheetFlowView 头注释 - 零件清单
//
//  这一屏的验收标准只有两句话：
//
//    1. 一眼看得出**算法把哪块当成了一个零件** —— 图上有框有号，下面有对应缩略图；
//    2. 看出来不对时**当场能改回来**。
//
//  第 2 条要求这一屏必须覆盖算法出错的全部四种形态，缺一种用户就卡死：
//
//    多了（水印、文字被当成零件）  → 选中删除
//    粘了（两个零件一个框）        → 拆开；实在分不开就删掉重画
//    漏了（图上有块，压根没有框）  → **点「补一个」，在它上面拖一个框**
//    歪了（框太大压到邻居 / 偏了）  → 选中后拖边上的把手改大小、拖框内挪位置
//
//  「漏了」是最初漏掉的：删除 / 合并 / 拆开 / 改名全都要求先有一个框才能操作，
//  于是「图上明明有一块但没框住」时用户什么都做不了 —— 只能退出去重来，
//  而重来大概率还是漏同一块。所以「拖一下补一个」是这屏的地基，不是锦上添花。
//
//  分区对齐模式（`gridsReady`）改的是格子，不是框：格子在上一步按区对好了，合并、拆分、补一个、编辑格子
//  都只是换一批格子，不用再对一次，见 `PartsCellEdit`。零件按自己的轮廓画，见 `PartShape`。
//  在所有区外面、还没对过格子的零件，没有格子可用，还是照多零件模式那样改框。
//

import SwiftUI

struct PartsListStepView: View {
    /// 每张图纸一份工作图，下标是第几张（见 `BeadPart.page`）
    let pages: PartsPages
    /// 每张图纸的零件区
    let rois: [CGRect]
    @Binding var parts: [BeadPart]
    let onContinue: () -> Void
    /// 标了插件、分了组就存一次。一张图纸一两百个零件，分到一半退出不能白分。
    let onPersist: () -> Void
    /// 这张图纸对应的项目。只用来找它的原图副本（「拼好了」要删的就是那个）。
    let projectId: UUID
    /// 用户在这一屏补了张原图。调用方据此重新裁一次工作图。
    let onSourceLoaded: () -> Void
    /// 分区对齐模式：格子已经按区对好，下一步直接去底色。这个模式不逐个看零件，
    /// 所以分组、镜像复制都在这一屏做，图上能框选一批。
    var gridsReady = false
    /// 镜像复制和取消复制，交给容器做（板上的摆放要一起改）。只有分区对齐模式给：那边不经过「量格子」，
    /// 得在清单里点。nil = 不显示这个按钮。
    var onEditCopies: ((Set<UUID>, PartCopyEdit) -> Void)?
    /// 分区对齐模式里每张图纸分好的区。零件按区里的格子改
    var zones: [Int: [PartsGridBlock]] = [:]
    /// 每个区逐格看过的结果。框选、补零件时靠它知道哪些格子像有豆子却没算进零件
    var surveys: Binding<[UUID: PartsSheetCells]> = .constant([:])
    /// 图纸色号表上一共多少颗，跟认出来的颗数摆在一起对照。0 = 没有色号表，或者用量是占位的
    var legendTotal = 0
    /// 判过色的零件添了新格子，给它们判颜色。判不了返回 nil
    var judge: (BeadPart) -> BeadPart? = { _ in nil }

    @State private var selection: Set<UUID> = []
    /// 上面那块图现在摆的是第几张图纸。一次只摆一张，不拼成长条。
    @State private var page = 0
    @State private var thumbnails: [UUID: UIImage] = [:]
    /// 裁每张缩略图时零件的样子。跟现在不一样才重裁
    @State private var thumbnailKeys: [UUID: ThumbnailKey] = [:]
    @State private var roiImage: UIImage?
    @State private var roiImageRegion: CGRect = .zero
    @State private var renamingPart: BeadPart?
    @State private var renameText: String = ""
    /// 最近一次是从图上点中的零件。用来驱动下面的缩略图滚过去；
    /// 单独一个 State 而不是复用 `selection`，是因为在缩略图里点选时不该再滚一次。
    @State private var lastTappedOnImage: UUID?
    @State private var splitting = false
    @State private var splitFailed = false
    /// 正在图上拖的框（屏幕坐标），补零件、框选都用它。松手即清空。
    @State private var draftRect: CGRect?
    /// 选中零件正在被拖的框（归一化）。拖动中只改它，松手才写进零件，理由见 `PartEditHandles`。
    @State private var boxPreview: CGRect?
    /// 松手后等用户确认的新框。零件已经对好网格或核对过颜色时才会有，见 `commitBounds`。
    @State private var pendingBounds: PendingBoundsChange?
    /// 图上的缩放和平移。小零件在整张零件区里只有几个点大，不放大根本框不住；
    /// 放大之后不能平移又等于没放大。
    ///
    /// 缩放锚点固定在**中心**，「捏哪儿放大哪儿」靠同步改 `pan` 实现（见 `pinchGesture`）。
    /// 这么绕一下是为了让平移有确定的边界可以夹 —— 锚点跟着手指跑的话，
    /// 「图不能被拖出屏幕」这条约束就没有简单解。
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var lastPan: CGSize = .zero
    /// 捏合开始时手指下面是内容的哪一点（内容坐标）+ 它当时在屏幕的哪儿。
    /// 用来在缩放过程中把这一点钉在原地。
    @State private var pinchContentAnchor: CGPoint?
    @State private var pinchScreenPoint: CGPoint = .zero

    /// 单指在图上拖是干什么的。
    ///
    /// **默认是移动图片。** 早先没有这个状态，单指拖一律新建框 ——
    /// 放大之后想挪一下看别处，手指一落就啪地多出一个零件框，而且根本挪不了。
    /// 新建框是低频动作，不该占着默认手势。
    private enum Tool {
        case pan
        /// 补一个零件：拖一个框
        case add
        /// 框选：拖一个框，框里的零件都选中。只有分区对齐模式有。
        ///
        /// 不要改回徒手画圈。一圈没画完就说不清圈住了哪些：松手前不亮，用户看不出圈了谁；
        /// 随时拿一条直线把起点和手指连起来算，零件又忽亮忽灭，亮的都不是他圈的。方框拖到哪都说得清。
        case select
        /// 拆分：沿分界处划一条线。只有分区对齐模式有
        case cut
        /// 编辑格子：划过的格子补进零件，或者从零件里去掉。只有分区对齐模式有
        case paint
    }
    @State private var tool = Tool.pan
    private var addingPart: Bool { tool == .add }
    private var selecting: Bool { tool == .select }
    /// 正盯着一个零件改它的格子
    private var editingCells: Bool { tool == .cut || tool == .paint }
    /// 这个框是从哪一点开始拖的（屏幕坐标）
    @State private var draftStart: CGPoint = .zero
    /// 选中的这批已经分过组、复制过，或者刚合并、刚补出来。再框、再点别的零件就是另起一批；没处理过的是往里加。
    @State private var selectionHandled = false
    /// 刚点「镜像复制」多出一份的零件。紧接着点「取消复制」只撤这几个，选中里原来就有两份的不动。
    @State private var justCopied: Set<UUID> = []
    /// 进清单时说明框选能做什么。用户点了「不再提示」就不再弹。
    /// 键名是以前画圈时起的，不要改：改了等于换一个开关，点过「不再提示」的用户会再弹一次。
    @AppStorage("partsLassoIntroHidden") private var hidesSelectIntro = false
    @State private var showingSelectIntro = false
    // 以下几个只有分区对齐模式用
    @State private var shapes = PartShapeCache()
    /// 现在这张图纸的几个区都逐格看过了
    @State private var surveyed = false
    /// 框住的格子。从「待检查」点过来时，是那一处漏认的格子
    @State private var boxed: Boxed?
    /// 现在点「合并」会合成什么样
    @State private var plan: Plan?
    /// 改之前的清单，一步一份，撤销用
    @State private var history: [[BeadPart]] = []
    /// 手指正在划的线（屏幕坐标）
    @State private var stroke: [CGPoint] = []
    /// 这一笔划过的格子，松手才改零件
    @State private var painted: Set<SheetCell> = []
    /// 这一笔是去掉格子。按落笔的那一格定：落在零件上就是去掉，落在外面就是补上
    @State private var erasing = false
    /// 这一笔的格子按哪个区、哪张网格编号。只在「编辑格子」时用
    @State private var strokeGrid: (zone: PartsGridBlock, grid: PartsGridCalibration)?
    /// 编辑格子时擦过的零件，擦之前是连成一块的样子。完成时擦断的分成两个
    @State private var wholes: [UUID: Set<SheetCell>] = [:]
    /// 刚才那条线没把零件分开
    @State private var cutMissed = false
    /// 可能认错的地方，查看过的不再列
    @State private var spots: [Spot] = []
    @State private var checkedSpots: [CGRect] = []
    @State private var canvasSize: CGSize = .zero
    /// 正对着看的那一块。底部按钮收放时画布会变高变矮，变完再对准一次；用户自己挪动过图就不管了
    @State private var focusRect: CGRect?

    private struct Boxed: Equatable {
        let zone: PartsGridBlock
        var cells: Set<SheetCell>
    }

    private struct Plan {
        let zone: PartsGridBlock
        let merged: PartsCellEdit.Combined
        /// 选中的零件之外还要添进来的格子，在图上标出来
        let added: Path
    }

    private struct Spot {
        let rect: CGRect
        /// nil = 漏认的格子，记在 `boxed` 里
        var partId: UUID?
        var boxed: Boxed?
    }

    /// 这次进清单已经弹过。从后面几步退回来不再弹一遍。
    @State private var selectIntroShown = false
    @State private var showingFinishedConfirm = false
    /// 原图副本还在不在。拼好了删掉之后这一行就消失。
    @State private var sourceBytes = 0

    private let columns = [GridItem(.adaptive(minimum: 86), spacing: Theme.Spacing.md)]

    var body: some View {
        // 两两比较一遍所有框，每次刷新只算这一次，图上和缩略图共用。
        // 拖框、缩放时 body 每帧都重跑，放进 ForEach 里每格各算一遍会拖慢手感。
        let overlapping = overlappingPartIDs
        VStack(spacing: 0) {
            PatternSourceBanner(projectId: projectId) {
                sourceBytes = PatternSourceStore.byteSize(for: projectId)
                onSourceLoaded()
            }
            if pages.count > 1 {
                // 格子改到一半不能翻走：擦断的零件要点「完成」才会分开
                PartsPagePicker(count: pages.count, selection: $page).disabled(editingCells)
            }
            if !editingCells { spotsBar }
            // 横着的屏（Duo 横放、iPad 横屏、iPhone 横屏）上下叠放时，图一摆缩略图就被挤没了，
            // 所以左右各一半：左边图，右边缩略图和按钮。
            // 不用 ArrangementView：Duo 合上横放时它会把副栏整个收掉，缩略图和按钮都没了（排布页实测）。
            GeometryReader { geo in
                if geo.size.width > geo.size.height {
                    HStack(spacing: 0) {
                        preview(overlapping: overlapping)
                            .frame(maxWidth: .infinity)
                        Divider()
                        VStack(spacing: 0) {
                            // 正盯着一个零件改格子时不能换选别的
                            partGrid(overlapping: overlapping).allowsHitTesting(!editingCells)
                            footer
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(spacing: 0) {
                        // 图纸是竖长的，240pt 高只剩不到 180pt 宽，五十几个框挤成一团看不清谁是谁，
                        // 所以高屏上给到 340pt；屏不够高时（Duo 竖着拿）跟缩略图平分剩下的空间。
                        // 分区对齐模式里要在图上画的时候收起缩略图，地方全给图纸：零件太小画不准。
                        let drawing = gridsReady && tool != .pan
                        preview(overlapping: overlapping)
                            .frame(maxHeight: drawing ? .infinity : 340)
                        Divider()
                        if !drawing { partGrid(overlapping: overlapping) }
                        footer
                    }
                }
            }
        }
        .background(Theme.ColorToken.Surface.background)
        .background(BackSwipeLock(locked: tool != .pan))
        .navigationTitle("零件清单")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !history.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { Button("撤销", action: undo) }
            }
        }
        .onAppear {
            guard gridsReady, !hidesSelectIntro, !selectIntroShown, !parts.isEmpty else { return }
            selectIntroShown = true
            showingSelectIntro = true
        }
        .alert("框选零件并分组", isPresented: $showingSelectIntro) {
            Button("不再提示") { hidesSelectIntro = true }
            Button("知道了", role: .cancel) {}
        } message: {
            Text("框选一批零件后，可进行以下操作：\n\n分组：例如分为头、身体、插件等。排板时零件只在组内打乱，不同组的零件不会混在一起。\n\n镜像复制：为选中的零件各添加一份镜像。\n\n合并：将框选的部分合为一个零件，无需重新对齐网格。")
        }
        .alert("重命名零件", isPresented: Binding(
            get: { renamingPart != nil },
            set: { if !$0 { renamingPart = nil } }
        )) {
            TextField("名字", text: $renameText)
            Button("取消", role: .cancel) { renamingPart = nil }
            Button("保存") { commitRename() }
        } message: {
            Text("留空则使用默认编号。")
        }
        .alert("无法拆分此零件", isPresented: $splitFailed) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("该区域在图上连成一片，无法自动拆分。如果确实是两个零件，可先将其删除，再点击「补一个」分别添加。")
        }
        .alert("调整零件范围？", isPresented: Binding(
            get: { pendingBounds != nil },
            set: { if !$0 { pendingBounds = nil } }
        )) {
            Button("调整", role: .destructive) {
                if let change = pendingBounds {
                    remember()
                    applyBounds(change.bounds, to: change.partId)
                }
                pendingBounds = nil
            }
            Button("取消", role: .cancel) { pendingBounds = nil }
        } message: {
            Text("此零件已对齐的网格和核对过的颜色将被清除。")
        }
        // 换了选中就丢掉上一个零件没提交的预览，免得套到新零件头上。
        .onChange(of: selection) { _, _ in
            boxPreview = nil
            justCopied = []
            updatePlan()
        }
        .onChange(of: boxed) { _, _ in updatePlan() }
        .onChange(of: parts) { _, _ in
            updatePlan()
            updateSpots()
        }
        // 换了一张图就从整张看起。正在补的零件也收掉：那个框是要画在上一张上的。
        .onChange(of: page) { _, _ in
            zoom = 1; lastZoom = 1
            pan = .zero; lastPan = .zero
            tool = .pan
            draftRect = nil
            boxed = nil
            focusRect = nil
            // 「待检查」说的是上一张上的地方，这一张看完再列
            spots = []
        }
        .task { sourceBytes = PatternSourceStore.byteSize(for: projectId) }
        .alert("确认已完成拼装？", isPresented: $showingFinishedConfirm) {
            Button("拼好了，删掉原图", role: .destructive) {
                PatternSourceStore.remove(for: projectId)
                sourceBytes = 0
            }
            Button("还没有", role: .cancel) {}
        } message: {
            if pages.count > 1 {
                // 追加的几张没有封面可退，删了就是看不到了，不只是变糊
                Text("会删掉全部 \(pages.count) 张图纸的原图副本，腾出 \(byteText(sourceBytes))。\n零件、格子、色号这些都会留着，高亮照常能用；第一张之后的图纸将无法再查看原图。")
            } else {
                Text("会删掉这张图纸的原图副本，腾出 \(byteText(sourceBytes))。\n零件、格子、色号这些都会留着，高亮照常能用；只是「核对颜色」里的小图会变糊一点。")
            }
        }
        .task(id: ThumbnailTrigger(page: page, imageSize: work?.image.size, parts: parts.map(thumbnailKey))) {
            let allPages = pages
            let source = work
            let region = roi
            let cutsOut = gridsReady
            // 没变的零件用原来那张：分区对齐模式要一个个抠图，改一格就把几百个全抠一遍会卡
            let wanted = Dictionary(parts.map { ($0.id, thumbnailKey($0)) }, uniquingKeysWith: { first, _ in first })
            let stale = parts.filter { thumbnailKeys[$0.id] != wanted[$0.id] }
            let built = await Task.detached(priority: .userInitiated) {
                var thumbs = PartsThumbnailMaker.make(for: stale, from: allPages)
                if cutsOut {
                    for part in stale { PartsThumbnailMaker.cutOut(part, from: allPages).map { thumbs[part.id] = $0 } }
                }
                return (thumbs: thumbs, crop: source.flatMap { PartsThumbnailMaker.cropExact($0, normalized: region) })
            }.value
            // 裁的这一下用户可能已经翻到别的张了，别拿上一张的图盖掉这一张
            guard !Task.isCancelled else { return }
            thumbnails = thumbnails.filter { wanted[$0.key] == thumbnailKeys[$0.key] }
                .merging(built.thumbs) { _, new in new }
            thumbnailKeys = wanted
            roiImage = built.crop?.image
            roiImageRegion = built.crop?.rect ?? .zero
        }
        .task(id: surveySignature) { await survey() }
    }

    /// 缩略图只在「零件集合真的变了」时重建 —— 选中态变化不该触发一次全量裁图。
    /// 工作图本身也算：用户中途补了张原图，图换成高清的了，小图得跟着重裁，
    /// 否则他选完原图看到的还是原来那些糊图，只会以为没生效。
    private struct ThumbnailTrigger: Equatable {
        let page: Int
        let imageSize: CGSize?
        let parts: [ThumbnailKey]
    }

    private struct ThumbnailKey: Equatable {
        let id: UUID
        let imageSize: CGSize?
        let bounds: CGRect
        /// 占哪几格，判过色的看颜色（核对颜色那屏擦格子只改颜色）。多零件模式只按框裁，这两样恒为空
        let mask: [String]?
        let cells: [[PartCellFill]]
    }

    private func thumbnailKey(_ part: BeadPart) -> ThumbnailKey {
        ThumbnailKey(id: part.id, imageSize: pages.work(for: part)?.image.size, bounds: part.bounds,
                     mask: gridsReady ? part.beadMask : nil, cells: gridsReady ? part.cells : [])
    }

    private var surveySignature: String {
        "\(page)|\(work?.image.size ?? .zero)" + (zones[page] ?? []).map(\.id.uuidString).joined()
    }

    /// 上一步切零件时逐格看过的直接用。重新打开项目时没有，在这里补看一遍。
    private func survey() async {
        guard gridsReady else { return }
        let missing = (zones[page] ?? []).filter { surveys.wrappedValue[$0.id]?.calibration != $0.calibration }
        surveyed = missing.isEmpty
        if let work, !missing.isEmpty {
            let limit = roi
            let found = await Task.detached(priority: .userInitiated) {
                missing.compactMap { block in
                    PartsSheetGrid.survey(work: work, block: block, within: limit).map { (block.id, $0) }
                }
            }.value
            guard !Task.isCancelled else { return }
            surveys.wrappedValue.merge(found) { _, new in new }
            surveyed = true
        }
        updatePlan()
        updateSpots()
    }

    /// 零件在图上的样子。多零件模式按框画，返回 nil
    private func shape(of part: BeadPart) -> PartShape? {
        gridsReady ? shapes.shape(of: part, zones: zones[part.pageIndex] ?? []) : nil
    }

    /// 现在摆着的这一张的零件区和工作图
    private var roi: CGRect {
        rois.indices.contains(page) ? rois[page] : (rois.first ?? CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    private var work: PartsWorkImage? { pages[page] }

    /// 这张图纸的零件区（改框时夹在里面）
    private func roi(of part: BeadPart) -> CGRect {
        rois.indices.contains(part.pageIndex) ? rois[part.pageIndex] : roi
    }

    /// 零件清单的顺序：先按第几张，同一张里按框**现在的位置**重新分行，规则见 `PartsDetector.readingRows`。
    ///
    /// 不信存下来的 `rowBand`：拆开、补框、合并都是借别人的行号，
    /// 一个横跨两行的大框拆开后，拆出来的十几块行号全一样，只剩按横坐标排，
    /// 编号就在两行之间上下来回跳。
    static func ordered(_ parts: [BeadPart]) -> [BeadPart] {
        Dictionary(grouping: parts, by: \.pageIndex)
            .sorted { $0.key < $1.key }
            .flatMap { _, onPage in
                PartsDetector.readingRows(onPage.map(\.bounds)).flatMap { $0.map { onPage[$0] } }
            }
    }

    /// 编号已经被后面几步用上了：有零件在「量格子」那屏点过「对齐了」，或者判过色。
    /// 从这以后「量格子」、核对、板子、组装几屏都按清单位置叫「零件 N」，用户是记着号在干活的。
    static func numberingInUse(_ parts: [BeadPart]) -> Bool {
        parts.contains { $0.hasCells || $0.isGridConfirmed }
    }

    /// 补框、合并、拆开之后的顺序。`newIds` 是这次新进清单（或者框变了）的那几块。
    ///
    /// 编号还没被用上时整页重排。用上了就**只给新的这几块找位置**，其余零件的先后一个不动：
    /// 整页重排的结果跟页上所有框有关，补一个框就可能让一大片零件改号，
    /// 用户在板子上看到的「零件 7」回来补了个框就成了「零件 12」。
    /// 老图纸当初是按旧规则排的，跟新规则排出来的不一样，这种情况尤其容易碰上。
    static func ordered(_ parts: [BeadPart], inserting newIds: Set<UUID>) -> [BeadPart] {
        let fresh = ordered(parts)
        guard numberingInUse(parts) else { return fresh }
        var result = parts.filter { !newIds.contains($0.id) }
        // 新的一块跟在整页重排时排在它前面的那一块后面
        for (i, part) in fresh.enumerated() where newIds.contains(part.id) {
            let before = i == 0 ? nil : result.firstIndex { $0.id == fresh[i - 1].id }
            result.insert(part, at: before.map { $0 + 1 } ?? 0)
        }
        return result
    }

    // MARK: - 上半：图上的框

    private func preview(overlapping: Set<UUID>) -> some View {
        GeometryReader { geo in
            let transform = canvasTransform(in: geo.size)
            ZStack(alignment: .topLeading) {
                if let roiImage {
                    // 按放大后的**最终尺寸**摆图，不用 scaleEffect（同「量格子」那屏）。
                    // scaleEffect 是图层变换：图先按画布大小栅格化，再整层拉大 8 倍 ——
                    // 放大的是那张已经缩小过的栅格，用户特地留的原图一个像素都用不上。
                    let box = transform.screenRect(transform.region)
                    Image(uiImage: roiImage)
                        .resizable()
                        // 放大到超过原图分辨率时用最近邻，豆子边界是硬的；
                        // 缩小时用默认插值，否则 1 像素的格线会抖成摩尔纹。
                        .interpolation(box.width >= roiImage.size.width ? .none : .high)
                        .frame(width: box.width, height: box.height)
                        .position(x: box.midX, y: box.midY)
                }
                PartsBoxOverlay(parts: parts, page: page, selection: shownSelection(transform), transform: transform,
                                override: shownOverride, overlapping: overlapping,
                                groupColors: groupColors, gridsReady: gridsReady, shape: shape(of:))
                if let plan, !editingCells {
                    plan.added.applying(transform.affine).fill(Color.orange.opacity(0.45))
                        .allowsHitTesting(false)
                }

                if let draftRect {
                    Rectangle()
                        .strokeBorder(Theme.ColorToken.Morandi.honey, lineWidth: selecting ? 2.5 : 1.5)
                        // 框选时只铺很淡的一层：选中的零件也是橙色，铺浓了分不出框到了哪些
                        .background(Rectangle().fill(Theme.ColorToken.Morandi.honey.opacity(selecting ? 0.08 : 0.2)))
                        .frame(width: draftRect.width, height: draftRect.height)
                        .position(x: draftRect.midX, y: draftRect.midY)
                        .allowsHitTesting(false)
                }

                gestureCatcher(in: geo.size, transform: transform)
                if editingCells {
                    cellEditOverlay(transform).allowsHitTesting(false)
                    cellEditTouches(in: geo.size, transform: transform)
                } else if tool != .pan {
                    boxTouches(in: geo.size, transform: transform)
                }

                // 正好选中一个零件时，露出编辑把手：四条边中点各一个改大小，框内单指拖挪位置。
                // 压在手势层之上，所以拖把手不会连带平移画布。
                // 补零件、框选时不出现：那会儿单指拖是在画，把手会抢走这个手势。
                // 在区里的零件也不出现：它改的是格子，拖框会把对好的格子清掉。
                if tool == .pan, selection.count == 1,
                   let selected = parts.first(where: { selection.contains($0.id) }),
                   selected.pageIndex == page, shape(of: selected)?.zone == nil {
                    PartEditHandles(
                        bounds: selected.bounds,
                        shownBounds: shownOverride?.bounds ?? selected.bounds,
                        roi: roi(of: selected),
                        transform: transform,
                        isPinching: pinchContentAnchor != nil,
                        preview: $boxPreview,
                        onCommit: { commitBounds($0, to: selected.id) },
                        onTap: { point in
                            let n = transform.normalized(point)
                            // 落在这个框里就是取消选中它。不走 toggleHit：那边取的是
                            // 「面积最小」的命中框，框里套着更小的零件时（补框时框大了一圈、
                            // 或者合并出来的大框），点框身会把里面那个小的选进来变成「已选 2 个」，
                            // 跟用户点下去的意思正好相反。
                            if selected.bounds.contains(n) { toggle(selected.id) }
                            else { toggleHit(atNormalized: n) }
                        }
                    )
                    // 换一个零件就是一套新的拖动状态。系统中途打断手势时不会回调 onEnded，
                    // 没有这一行的话，残留的拖动状态会带到下一个选中的零件上。
                    .id(selected.id)
                }
            }
            // 捏合挂在**画布这一层**，不挂在手势层或把手层上：两根手指一根落在选中框里、
            // 一根落在框外时，分属两个兄弟视图，各挂各的就合不成一次捏合 ——
            // 实测是框被拖走、图没放大。挂在共同的父级上，两根手指落在哪儿都算。
            // ZStack 铺满画布，所以 `startLocation` 是画布坐标。
            // 在图上画的时候不用它：那几层手势自己认双指（见 `CanvasTouchLayer`），两套一起认会抖。
            .simultaneousGesture(pinchGesture(in: geo.size), including: tool == .pan ? .all : .subviews)
            .onAppear { canvasSize = geo.size }
            .onChange(of: geo.size) { old, new in
                canvasSize = new
                guard gridsReady else { return }
                if let focusRect { focus(on: focusRect, in: new) } else { keepView(from: old, to: new) }
            }
        }
        .background(Theme.ColorToken.Surface.subtle)
        // 单指拖是在画的时候（补零件、框选、拆分、编辑格子）给画布描一圈，让这件事看得见
        .overlay(
            Rectangle()
                .stroke(Theme.ColorToken.Morandi.honey, lineWidth: tool == .pan ? 0 : 3)
                .allowsHitTesting(false)
        )
        // 必须裁：图是按放大后的**最终尺寸** `.frame` + `.position` 摆的，本来就会超出画布的框 ——
        // 少了这一行，放大后的图会盖到导航栏和缩略图上。
        .clipped()
        // `.clipped()` 只裁画面、不裁点按：伸出去的那一截看不见，却照样接点按，
        // 把上面的翻页条盖死。点按也只认画布这一块。
        .contentShape(Rectangle())
    }

    private func canvasTransform(in size: CGSize) -> PartsCanvasTransform {
        PartsCanvasTransform(
            region: roiImageRegion.width > 0 && roiImageRegion.height > 0 ? roiImageRegion : roi,
            display: PartsRegionStepView.aspectFitRect(imageSize: roiImage?.size ?? CGSize(width: 1, height: 1), in: size),
            size: size, zoom: zoom, pan: pan
        )
    }

    /// 可能认错的地方。按钮都不要浮在图上：会盖住零件，盖住的那几个看不见，也点不到、框不到。
    /// 也不要放到图下面：选中零件后底部变高，这一行会往上跳，接着点下一处就点到缩略图上了。
    @ViewBuilder
    private var spotsBar: some View {
        if !spots.isEmpty {
            Button(action: showNextSpot) {
                HStack {
                    Label("\(spots.count) 处待检查", systemImage: "exclamationmark.magnifyingglass")
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(Theme.ColorToken.Text.tertiary)
                }
                .font(.footnote.weight(.medium))
                .padding(.horizontal, Theme.Spacing.lg)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.ColorToken.Text.primary)
            Divider()
        }
    }

    /// 平时的手势层：点选、单指移动图片。在图上画的时候上面另盖一层（`boxTouches`、`cellEditTouches`）。
    /// 触点永远是**真实屏幕点**，靠 `transform` 换成图纸上的归一化坐标。
    ///
    /// 一开始是把手势挂在 `.scaleEffect` 之后的视图上，指望 SwiftUI 把触点映射回
    /// 内容坐标系 —— 实测不是：放大到 4 倍再拖框，框会落到别的零件上。
    /// 现在整层都不用 scaleEffect 了，画和摸在同一套坐标里，不需要再猜。
    private func gestureCatcher(in size: CGSize, transform: PartsCanvasTransform) -> some View {
        // 点选和单指拖必须并进同一个 SimultaneousGesture：分开挂的话
        // DragGesture 会把 tap 整个吃掉，点零件变成没反应。捏合挂在外面画布那一层（见 `preview`）。
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                SimultaneousGesture(
                    SpatialTapGesture()
                        .onEnded { value in
                            toggleHit(atNormalized: transform.normalized(value.location))
                        },
                    DragGesture(minimumDistance: 4)
                        .onChanged { value in
                            focusRect = nil
                            pan = clampPan(CGSize(
                                width: lastPan.width + value.translation.width,
                                height: lastPan.height + value.translation.height
                            ), in: size)
                        }
                        .onEnded { _ in lastPan = pan }
                )
            )
    }

    /// 补零件、框选：单指拖一个框。拖到一半落下第二根手指就是要缩放，那个框作废。
    private func boxTouches(in size: CGSize, transform: PartsCanvasTransform) -> some View {
        CanvasTouchLayer(
            onOneFingerBegan: { draftStart = $0 },
            onOneFingerChanged: { offset in
                let rect = CGRect(corner: draftStart, to: CGPoint(x: draftStart.x + offset.width, y: draftStart.y + offset.height))
                // 没拖开就松手的是点选。拖开过就一直是框，拖回起点也不算点
                if draftRect != nil || Self.isOpened(rect) { draftRect = rect }
            },
            onOneFingerEnded: {
                let drawn = draftRect
                draftRect = nil
                guard let drawn else {
                    if selecting { toggleHit(atNormalized: transform.normalized(draftStart)) }
                    return
                }
                guard Self.isOpened(drawn) else { return }
                if selecting {
                    select(drawn, transform: transform)
                } else {
                    addPart(from: transform.normalized(drawn.origin),
                            to: transform.normalized(CGPoint(x: drawn.maxX, y: drawn.maxY)))
                }
            },
            onOneFingerCancel: { draftRect = nil },
            onTwoFingerBegan: { pinchBegan(at: $0, in: size) },
            onTwoFingerChanged: { pinchChanged(to: $0, scale: $1, in: size) },
            onTwoFingerEnded: { pinchEnded() },
            onTap: { if selecting { toggleHit(atNormalized: transform.normalized($0)) } }
        )
    }

    /// 图上画成选中的零件。框还没拖完就把框到的算进去，不用等松手才知道选了哪些。
    private func shownSelection(_ transform: PartsCanvasTransform) -> Set<UUID> {
        guard selecting, let draftRect, Self.isOpened(draftRect) else { return selection }
        let hits = partsBoxed(in: visible(draftRect, transform: transform))
        guard !hits.isEmpty else { return selection }
        return (selectionHandled ? [] : selection).union(hits.map(\.id))
    }

    /// 拖开了没有，挡掉误触。只看长的那一边：只有一颗豆高的扁长零件是真实存在的，拖出来的框就是很扁。
    /// 拖开又拖回起点的也不算，那是不想要了
    private static func isOpened(_ rect: CGRect) -> Bool { max(rect.width, rect.height) >= 10 }

    /// 屏幕上的框换成图纸上的。放大后手指常会拖出画布，外面那些看不见的零件不算；图纸外面没有格子，也不算
    private func visible(_ rect: CGRect, transform: PartsCanvasTransform) -> CGRect {
        let shown = rect.intersection(CGRect(origin: .zero, size: transform.size))
        guard !shown.isNull else { return .null }
        return CGRect(corner: transform.normalized(shown.origin), to: transform.normalized(CGPoint(x: shown.maxX, y: shown.maxY)))
            .intersection(roi)
    }

    /// 框住了大半的零件。零件挨得近，要求整个都在框里的话很难框准。
    /// 格子跟哪个区都对不上、或者还没对过格子的零件，看它的中心在不在框里。
    private func partsBoxed(in rect: CGRect) -> [BeadPart] {
        parts.filter { part in
            guard part.pageIndex == page, rect.intersects(part.bounds) else { return false }
            // 错开的零件，按它自己压着的网格算
            guard let shape = shape(of: part), let span = shape.grid.flatMap({ PartsCellEdit.span(of: rect, on: $0) }) else {
                return rect.contains(CGPoint(x: part.bounds.midX, y: part.bounds.midY))
            }
            return shape.cells.filter(span.contains).count * 2 >= shape.cells.count
        }
    }

    /// 框住了哪几格，只算一个区的。漏认的零件不在清单里，得靠格子才知道框没框住
    private func cellsBoxed(in rect: CGRect, hits: [BeadPart]) -> Boxed? {
        guard !rect.isNull, let zone = hits.lazy.compactMap({ shape(of: $0)?.zone }).first ?? zone(at: CGPoint(x: rect.midX, y: rect.midY))
        else { return nil }
        var cells = cells(in: rect, of: zone)
        if !hits.isEmpty {
            // 框到了整个的零件，框里就只有漏认的格子还有用。已经归了零件的不留：
            // 一会儿把这几个零件点掉，会当成要从它们身上分一块
            let sheet = surveys.wrappedValue[zone.id]
            cells = cells.filter { sheet?.looksMissed($0) == true }
            for part in parts where part.pageIndex == page && rect.intersects(part.bounds) { cells.subtract(shape(of: part)?.cells ?? []) }
            cells = PartsCellEdit.clumps(cells, around: Set(hits.flatMap { shape(of: $0)?.cells ?? [] }))
        }
        return cells.isEmpty ? nil : Boxed(zone: zone, cells: cells)
    }

    /// 框住了这个区的哪几格。零件整排错开的地方，按那里实际压着的网格算，不然会差一排
    private func cells(in rect: CGRect, of zone: PartsGridBlock) -> Set<SheetCell> {
        guard let grid = zone.calibration else { return [] }
        let sheet = surveys.wrappedValue[zone.id], others = (zones[page] ?? []).filter { $0.id != zone.id }
        return PartsCellEdit.cells(in: rect.insetBy(dx: -grid.cellWidth, dy: -grid.cellHeight), on: grid).filter { cell in
            let own = sheet?.grid(at: cell) ?? grid, center = own.center(of: cell)
            // 框边伸进别的区的不算：那边的格子是另一套，会把人家的豆子当成漏认的又算一遍
            return roi.contains(center) && (zone.rect.contains(center) || !others.contains { $0.rect.contains(center) })
                && PartsCellEdit.span(of: rect, on: own)?.contains(cell) == true
        }
    }

    private func zone(at point: CGPoint) -> PartsGridBlock? {
        zones[page]?.first { $0.calibration?.isUsable == true && $0.rect.contains(point) }
    }

    /// 框里的零件全选中。
    private func select(_ drawn: CGRect, transform: PartsCanvasTransform) {
        let rect = visible(drawn, transform: transform), hits = partsBoxed(in: rect), inside = cellsBoxed(in: rect, hits: hits)
        guard !hits.isEmpty || inside != nil else { return }
        if selectionHandled { clearSelection() }
        selectionHandled = false
        selection.formUnion(hits.map(\.id))
        if let inside {
            // 大零件一次框不完，分几次框的合在一起。离得远的是另一处，不合
            let earlier = boxed.flatMap { $0.zone.id == inside.zone.id && PartsCellEdit.isNear($0.cells, inside.cells) ? $0.cells : nil }
            boxed = Boxed(zone: inside.zone, cells: inside.cells.union(earlier ?? []))
        }
        lastTappedOnImage = hits.first?.id
    }

    /// 两指捏合缩放。挂在画布那一层的 ZStack 上，理由见 `preview`。
    private func pinchGesture(in size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if pinchContentAnchor == nil {
                    pinchBegan(at: value.startLocation, in: size)
                }
                pinchChanged(to: pinchScreenPoint, scale: value.magnification, in: size)
            }
            .onEnded { _ in pinchEnded() }
    }

    private func pinchBegan(at point: CGPoint, in size: CGSize) {
        focusRect = nil
        pinchScreenPoint = point
        pinchContentAnchor = unzoomed(point, in: size)
    }

    private func pinchChanged(to point: CGPoint, scale: CGFloat, in size: CGSize) {
        guard let anchor = pinchContentAnchor else { return }
        zoom = max(1, min(maxZoom(in: size), lastZoom * scale))
        // 把捏合开始时手指下的那一点钉回手指底下
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        pan = clampPan(CGSize(
            width: point.x - center.x - (anchor.x - center.x) * zoom,
            height: point.y - center.y - (anchor.y - center.y) * zoom
        ), in: size)
    }

    private func pinchEnded() {
        lastZoom = zoom
        lastPan = pan
        pinchContentAnchor = nil
    }

    /// 分区对齐模式要改到单格，大图纸放大 8 倍一格还不到 10 点，手指点不准，所以按格子大小定上限。
    private func maxZoom(in size: CGSize) -> CGFloat {
        guard let grid = zones[page]?.lazy.compactMap(\.calibration).first(where: \.isUsable) else { return 8 }
        let t = canvasTransform(in: size)
        let cell = grid.cellWidth / t.region.width * t.display.width
        return cell > 0 ? max(8, 44 / cell) : 8
    }

    /// 放大到图上某一块，摆在画布中间
    private func focus(on rect: CGRect, in size: CGSize) {
        focusRect = rect
        let t = canvasTransform(in: size)
        let flat = PartsCanvasTransform(region: t.region, display: t.display, size: size, zoom: 1, pan: .zero).screenRect(rect)
        guard flat.width > 0, flat.height > 0 else { return }
        zoom = max(1, min(maxZoom(in: size), min(size.width / flat.width, size.height / flat.height) * 0.8))
        pan = clampPan(CGSize(width: -(flat.midX - size.width / 2) * zoom, height: -(flat.midY - size.height / 2) * zoom), in: size)
        pinchEnded()
    }

    /// 画布变高变矮时（收起、放出缩略图），画面中间还是原来那个地方，大小也不变
    private func keepView(from old: CGSize, to new: CGSize) {
        guard zoom > 1, old.width > 0, old.height > 0 else { return }
        let before = canvasTransform(in: old), after = canvasTransform(in: new)
        guard before.display.width > 0, after.display.width > 0 else { return }
        let center = before.normalized(CGPoint(x: old.width / 2, y: old.height / 2))
        let flat = PartsCanvasTransform(region: after.region, display: after.display, size: new, zoom: 1, pan: .zero).screen(center)
        zoom = max(1, min(maxZoom(in: new), zoom * before.display.width / after.display.width))
        pan = clampPan(CGSize(width: (new.width / 2 - flat.x) * zoom, height: (new.height / 2 - flat.y) * zoom), in: new)
        pinchEnded()
    }

    /// 屏幕点 → 缩放前的画布点。只给捏合用：捏合要把手指底下那一点钉在原地，
    /// 得先知道它在「没缩放的画布」上是哪儿。
    private func unzoomed(_ point: CGPoint, in size: CGSize) -> CGPoint {
        guard zoom > 0 else { return point }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        return CGPoint(x: center.x + (point.x - pan.width - center.x) / zoom,
                       y: center.y + (point.y - pan.height - center.y) / zoom)
    }

    /// 夹住平移，别让图被拖出容器（放大 z 倍后，最多能挪出去半个「多出来的部分」）。
    private func clampPan(_ offset: CGSize, in size: CGSize) -> CGSize {
        let limitX = max(0, (zoom - 1) * size.width / 2)
        let limitY = max(0, (zoom - 1) * size.height / 2)
        return CGSize(width: min(max(offset.width, -limitX), limitX),
                      height: min(max(offset.height, -limitY), limitY))
    }

    /// - Parameter n: 点在整张图纸上的归一化坐标（零件的 bounds 也是这套坐标）
    private func toggleHit(atNormalized n: CGPoint) {
        // 命中多个（框互相重叠）时取面积最小的那个 —— 用户点的多半是压在上面的小零件。
        let hits = parts.filter { $0.pageIndex == page && $0.bounds.contains(n) }
        // 知道占哪几格的，点在谁的格子上就是谁
        let exact = hits.first { part in shape(of: part)?.runs.contains { $0.contains(n) } ?? false }
        guard let hit = exact ?? hits.min(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height })
        else { return }
        toggle(hit.id)
        lastTappedOnImage = selection.contains(hit.id) ? hit.id : nil
    }

    // MARK: - 缩略图清单

    private func partGrid(overlapping: Set<UUID>) -> some View {
        ScrollViewReader { proxy in
            partGridContent(overlapping: overlapping)
                // 在图上点了一个框，缩略图要自己滚过来 —— 否则「我点的是哪个」
                // 还是得用户自己在五十几个格子里找。
                .onChange(of: lastTappedOnImage) { _, id in
                    guard let id else { return }
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
        }
    }

    private func partGridContent(overlapping: Set<UUID>) -> some View {
        ScrollView {
            if parts.isEmpty {
                ContentUnavailableView(
                    "未找到任何零件",
                    systemImage: "square.dashed",
                    description: Text("可能是上一步的框选范围未覆盖到零件。请返回上一步调整框选后重试，或点击下方「补一个」在图上手动框选。")
                )
                .padding(.top, Theme.Spacing.xxl)
            } else {
                LazyVGrid(columns: columns, spacing: Theme.Spacing.md) {
                    ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                        PartThumbnailCell(
                            title: part.displayName(order: index),
                            order: index + 1,
                            groupName: Self.groupLabel(of: part),
                            groupColor: groupColors[part.group],
                            copies: gridsReady ? part.copyCount : 1,
                            image: thumbnails[part.id],
                            isSelected: selection.contains(part.id),
                            isOverlapping: overlapping.contains(part.id)
                        )
                        .id(part.id)
                        .onTapGesture {
                            toggle(part.id)
                            // 点的是另一张图纸上的零件：上面那块图翻过去，框才看得见
                            if part.pageIndex != page { page = part.pageIndex }
                        }
                    }
                }
                .padding(Theme.Spacing.lg)
            }
        }
    }

    /// 每个分组在图上用什么颜色描框。分了好几批之后，得在图上看得出哪些已经分过、哪些还没有。
    /// 避开橙（选中）、红（重叠）、青（没分组）。
    private var groupColors: [BoardPartsGroup: Color] {
        guard gridsReady else { return [:] }
        let palette: [Color] = [.purple, .green, .blue, .pink, .indigo, .mint]
        var colors: [BoardPartsGroup: Color] = [.connector: .brown]
        // 按组名排：`customNames` 按清单里谁先出现排，再分一组前面的颜色就全换了
        let names = BoardPartsGroup.customNames(in: parts).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for (index, name) in names.enumerated() {
            colors[.custom(name)] = palette[index % palette.count]
        }
        return colors
    }

    /// 缩略图上写的组名。没分组的不写。
    private static func groupLabel(of part: BeadPart) -> String? {
        switch part.group {
        case .regular: return nil
        case .connector: return String(localized: "插件")
        case .custom(let name): return name
        }
    }

    // MARK: - 底部

    private var footer: some View {
        VStack(spacing: Theme.Spacing.md) {
            if editingCells {
                cellEditBar
            } else {
                listFooter
            }
        }
        .padding()
        .background(.regularMaterial)
    }

    @ViewBuilder
    private var listFooter: some View {
        if addingPart {
            Text(gridsReady ? "拖拽绘制一个框，框内的格子将成为一个零件"
                 : "在遗漏的区域拖拽绘制一个框；完成后会自动退出，以便移动图片继续添加")
                .font(.footnote)
                .foregroundStyle(Theme.ColorToken.Morandi.honey)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        } else if selection.isEmpty, boxed == nil, !selecting {
            Text(gridsReady ? summary
                 : "找到 \(parts.count) 个零件。点一下选中它，然后可以删除、合并、拆开或改名。\n两指捏合放大，单指拖动移动图片。")
                .font(.footnote)
                .foregroundStyle(Theme.ColorToken.Text.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            // 框选时一个都没选也占着位置，只是藏起来：底部一变高，图就会缩小、挪位，下一框会拖偏
            let nothing = selection.isEmpty && boxed == nil
            selectionControls
                .opacity(nothing ? 0 : 1)
                .allowsHitTesting(!nothing)
                .accessibilityHidden(nothing)
                .overlay {
                    if nothing {
                        Text("在图上拖动，框选零件")
                            .font(.headline)
                            .foregroundStyle(Theme.ColorToken.Text.primary)
                    }
                }
        }

        // **选没选中零件，这个按钮都在。** 拆分、编辑格子时整个底栏换掉，除外。以前它藏在「没选中任何零件」那一支里：
        // 补完一个零件之后它是选中状态，按钮就消失了，用户必须先点「取消选择」
        // 才能再补下一个 —— 而他压根不知道自己进了选中态，只看到按钮没了。
        HStack(spacing: Theme.Spacing.sm) {
            if gridsReady {
                Button {
                    tool = selecting ? .pan : .select
                    draftRect = nil
                } label: {
                    Label(selecting ? "结束框选" : "框选",
                          systemImage: selecting ? "xmark" : "rectangle.dashed")
                        .font(.footnote.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(selecting ? Theme.ColorToken.Morandi.honey : nil)
                // 图纸不在这台设备上时没什么可等的，照样能框一批来分组
                .disabled(!surveyed && work != nil)
            }
            Button {
                if addingPart {
                    tool = .pan
                } else {
                    tool = .add
                    draftRect = nil
                    clearSelection()
                }
            } label: {
                Label(addingPart ? "暂不添加" : (gridsReady ? "补零件" : "有零件没框住？补一个"),
                      systemImage: addingPart ? "xmark" : "plus.viewfinder")
                    .font(.footnote.weight(.medium))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(addingPart ? Theme.ColorToken.Morandi.honey : nil)
            .disabled(gridsReady && !surveyed)
            if gridsReady, !selecting, !addingPart {
                Button(action: beginPainting) {
                    Label("编辑格子", systemImage: "square.grid.3x3")
                        .font(.footnote.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                // 图纸不在这台设备上时看不见格子，添了也判不了颜色
                .disabled(!surveyed || work == nil)
            }
        }
        .lineLimit(1)

        if sourceBytes > 0, !selecting {
            HStack {
                Text("这张图纸留了一份原图，占 \(byteText(sourceBytes))")
                    .font(.caption2)
                    .foregroundStyle(Theme.ColorToken.Text.tertiary)
                Spacer()
                Button("拼好了") { showingFinishedConfirm = true }
                    .font(.caption2)
            }
        }

        Button {
            // 后面几步会给零件判颜色，回来再撤销就把颜色一起撤没了
            history = []
            // 回来时从平常的样子开始，不要还停在框选里
            tool = .pan
            onContinue()
        } label: {
            Label(gridsReady ? "下一步：底色和任意色" : "下一步：量格子",
                  systemImage: gridsReady ? "eyedropper" : "grid")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .disabled(parts.isEmpty)
    }

    /// 认出来多少，跟图纸自己写的数摆在一起：差得多就是有漏认、多认的
    private var summary: LocalizedStringKey {
        let beads = parts.reduce(0) { $0 + (shape(of: $1)?.count ?? 0) }
        guard legendTotal > 0 else { return "共 \(parts.count) 个零件，\(beads) 颗。\n点按零件进行修改，双指缩放，单指移动图片。" }
        return "共 \(parts.count) 个零件，\(beads) 颗，图纸色号表合计 \(legendTotal) 颗。\n点按零件进行修改，双指缩放，单指移动图片。"
    }

    /// 选中零件之后能做的事
    private var selectionControls: some View {
        VStack(spacing: Theme.Spacing.md) {
            // 四个操作 + 计数挤一行会换行成两层（实测在默认字号下就会），
            // 所以计数单独一行，按钮那行只放动词。
            HStack {
                Text(selection.isEmpty ? "已选 \(plan?.merged.cells.count ?? 0) 格" : "已选 \(selection.count) 个")
                    .font(.footnote)
                    .foregroundStyle(Theme.ColorToken.Text.secondary)
                Spacer()
                if gridsReady {
                    // 改形状的三个按钮占满了下面那一行，这两个挪上来
                    Button("改名") { beginRename() }
                        .font(.footnote)
                        .disabled(selection.count != 1)
                        .padding(.trailing, Theme.Spacing.md)
                    Button("删除", role: .destructive) { deleteSelected() }
                        .font(.footnote)
                        .disabled(selection.isEmpty)
                        .padding(.trailing, Theme.Spacing.md)
                }
                Button("取消选择") { clearSelection() }
                    .font(.footnote)
            }

            if gridsReady { cellActions } else { boxActions }

            partMarks
        }
    }

    /// 分区对齐模式：改的是零件占哪几格
    private var cellActions: some View {
        let chosen = parts.filter { selection.contains($0.id) }
        let single = chosen.count == 1 ? chosen.first : nil
        let onGrid = single.map { $0.pageIndex == page && shape(of: $0)?.zone != nil } ?? false
        return HStack(spacing: Theme.Spacing.sm) {
            Button(action: combine) {
                Label(selection.isEmpty ? "设为零件" : "合并", systemImage: "square.on.square").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(plan == nil && !canMergeBoxes)

            Button {
                if onGrid { beginCutting() } else { splitSelected() }
            } label: {
                Label("拆分", systemImage: "square.split.2x1").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(single?.pageIndex != page || splitting)
        }
        .font(.footnote)
        .lineLimit(1)
    }

    /// 选中的几块里有不在区里的，没有共同的格子，只能照多零件模式那样按框合
    private var canMergeBoxes: Bool {
        let chosen = parts.filter { selection.contains($0.id) }
        return chosen.count > 1 && Set(chosen.map(\.pageIndex)).count == 1 && chosen.contains { shape(of: $0)?.zone == nil }
    }

    /// 多零件模式：改的是框
    private var boxActions: some View {
        HStack(spacing: Theme.Spacing.sm) {
            Button(role: .destructive) { deleteSelected() } label: {
                Label("删除", systemImage: "trash").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button { mergeSelected() } label: {
                Label("合并", systemImage: "square.on.square").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(selection.count < 2
                      || Set(parts.filter { selection.contains($0.id) }.map(\.pageIndex)).count > 1)

            Button { splitSelected() } label: {
                Label("拆分", systemImage: "square.split.2x1").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(selection.count != 1 || splitting)

            Button { beginRename() } label: {
                Label("改名", systemImage: "pencil").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(selection.count != 1)
        }
        .font(.footnote)
        .lineLimit(1)
    }

    /// 插件、分组、镜像复制。分组放在这一屏是因为这里能多选：一组零件常常有十几个，
    /// 在「量格子」那屏得一个一个标。
    private var partMarks: some View {
        let chosen = parts.filter { selection.contains($0.id) }
        let allConnectors = !chosen.isEmpty && chosen.allSatisfy(\.isConnectorPart)
        // 还没复制过的那几个。混着选时只复制它们，全都复制过了按钮才换成「取消复制」
        let uncopied = Set(chosen.filter { $0.copyCount == 1 }.map(\.id))
        // 选中的几个全在同一个自定义分组里，才算「现在是这一组」
        let groupName: String? = {
            guard case .custom(let name)? = chosen.first?.group,
                  chosen.allSatisfy({ $0.group == .custom(name) }) else { return nil }
            return name
        }()
        return HStack(spacing: Theme.Spacing.sm) {
            Button {
                remember()
                var updated = parts
                for index in updated.indices where selection.contains(updated[index].id) {
                    updated[index].setGroup(allConnectors ? .regular : .connector)
                }
                parts = updated
                selectionHandled = true
                onPersist()
            } label: {
                Label("插件", systemImage: allConnectors ? "checkmark" : "puzzlepiece.extension")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(allConnectors ? Theme.ColorToken.Morandi.mauve : nil)

            PartGroupMenu(names: BoardPartsGroup.customNames(in: parts), current: groupName,
                          canClear: !BoardPartsGroup.customNames(in: chosen).isEmpty) { group in
                remember()
                var updated = parts
                for index in updated.indices where selection.contains(updated[index].id) {
                    updated[index].setGroup(group)
                }
                parts = updated
                selectionHandled = true
                onPersist()
            } label: {
                Label(groupName ?? String(localized: "分组"),
                      systemImage: groupName == nil ? "tag" : "checkmark")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(groupName == nil ? nil : Theme.ColorToken.Morandi.mauve)

            if let onEditCopies {
                Button {
                    // 复制会连板上的摆放一起改，这一屏的撤销改不回板子，所以清掉撤销记录。要撤用「取消复制」
                    history = []
                    if uncopied.isEmpty {
                        onEditCopies(justCopied.isEmpty ? selection : justCopied, .remove)
                        justCopied = []
                    } else {
                        onEditCopies(uncopied, .addMirrored)
                        justCopied = uncopied
                    }
                    selectionHandled = true
                } label: {
                    let undoes = uncopied.isEmpty && !chosen.isEmpty
                    Label(undoes ? "取消复制" : "镜像复制",
                          systemImage: undoes ? "xmark" : "plus.square.on.square")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .font(.footnote)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        // 只框出了几格、还不是零件的时候
        .disabled(chosen.isEmpty)
    }

    private func byteText(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    // MARK: - 编辑

    private func toggle(_ id: UUID) {
        if selection.contains(id) {
            selection.remove(id)
            return
        }
        if gridsReady {
            if selectionHandled { clearSelection() }
            // 框住的格子只跟挨得近的零件合。看过一处「待检查」没处理、又去点别处的零件时，那一处不能跟着并进来
            if let current = boxed, let shape = parts.first(where: { $0.id == id }).flatMap(shape(of:)),
               shape.zone?.id != current.zone.id || !PartsCellEdit.isNear(Set(shape.cells), current.cells) {
                boxed = nil
            }
        }
        selectionHandled = false
        selection.insert(id)
    }

    private func clearSelection() {
        selection.removeAll()
        boxed = nil
    }

    private func deleteSelected() {
        remember()
        for part in parts where selection.contains(part.id) {
            guard let shape = shape(of: part), let zone = shape.zone else { continue }
            surveys.wrappedValue[zone.id]?.removed.formUnion(shape.cells)
        }
        parts.removeAll { selection.contains($0.id) }
        clearSelection()
    }

    // MARK: - 按格子改（分区对齐模式）

    /// 改之前记一份。框歪了、划错了都很常见，得能一步步退回去
    private func remember() {
        guard gridsReady else { return }
        history.append(parts)
        if history.count > 30 { history.removeFirst() }
    }

    private func undo() {
        guard let last = history.popLast() else { return }
        // 撤的是别的图纸上的改动就翻过去，不然屏幕上什么都没变
        let changed = (last + parts).first { !(last.contains($0) && parts.contains($0)) }
        parts = last
        if let changed, changed.pageIndex != page { page = changed.pageIndex }
        boxed = nil
        // 分组撤掉了，这一批就还没处理过，再框是往里加
        selectionHandled = false
        selection.formIntersection(last.map(\.id))
        if tool == .cut, editing == nil { tool = .pan }
        cutMissed = false
        onPersist()
    }

    /// 从 `source` 里分出来的，或者新补的零件。分组、要拼几份跟着原来的：一块插件分成两块，两块都还是插件
    private func newPart(from source: BeadPart?) -> BeadPart {
        var part = BeadPart(rowBand: 0, bounds: .zero, copies: source?.copies, page: page == 0 ? nil : page)
        part.mirrorsCopy = source?.mirrorsCopy
        part.originalMirrored = source?.originalMirrored
        part.setGroup(source?.group ?? .regular)
        return part
    }

    /// 这些格子是从哪个零件上分出来的。每个区各自编号，得按同一张网格数了再比
    private func source(of merged: PartsCellEdit.Combined, on grid: PartsGridCalibration) -> BeadPart? {
        parts.first {
            $0.pageIndex == page && PartsCellEdit.cells(of: $0, on: grid, numberedOn: merged.grid)?.isDisjoint(with: merged.cells) == false
        }
    }

    /// 几块合成一个零件时沿用哪一块的名字、分组、要拼几份：最大的那块。小的多半是认碎了掉下来的
    private func largest(_ ids: Set<UUID>) -> BeadPart? {
        parts.filter { ids.contains($0.id) }.max { (shape(of: $0)?.count ?? 0) < (shape(of: $1)?.count ?? 0) }
    }

    /// 让零件正好占住这几格
    /// - Parameter place: 新零件压在哪张网格上
    /// - Parameter open: 其中还不知道有没有豆子的
    private func reshape(_ part: BeadPart, to cells: Set<SheetCell>, in zone: PartsGridBlock, place: PartsGridCalibration? = nil,
                         open: Set<SheetCell> = []) {
        guard let grid = zone.calibration else { return }
        let isNew = !parts.contains { $0.id == part.id }
        let next = PartsCellEdit.assign(cells, to: part, in: parts, on: grid, place: place, open: open, judge: judge)
        parts = isNew ? Self.ordered(next, inserting: [part.id]) : next
        surveys.wrappedValue[zone.id]?.removed.subtract(cells)
    }

    private func updatePlan() {
        plan = nil
        let chosen = parts.filter { selection.contains($0.id) }
        guard boxed != nil || chosen.count > 1,
              let zone = boxed?.zone ?? chosen.first.flatMap({ shape(of: $0)?.zone }), let grid = zone.calibration,
              chosen.allSatisfy({ $0.pageIndex == page && shape(of: $0)?.zone?.id == zone.id }) else { return }
        let merged = PartsCellEdit.combined(selection, boxed: boxed?.cells ?? [], in: parts.filter { $0.pageIndex == page },
                                            on: grid, sheet: surveys.wrappedValue[zone.id])
        // 就选了一个，框里也没有漏认的格子，没什么可合的
        guard !merged.cells.isEmpty, chosen.count > 1 || !merged.added.isEmpty else { return }
        plan = Plan(zone: zone, merged: merged, added: Path { path in
            for cell in merged.added { path.addRect(merged.grid.rect(from: cell, to: cell)) }
        })
    }

    /// 选中的零件、框住的格子合成一个零件
    private func combine() {
        remember()
        guard let plan, let grid = plan.zone.calibration else {
            mergeSelected()
            return
        }
        let target = largest(selection) ?? newPart(from: source(of: plan.merged, on: grid))
        reshape(target, to: plan.merged.cells, in: plan.zone, place: plan.merged.grid, open: plan.merged.open)
        selection = [target.id]
        boxed = nil
        // 这一块合好了，再框就是下一块
        selectionHandled = true
        onPersist()
    }

    /// 正在拆分、编辑格子的那个零件
    private var editing: BeadPart? {
        selection.count == 1 ? parts.first { selection.contains($0.id) } : nil
    }

    private func beginCutting() {
        guard let part = editing else { return }
        boxed = nil
        cutMissed = false
        tool = .cut
        focus(on: part.bounds, in: canvasSize)
    }

    /// 整张图上点哪格改哪格，不用一个零件一个零件地进出。选了一个零件就先对准它，补的格子都归它
    private func beginPainting() {
        let part = editing.flatMap { $0.pageIndex == page && shape(of: $0)?.zone != nil ? $0 : nil }
        clearSelection()
        wholes = [:]
        tool = .paint
        if let part {
            selection = [part.id]
            focus(on: part.bounds, in: canvasSize)
        }
    }

    private func endEditing() {
        if tool == .paint { separateErased() }
        tool = .pan
        stroke = []
        painted = []
        focusRect = nil
        // 刚才多半放大到了某几格，回来要看得到整个零件
        if let part = editing { focus(on: part.bounds, in: canvasSize) }
        onPersist()
    }

    /// 擦掉中间连着的格子，两边就是两个零件了，不用再去点一次「拆分」。
    /// 开始编辑时就是断开的，整个都不动，多半是用户自己合并的，要分开就用「拆分」。
    /// 新补上的格子没挨着零件也不拆：用户说了是这个零件的。漏擦的一两格也留在原来的零件里。
    private func separateErased() {
        for (id, whole) in wholes { parts.first { $0.id == id }.map { separate($0, whole: whole) } }
        wholes = [:]
    }

    /// - Parameter whole: 擦之前的样子，那时就不是连成一块的是空的
    private func separate(_ part: BeadPart, whole: Set<SheetCell>) {
        guard let shape = shape(of: part), let zone = shape.zone else { return }
        let pieces = PartsCellEdit.pieces(of: Set(shape.cells)).filter { $0.count > 2 && !$0.isDisjoint(with: whole) }
        guard pieces.count > 1 else { return }
        remember()
        for piece in pieces.dropFirst() { reshape(newPart(from: part), to: piece, in: zone, place: shape.grid) }
    }

    private var cellEditBar: some View {
        VStack(spacing: Theme.Spacing.md) {
            Group {
                if tool == .paint {
                    Text("划过空白格将其加入零件，划过零件的格子将其移除。\n双指缩放和移动图片。")
                        .foregroundStyle(Theme.ColorToken.Text.secondary)
                } else if cutMissed {
                    Text("未能将零件分开。请从零件的一侧划到另一侧。\n双指缩放和移动图片。")
                        .foregroundStyle(Theme.ColorToken.Status.warning)
                } else {
                    Text("沿分界处划一条线，将零件分开。\n双指缩放和移动图片。")
                        .foregroundStyle(Theme.ColorToken.Text.secondary)
                }
            }
            .font(.footnote)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            if tool == .paint {
                Button(action: endEditing) { Text("完成").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
            } else {
                Button(action: endEditing) { Text("取消").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            }
        }
    }

    /// 正在改的零件那一圈的格线，和这一笔划过的地方
    private func cellEditOverlay(_ transform: PartsCanvasTransform) -> some View {
        Canvas { context, size in
            if tool == .paint {
                drawGrids(in: context, size: size, transform: transform)
            } else if stroke.count > 1 {
                context.stroke(Path { $0.addLines(stroke) }, with: .color(.red),
                               style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
        }
    }

    /// 屏幕上看得到的零件铺上颜色，连同外面一圈画上格线，再画这一笔划过的地方。格子太小时不画线，只会糊成一片
    private func drawGrids(in context: GraphicsContext, size: CGSize, transform: PartsCanvasTransform) {
        var lines = Path(), owned = Path()
        for part in parts where part.pageIndex == page {
            guard let shape = shape(of: part), let grid = shape.grid else { continue }
            let area = part.bounds.insetBy(dx: -2 * grid.cellWidth, dy: -2 * grid.cellHeight)
            guard transform.screenRect(area).intersects(CGRect(origin: .zero, size: size)) else { continue }
            owned.addPath(shape.fill)
            guard cellWidth(grid, transform) >= 6 else { continue }
            for x in stride(from: area.minX, through: area.maxX + grid.cellWidth / 2, by: grid.cellWidth) {
                lines.addLines([CGPoint(x: x, y: area.minY), CGPoint(x: x, y: area.maxY)])
            }
            for y in stride(from: area.minY, through: area.maxY + grid.cellHeight / 2, by: grid.cellHeight) {
                lines.addLines([CGPoint(x: area.minX, y: y), CGPoint(x: area.maxX, y: y)])
            }
        }
        // 归了零件的都铺上颜色，没铺到的就是漏的，多铺的就是多认的，扫一眼就能找到。只描边的话，漏一两格看不出来
        context.fill(owned.applying(transform.affine), with: .color(.orange.opacity(0.45)))
        context.stroke(lines.applying(transform.affine), with: .color(.cyan.opacity(0.5)), lineWidth: 0.5)
        guard let grid = strokeGrid?.grid else { return }
        let touched = Path { path in
            for cell in painted { path.addRect(grid.rect(from: cell, to: cell)) }
        }
        context.fill(touched.applying(transform.affine), with: .color(erasing ? .white.opacity(0.7) : .orange.opacity(0.7)))
    }

    private func cellWidth(_ grid: PartsGridCalibration, _ transform: PartsCanvasTransform) -> CGFloat {
        transform.screenRect(CGRect(x: 0, y: 0, width: grid.cellWidth, height: grid.cellHeight)).width
    }

    /// 单指划，双指缩放。不用外面那套 SwiftUI 手势：捏合时先落下的那根手指会先划出一笔，
    /// 这一层会把它作废（见 `CanvasTouchLayer`）。
    private func cellEditTouches(in size: CGSize, transform: PartsCanvasTransform) -> some View {
        CanvasTouchLayer(
            onOneFingerBegan: { strokeBegan(at: $0, transform: transform) },
            onOneFingerChanged: { strokeMoved(by: $0, transform: transform) },
            onOneFingerEnded: { strokeEnded(transform: transform) },
            onOneFingerCancel: {
                stroke = []
                painted = []
            },
            onTwoFingerBegan: { pinchBegan(at: $0, in: size) },
            onTwoFingerChanged: { pinchChanged(to: $0, scale: $1, in: size) },
            onTwoFingerEnded: { pinchEnded() },
            onTap: tool == .paint ? {
                strokeBegan(at: $0, transform: transform)
                strokeEnded(transform: transform)
            } : nil
        )
    }

    private func strokeBegan(at point: CGPoint, transform: PartsCanvasTransform) {
        stroke = [point]
        cutMissed = false
        if tool == .paint { paintBegan(at: transform.normalized(point), transform: transform) }
    }

    private func strokeMoved(by offset: CGSize, transform: PartsCanvasTransform) {
        guard let start = stroke.first, let last = stroke.last else { return }
        let point = CGPoint(x: start.x + offset.width, y: start.y + offset.height)
        stroke.append(point)
        guard tool == .paint, let grid = strokeGrid?.grid else { return }
        // 手指快的时候两次回调隔着好几格，中间的也要算
        let steps = max(1, Int(hypot(point.x - last.x, point.y - last.y) / 4))
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            painted.insert(grid.cell(at: transform.normalized(CGPoint(x: last.x + (point.x - last.x) * t,
                                                                      y: last.y + (point.y - last.y) * t))))
        }
    }

    private func strokeEnded(transform: PartsCanvasTransform) {
        let line = stroke.map(transform.normalized), touched = painted
        stroke = []
        painted = []
        if tool == .paint {
            paintEnded(touched)
            return
        }
        guard let part = editing, let shape = shape(of: part), let zone = shape.zone, let grid = shape.grid else { return }
        let own = Set(shape.cells)
        guard let pieces = PartsCellEdit.split(own, along: line, ownGrid: grid) else {
            cutMissed = true
            return
        }
        remember()
        // 最大的那块还是原来的零件，名字和板上的摆放都留在它身上
        for piece in pieces.dropFirst() { reshape(newPart(from: part), to: piece, in: zone, place: grid) }
        endEditing()
        clearSelection()
    }

    /// 按落笔的那一格定：落在哪个零件上就是擦，落在空白处就是补。格子按那个零件自己的网格算，附近没有零件就按区的
    private func paintBegan(at point: CGPoint, transform: PartsCanvasTransform) {
        strokeGrid = nil
        let near = parts.filter { $0.pageIndex == page }.compactMap { part -> (shape: PartShape, zone: PartsGridBlock, grid: PartsGridCalibration)? in
            guard let shape = shape(of: part), let zone = shape.zone, let grid = shape.grid,
                  part.bounds.insetBy(dx: -grid.cellWidth, dy: -grid.cellHeight).contains(point) else { return nil }
            return (shape, zone, grid)
        }
        let hit = near.first { $0.shape.cells.contains($0.grid.cell(at: point)) }
        let beside = near.first { !PartsCellEdit.around($0.grid.cell(at: point)).isDisjoint(with: $0.shape.cells) }
        let home = (hit ?? beside).map { ($0.zone, $0.grid) } ?? zone(at: point).flatMap { zone in
            zone.calibration.map { (zone, surveys.wrappedValue[zone.id]?.grid(at: $0.cell(at: point)) ?? $0) }
        }
        guard let home else { return }
        // 格子小得点不准：先放大到这里，不改
        guard cellWidth(home.1, transform) >= 12 else {
            let side = CGSize(width: home.1.cellWidth * 10, height: home.1.cellHeight * 10)
            focus(on: CGRect(x: point.x - side.width, y: point.y - side.height, width: side.width * 2, height: side.height * 2), in: canvasSize)
            return
        }
        strokeGrid = (home.0, home.1)
        erasing = hit != nil
        painted = [home.1.cell(at: point)]
    }

    private func paintEnded(_ touched: Set<SheetCell>) {
        guard let (zone, grid) = strokeGrid, !touched.isEmpty else { return }
        strokeGrid = nil
        let centers = touched.map(grid.center(of:)).filter(roi.contains)
        /// 这一笔碰到的格子，换成那个零件自己的编号
        func touchedCells(on own: PartsGridCalibration) -> Set<SheetCell> { Set(centers.map(own.cell(at:))) }
        let near = parts.filter { $0.pageIndex == page }.compactMap { part -> (part: BeadPart, cells: Set<SheetCell>, zone: PartsGridBlock, grid: PartsGridCalibration)? in
            guard let shape = shape(of: part), let zone = shape.zone, let own = shape.grid else { return nil }
            let reach = part.bounds.insetBy(dx: -own.cellWidth, dy: -own.cellHeight)
            return centers.contains(where: reach.contains) ? (part, Set(shape.cells), zone, own) : nil
        }
        if erasing {
            let hit = near.filter { !$0.cells.isDisjoint(with: touchedCells(on: $0.grid)) }
            guard !hit.isEmpty else { return }
            remember()
            for (part, cells, zone, own) in hit {
                let gone = touchedCells(on: own).intersection(cells)
                if wholes[part.id] == nil { wholes[part.id] = PartsCellEdit.pieces(of: cells).count == 1 ? cells : [] }
                surveys.wrappedValue[zone.id]?.removed.formUnion(gone)
                // 前面的零件可能刚改过，按 id 取现在的
                if let now = parts.first(where: { $0.id == part.id }) { reshape(now, to: cells.subtracting(gone), in: zone) }
            }
        } else {
            // 已经是别的零件的格子不动，只补空白的
            let free = Set(centers.filter { center in !near.contains { $0.cells.contains($0.grid.cell(at: center)) } }.map(grid.cell(at:)))
            guard !free.isEmpty else { return }
            /// 挨着几条边。归给挨得最多的零件，谁都不挨着就是新零件
            func contact(_ cells: Set<SheetCell>, _ own: PartsGridCalibration) -> Int {
                free.reduce(0) { $0 + PartsCellEdit.around(own.cell(at: grid.center(of: $1))).intersection(cells).count }
            }
            remember()
            if let part = editing, let own = shape(of: part), let home = own.grid, let zone = own.zone {
                reshape(part, to: Set(own.cells).union(free.map { home.cell(at: grid.center(of: $0)) }), in: zone)
            } else if let best = near.map({ (it: $0, contact: contact($0.cells, $0.grid)) }).filter({ $0.contact > 0 }).max(by: { $0.contact < $1.contact })?.it {
                reshape(best.part, to: best.cells.union(free.map { best.grid.cell(at: grid.center(of: $0)) }), in: best.zone)
            } else {
                reshape(newPart(from: nil), to: free, in: zone, place: grid)
            }
        }
        onPersist()
    }

    // MARK: - 可能认错的地方

    private func updateSpots() {
        guard gridsReady, surveyed else { return }
        let onPage = parts.filter { $0.pageIndex == page }
        var found: [Spot] = []
        for zone in zones[page] ?? [] {
            guard let sheet = surveys.wrappedValue[zone.id] else { continue }
            for cells in PartsCellEdit.missedSpots(in: sheet, within: zone.rect, parts: onPage) {
                let grid = sheet.grid(for: cells), rects = cells.map { grid.rect(from: $0, to: $0) }
                found.append(Spot(rect: rects.dropFirst().reduce(rects[0]) { $0.union($1) }, boxed: Boxed(zone: zone, cells: cells)))
            }
        }
        // 不超过四颗的零件很少见，多半是没连上的碎块，或者水印、插图的边。插件本来就可能这么小。
        // 分过组的照样列：框一大片来分组时，夹在里面的碎块用户多半没看到
        for part in onPage where part.handShaped != true && part.customName == nil && part.group != .connector {
            if let count = shape(of: part)?.count, count <= 4 { found.append(Spot(rect: part.bounds, partId: part.id)) }
        }
        spots = found.filter { !checkedSpots.contains($0.rect) }
    }

    /// 放大到下一处，把它选中。要并进旁边的零件，再点一下那个零件就能合并
    private func showNextSpot() {
        guard let spot = spots.first else { return }
        spots.removeFirst()
        checkedSpots.append(spot.rect)
        clearSelection()
        selectionHandled = false
        if let id = spot.partId {
            selection = [id]
            lastTappedOnImage = id
        }
        boxed = spot.boxed
        let cell = zones[page]?.lazy.compactMap(\.calibration).first
        focus(on: spot.rect.insetBy(dx: -(cell?.cellWidth ?? 0) * 12, dy: -(cell?.cellHeight ?? 0) * 12), in: canvasSize)
    }

    // MARK: - 按框改

    /// 合并 = 取所有选中框的外接矩形，其余属性沿用最靠前的那个。
    /// 用于算法把一个零件切成了两半（描边断了、或者中间镂空太大）的情况。
    private func mergeSelected() {
        let chosen = parts.filter { selection.contains($0.id) }
        // 不同图纸上的两块合不成一块：坐标都不是同一张图的
        guard chosen.count >= 2, Set(chosen.map(\.pageIndex)).count == 1 else { return }
        let union = chosen.dropFirst().reduce(chosen[0].bounds) { $0.union($1.bounds) }
        var merged = chosen[0]
        merged.bounds = union
        // 合并后网格信息全部作废（框变了，行列数和格子内容都得重算）。
        // **「已对齐」这个标记必须跟着一起清**：它是沿用 chosen[0] 来的，而合并出来的是
        // 一个全新的框，从来没人对过。留着的话「量格子」那屏会把它当成用户确认过的锁住，
        // 自动对齐一律绕开 —— 它就永远停在 0×0 格，而屏幕上还打着一个绿勾。
        merged.gridRect = nil
        merged.rows = 0
        merged.cols = 0
        merged.cells = []
        merged.beadMask = nil
        merged.space = nil
        merged.gridConfirmed = nil
        // `isConnector`、`boardGroup` 刻意不清：它说的是「这块零件是干什么用的」，不是网格的一个状态
        // —— 两块插件合成一块还是插件。混着选的沿用第一块，用户在「量格子」那屏一眼
        // 就看得见，也改得掉。

        var remaining = parts.filter { !selection.contains($0.id) }
        remaining.append(merged)
        parts = Self.ordered(remaining, inserting: [merged.id])
        selection = [merged.id]
        selectionHandled = false
    }

    /// 在图上拖一个框 = 补一个算法漏掉的零件。
    ///
    /// 分区对齐模式里框落在哪个区，就按哪个区的格子定，不走下面说的这一套。
    ///
    /// **用户拖个大概就行：框先按拖出来的样子进清单，再在框里跑一次连通域收到零件边上。**
    /// 手指划出来的框总比零件大一圈，留着它，「量格子」那步这个零件就多出一圈空格子，
    /// 排到拼豆板上也白占地方。收完不对，选中拖把手改就是了（见 `PartEditHandles`）——
    /// 自动收紧和手动微调是接力，不是二选一。
    ///
    /// **框里什么都没找到就保持用户画的那个框**：算法认不出的零件正是用户要自己框的，
    /// 这时候不能因为「没找到」就把框改掉或者丢掉。
    ///
    /// 两个角点（整张图纸的归一化坐标）→ 一个新零件。夹在零件区里：
    /// 框外面本来就不该有零件，手指滑出去也不算数。
    private func addPart(from a: CGPoint, to b: CGPoint) {
        let inImage = CGRect(corner: a, to: b).intersection(roi)
        // 这里只挡退化矩形；「是不是误触」由调用方按屏幕位移判断。
        guard inImage.width > 0, inImage.height > 0 else { return }

        // 落在哪个区里，就按那个区的格子定，不用再对，也不走下面那一套。框住大半的零件一起并进来：
        // 认碎了的零件，用户会照着整个零件重新框一遍
        if let zone = zone(at: CGPoint(x: inImage.midX, y: inImage.midY)), let grid = zone.calibration {
            let onPage = parts.filter { $0.pageIndex == page }, inside = cells(in: inImage, of: zone)
            let covered = PartsCellEdit.covered(by: inside, in: onPage, on: grid)
            let box = PartsCellEdit.framed(inside, covering: covered, in: onPage, on: grid)
            let merged = PartsCellEdit.combined(covered, boxed: box, in: onPage, on: grid, sheet: surveys.wrappedValue[zone.id], drawn: true)
            let target = largest(covered) ?? newPart(from: source(of: merged, on: grid))
            remember()
            reshape(target, to: merged.cells, in: zone, place: merged.grid, open: merged.open)
            selection = [target.id]
            selectionHandled = true
            lastTappedOnImage = target.id
            tool = .pan
            onPersist()
            return
        }

        guard let work else { return }
        remember()
        // `rowBand` 只是存档里的字段，清单顺序不读它（见 `ordered`），随便给一个
        let newPart = BeadPart(rowBand: 0, bounds: inImage, page: page == 0 ? nil : page)
        insertSorted(newPart)
        // 画完**选中它**，边把手立刻出现。手指拖出来的框很少一次到位，
        // 下一步几乎总是微调这一个；早先画完不选中，是因为那时选中只能删除 / 合并，
        // 用不上还挡着看。现在要取消，点一下框内或底部的「取消选择」。
        selection = [newPart.id]
        selectionHandled = false
        lastTappedOnImage = newPart.id
        // **画完一个就退出补零件状态。**
        //
        // 上一版是「画完不退出，接着画下一个」——那是在电脑上想出来的。真在手机上补零件，
        // 得先放大才框得住小零件，而放大之后下一个零件多半不在屏幕里，非得先挪图不可；
        // 可补零件状态下单指拖是画框，图根本挪不动。于是「不退出」反而把人锁死在原地。
        // 现在画完立刻交还单指（=挪图），要补下一个再点一次按钮，多一次点击换回自由移动。
        tool = .pan

        // 后台把框收紧到零件的实际边界
        let id = newPart.id
        let drawn = inImage
        Task.detached(priority: .userInitiated) {
            var options = PartsDetectionOptions()
            options.minAreaRatio = 0.01        // 相对这个小框
            options.maxWorkingPixels = 250_000
            // 小框里大半是零件自己：底色估不出位置差别，也不用找核心拆水印
            options.localBackground = false
            options.coreRadius = 0
            // 检测范围就是用户画的那个框，取里面**面积最大**的那块连通域。
            // 下面这两句跟 6560da1（#65 引入时）一字不差；再往下的两道守卫是 #118 加了
            // 把手之后才需要的，那时候还没有「用户抢先改过框」这回事。
            //
            // 这段的来历值得写下来，不然还会有人再改一遍：
            //   · #118 把它整段删掉了 —— 当时的理解是「用户画多大就是多大」，错的；
            //     用户要的是系统先帮着画准，画不准再拖把手调。
            //   · #122 把它放回来，但顺手换成了「往外放一圈再检测 + 取所有块的并集」，
            //     想挡住两种翻车：框贴得太紧时零件本体被 PartsDetector.isFrameLine 丢掉
            //     （它扔掉宽或高占检测范围 95% 以上的连通域，框画得越准越容易中招，
            //     框会塌成零件内部的一小块 —— 这个在 48 个零件的图纸上复现过，不是纸上谈兵），
            //     以及零件描边断了被切成两块、只收到一半。
            //   · 用户的反馈是「现在几乎不识别了」：并集把框里的碎块全包进去，
            //     收出来跟他画的差不多大，等于没收。于是换回这一版。
            //
            // 取舍就是这么定的：那两种翻车少见，真碰上拖把手改一下就行；
            // 而「每次都收不动」是每次都要受的。宁可偶尔收歪。
            //
            // 比的是外接矩形面积，不是前景像素数（`DetectedPart.pixelArea`）。刻意的，
            // 跟 #65 那版保持一致 —— 换成像素数就不是同一个行为了，不是笔误。
            let found = PartsDetector.detect(in: work, roi: drawn, options: options)
            guard let biggest = found.max(by: {
                $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height
            }) else {
                // 保持用户画的框是对的，不用弹提示（屏幕上什么都没变，他不会困惑）。
                // 但要留一行：这条链路一声不响，用户报「我画的框从来不收紧」时，
                // 没有它就分不清是框里真没东西，还是工作图压根没裁出来。
                AppLogger.shared.info("PartsList", "autofit_found_nothing", metadata: [
                    "drawn": "\(drawn)"
                ])
                return
            }
            await MainActor.run {
                // 检测跑在后台，这期间用户照样能删零件、拖把手改这个框，甚至已经翻到下一屏
                // 把格子量好了。所以三道门：按 id 重新定位（下标早就不是当初那个）；
                // 框已经不是画出来的那个就不动它（用户抢先改过的比这个结果新）；
                // 已经量过格子的也不动 —— 这一步是后台悄悄发生的，不能让它把框换掉、
                // 留下一套按老框算的网格。
                guard let index = parts.firstIndex(where: { $0.id == id }),
                      sameRect(parts[index].bounds, drawn),
                      parts[index].gridRect == nil else { return }
                // 走统一入口：改框就得清掉派生的网格数据，这条规则只该有一处实现。
                applyBounds(biggest.bounds, to: id)
            }
        }
    }

    private func insertSorted(_ part: BeadPart) {
        var next = parts
        next.append(part)
        parts = Self.ordered(next, inserting: [part.id])
    }

    /// 拆开 = 只在这一个框里重跑一次检测，并且**关掉闭运算** ——
    /// 把两块粘成一块的正是那一步（它为了补描边上的缺口，会顺手桥接靠得很近的两个零件）。
    ///
    /// 框要先往外放一圈再检测：背景色是靠「区域四周一圈的众数」估的，
    /// 贴着零件边缘去取，取到的全是描边的黑色，整块就会被判成背景。
    private func splitSelected() {
        guard selection.count == 1, let id = selection.first,
              let target = parts.first(where: { $0.id == id }),
              let work = pages.work(for: target) else { return }
        let padded = target.bounds
            .insetBy(dx: -target.bounds.width * 0.12, dy: -target.bounds.height * 0.12)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        var options = PartsDetectionOptions()
        options.closingRadius = 0
        options.minAreaRatio = 0.015          // 相对这个小框，不是整张图
        options.maxWorkingPixels = 250_000
        // 不按位置估底色：上面说的「四周一圈的众数」靠的就是这一条。
        // 不找核心：25 万像素的小框里核心半径换算下来只剩 1，削不断水印笔画，开了也白开。
        // 深色底上被水印粘住的零件，整页「开始识别零件」时已经拆开了；这里只管闭运算桥接的那种。
        options.localBackground = false
        options.coreRadius = 0
        options.outlines = false
        splitting = true

        Task.detached(priority: .userInitiated) {
            let sub = PartsDetector.detect(in: work, roi: padded, options: options)
            // 放大过的框会把邻居蹭进来，只保留主体落在原框里的
            let mine = sub.filter { candidate in
                let overlap = candidate.bounds.intersection(target.bounds)
                guard !overlap.isNull else { return false }
                let overlapArea = overlap.width * overlap.height
                let own = candidate.bounds.width * candidate.bounds.height
                return own > 0 && overlapArea > own * 0.5
            }
            await MainActor.run {
                splitting = false
                guard mine.count >= 2 else {
                    splitFailed = true
                    return
                }
                // 检测跑在后台，这期间用户照样能删零件、合并、点别的框，
                // 下标早就不是当初那个了 —— 必须按 id 重新定位。
                guard let index = parts.firstIndex(where: { $0.id == id }) else { return }
                // 插件标记和分组跟着拆出来的每一块走（同合并那条）：一块插件拆成两块，
                // 两块都还是插件。不带的话用户得回「量格子」逐块重标，而他记得自己标过。
                // 要拼几份、镜像不镜像也一样，不带的话会悄悄变回一份，豆子跟着少扣。
                // 读现在这一份，不读检测之前的 `target`：等检测的时候用户可能刚换了组。
                let current = parts[index]
                let replacements = mine.map {
                    var piece = BeadPart(rowBand: current.rowBand, bounds: $0.bounds,
                                         copies: current.copies, page: current.page)
                    piece.mirrorsCopy = current.mirrorsCopy
                    piece.setGroup(current.group)
                    return piece
                }
                remember()
                var next = parts
                next.remove(at: index)
                next.append(contentsOf: replacements)
                parts = Self.ordered(next, inserting: Set(replacements.map(\.id)))
                // 拆完不选中拆出来的那几个（跟 addPart 相反，那边选中是为了接着微调）：拆开是为了「这两块本来就是两个」，
                // 不是为了接着对它们动手，而多选着好几个反而挡住了看拆得对不对。
                selection.removeAll()
                lastTappedOnImage = replacements.first?.id
            }
        }
    }

    /// 图上要替换显示的那个框：正在拖的预览，或者松手后等确认的新框。
    private var shownOverride: PendingBoundsChange? {
        if let pendingBounds { return pendingBounds }
        guard let boxPreview, selection.count == 1, let id = selection.first else { return nil }
        return PendingBoundsChange(partId: id, bounds: boxPreview)
    }

    /// 跟别的框重叠太多的那些框（判定见 `PartsBoxOverlap`）。
    /// 按图上正在显示的框算（含拖动中的预览、等确认的新框），
    /// 用户把框挪开的过程中红色就跟着消失，不用等松手。只在同一张图纸内比较。
    private var overlappingPartIDs: Set<UUID> {
        let override = shownOverride
        let shown = parts.map { part in
            (id: part.id, page: part.pageIndex, rect: override?.bounds(for: part) ?? part.bounds,
             // 按连通区切出来的零件知道哪几格是自己的，框套着框不会重复算豆子
             cut: part.beadMask != nil && shape(of: part) != nil)
        }
        var result: Set<UUID> = []
        for samePage in Dictionary(grouping: shown, by: \.page).values {
            for i in samePage.indices {
                for j in (i + 1)..<samePage.endIndex
                where !(samePage[i].cut && samePage[j].cut) && PartsBoxOverlap.overlapsTooMuch(samePage[i].rect, samePage[j].rect) {
                    result.insert(samePage[i].id)
                    result.insert(samePage[j].id)
                }
            }
        }
        return result
    }

    /// 拖完一次把手 / 框身，松手时到这里。
    ///
    /// 零件已经对好网格或核对过颜色时先问一句：框一改这些全得重来，
    /// 而用户在这一屏看不到「已对齐」的绿勾，不问的话他根本不知道自己丢了什么。
    /// 还没划过网格的零件没什么可丢的，直接改。
    private func commitBounds(_ newBounds: CGRect, to id: UUID) {
        guard let part = parts.first(where: { $0.id == id }) else { return }
        if part.hasCells || part.isGridConfirmed {
            pendingBounds = PendingBoundsChange(partId: id, bounds: newBounds)
        } else {
            remember()
            applyBounds(newBounds, to: id)
        }
    }

    /// 框一变，之前算出来的网格信息就作废（下一步「量格子」会按新框重算）——
    /// 同 mergeSelected：框都换了，行列数和格子内容不可能还对得上，「已对齐」也得跟着清。
    ///
    /// 不重排：这还是同一个零件，编号跟着跳来跳去反而认不出改的是哪个。
    /// 挪到别的行去的零件，编号还没被用上时，下次合并 / 补零件 / 拆开或者重新打开，会按新位置排进去；
    /// 用上了就一直留在原来的号上。
    private func applyBounds(_ newBounds: CGRect, to id: UUID) {
        guard let index = parts.firstIndex(where: { $0.id == id }) else { return }
        parts[index].bounds = newBounds
        parts[index].gridRect = nil
        parts[index].rows = 0
        parts[index].cols = 0
        parts[index].cells = []
        parts[index].beadMask = nil
        parts[index].space = nil
        parts[index].gridConfirmed = nil
    }

    private func beginRename() {
        guard let id = selection.first, let part = parts.first(where: { $0.id == id }) else { return }
        renameText = part.customName ?? ""
        renamingPart = part
    }

    private func commitRename() {
        guard let target = renamingPart, let index = parts.firstIndex(where: { $0.id == target.id }) else { return }
        remember()
        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        parts[index].customName = trimmed.isEmpty ? nil : trimmed
        renamingPart = nil
    }
}

// MARK: - 图上的框

private struct PendingBoundsChange: Equatable {
    let partId: UUID
    let bounds: CGRect

    /// 这个零件该按哪个框画：是它就用新框，不是就用零件自己的。
    func bounds(for part: BeadPart) -> CGRect {
        partId == part.id ? bounds : part.bounds
    }
}

private struct PartsBoxOverlay: View {
    let parts: [BeadPart]
    /// 只画这一张图纸上的零件。序号照旧按整个清单数，跟下面的缩略图对得上。
    let page: Int
    let selection: Set<UUID>
    /// 归一化坐标 → 真实屏幕点。整层不再走 scaleEffect，所以线宽、字号都是
    /// **屏幕上的实际大小**，不用再除以缩放。
    let transform: PartsCanvasTransform
    /// 这个零件先按这个框画（拖动中的预览 / 等确认的新框），零件本身还没改。
    let override: PendingBoundsChange?
    /// 跟别的框重叠太多的那些框（判定见 `PartsBoxOverlap`），描红框。
    let overlapping: Set<UUID>
    /// 分过组的零件按组描不同颜色
    let groupColors: [BoardPartsGroup: Color]
    /// 分区对齐模式能框选，一次会选中一大批
    let gridsReady: Bool
    /// 零件自己的轮廓。返回 nil 的画框
    let shape: (BeadPart) -> PartShape?

    var body: some View {
        Canvas { context, size in
            let screen = CGRect(origin: .zero, size: size).insetBy(dx: -20, dy: -20), affine = transform.affine
            for (index, part) in parts.enumerated() where part.pageIndex == page {
                let bounds = override?.bounds(for: part) ?? part.bounds
                let r = transform.screenRect(bounds)
                guard r.intersects(screen) else { continue }
                // 选中的框换个颜色，不是加粗。图纸底色是浅粉、豆子里又有大片白，
                // 原先「选中 = 白框 + 白色蒙版」在上面几乎看不出来 ——
                // 用户补完一个零件，界面上没有任何地方告诉他「刚画的是这个、它选中了」。
                // 橙色和这张图上的任何颜色都不撞，一眼就能找到。
                let selected = selection.contains(part.id)
                // 重叠太多的框描红：选中时也保持红色描边和红角标，只是照常铺橙色底，
                // 这样用户点中其中一个准备删或改时，还看得出它是标红的那对之一。
                // 缩略图那边的优先级是反过来的（选中优先），见 `PartThumbnailCell`。
                let isOverlapping = overlapping.contains(part.id)
                let stroke: Color
                if isOverlapping {
                    stroke = .red
                } else if selected {
                    stroke = .orange
                } else {
                    stroke = groupColors[part.group] ?? .cyan
                }
                let own = override?.partId == part.id ? nil : shape(part)
                if selected {
                    context.fill(own?.fill.applying(affine) ?? Path(roundedRect: r, cornerRadius: 2),
                                 with: .color(.orange.opacity(own == nil ? 0.3 : 0.45)))
                }
                context.stroke(own?.outline.applying(affine) ?? Path(roundedRect: r, cornerRadius: 2),
                               with: .color(stroke),
                               lineWidth: (selected || isOverlapping) ? 2.5 : (groupColors[part.group] == nil ? 1 : 2))

                // 序号贴在框的左上角外侧；框太靠上时贴内侧，免得跑出画面。
                //
                // 小框不画号：一张图上五十几个零件，全画出来数字会叠成一团反而谁都看不清。
                // 小零件靠「点一下高亮」认领 —— 点图上的框或点下面的缩略图，两边同时高亮。
                // 分区对齐模式一次能框选一大批，选中十个以上就不标小框了，全标出来照样叠成一团
                let bigEnough = min(r.width, r.height) >= 16
                guard bigEnough || (selected && (selection.count < 10 || !gridsReady)) else { continue }
                let badge = Text("\(index + 1)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.black)
                // 按轮廓画的贴着第一行的第一格：外框的左上角可能离零件老远，看着像是别的零件的号
                let anchorX = own.map { transform.screenRect($0.runs[0]).minX } ?? r.minX
                let badgeY = r.minY > 11 ? r.minY - 5 : r.minY + 5
                context.fill(
                    Path(ellipseIn: CGRect(x: anchorX - 6, y: badgeY - 6, width: 13, height: 13)),
                    with: .color(stroke)
                )
                context.draw(badge, at: CGPoint(x: anchorX + 0.5, y: badgeY))
            }
        }
    }
}

/// 判断两个框是不是重叠得太多。
///
/// 图纸上的零件之间不会重叠，所以两个框叠得多，基本就是出了问题：
/// 同一个零件圈了两次，或者一个框圈大了、把邻居罩了进去。
///
/// 重叠部分占**较小那个框**的 25% 以上才算。按较小的框算，是因为大框罩住小零件时，
/// 重叠部分只占大框一点点，按大框算就漏掉了。门槛不设成「碰到就算」：
/// 框的边常比零件多出半格，相邻零件的框边上蹭到一点很常见，那不是问题。
/// 25% 是对着一张 126 个零件的真实图纸定的：边上蹭到的都在 12% 以下，
/// 真有问题的那几对在 58%、92%。
private enum PartsBoxOverlap {
    static func overlapsTooMuch(_ a: CGRect, _ b: CGRect) -> Bool {
        let inter = a.intersection(b)
        guard !inter.isNull else { return false }
        let small = min(a.width * a.height, b.width * b.height)
        guard small > 0 else { return false }
        return inter.width * inter.height / small >= 0.25
    }
}

/// 四条边都差不到 1e-9 就算同一个框。不用 `==`：重新拼一个矩形时
/// `(minY + h) - minY` 常常不等于 `h`，逐位比较会把「没动」判成「改了」。
private func sameRect(_ a: CGRect, _ b: CGRect) -> Bool {
    let eps: CGFloat = 1e-9
    return abs(a.minX - b.minX) < eps && abs(a.minY - b.minY) < eps
        && abs(a.maxX - b.maxX) < eps && abs(a.maxY - b.maxY) < eps
}

// MARK: - 选中零件后的编辑把手（改大小 / 挪位置）

/// 只在「正好选中一个零件」、它又没有格子可用时出现：算法框歪了（框太大压到邻居、偏了一点），
/// 或者用户自己画的框没画准，都在这里修。
///
/// 交互刻意分两种，别互相打架：
///   · **四条边中点各一个橙色把手**：拖哪条边动哪条边，对侧固定 —— 精确改大小；
///   · **框内单指拖**：整块平移，位置对不准时挪一下。
///
/// ## 松手才提交
///
/// 拖动过程中只改 `preview`（画面上跟手的那个框），零件本身一动不动；松手时才交给
/// `onCommit`。零件的框一改，它对好的网格和核对过的颜色就作废，所以「改没改」
/// 必须在手指离开之后、按整次拖动来判断，不能每一帧都写：
///   · 手指按上把手时哪怕没挪，也会回调一次；逐帧写的话，重新拼出来的矩形跟原来
///     差最后一位浮点数，就被当成「改了」，格子悄悄清空；
///   · 两指捏合时第一根手指往往先被认成拖框，逐帧写的话数据在捏合认出来之前就已经清了，
///     之后把框放回去也补不回来。
private struct PartEditHandles: View {
    /// 零件现在的框（归一化坐标，相对整张图纸，和 BeadPart.bounds 同一套）。
    /// 拖动全程都从它算起。
    let bounds: CGRect
    /// 画面上显示的框。平时等于 `bounds`；拖动中是 `preview`，等用户确认时是待确认的框。
    let shownBounds: CGRect
    /// 零件区。改大小 / 挪位置都夹在这里面，框外本来就不该有零件。
    let roi: CGRect
    let transform: PartsCanvasTransform
    /// 画布正在两指缩放。这次拖动里只要撞上一次，整次拖动作废（见 `DragSession.cancelled`）。
    let isPinching: Bool
    @Binding var preview: CGRect?
    let onCommit: (CGRect) -> Void
    /// 在把手层上轻点一下（没拖动）。**把手不吃点按**：这一层盖住了选中的框和它四周
    /// 一圈热区，自己把点按吞掉的话，那一圈里的邻居零件就点不中了 —— 图纸上零件挨得近，
    /// 想选的下一个往往正好落在这圈里，用户看到的就是「点哪儿都没反应」。
    /// 交给上层按画布坐标去命中，点框身还是取消选中，点到邻居就选邻居。
    let onTap: (CGPoint) -> Void

    /// 框的最小边长（归一化）。只用来挡「把边拖过了对侧」；已经比它还窄的框
    /// （一颗豆宽的边条）不会因为按一下把手就被撑开，见 `resized`。
    private let minSide: CGFloat = 0.006
    /// 手指在屏幕上挪不到这么远，就当没拖，按下的那一点交回上层去命中零件。
    /// 落在框外的把手热区上才交：那一圈正是「邻居点不中」要救的地方；
    /// 落在框里的那半边算摸把手没摸准，什么都不做 —— 转发过去就成了取消选中，
    /// 用户想捏把手，手一抖，选中和把手一起没了。
    private let dragSlop: CGFloat = 4

    private enum Edge { case top, bottom, left, right }
    private enum DragKind: Equatable {
        case move
        case edge(Edge)
    }

    /// 一次拖动。同一时刻只认一个：两根手指分别按在把手和框身上时，后来的那个不理，
    /// 免得两边各从自己的起点算、互相覆盖。
    private struct DragSession {
        let kind: DragKind
        /// 这次拖动撞上过捏合。之后一律不跟手，松手也不提交。
        var cancelled = false
    }

    @State private var session: DragSession?

    var body: some View {
        let r = transform.screenRect(shownBounds)
        ZStack {
            // 框内：单指拖 = 挪动整个框；轻点 = 取消选中（沿用「点框身取消」的老行为，
            // 不然把手盖住框身后，想取消这个选中反而没地方点了）。轻点同样交给上层，
            // 由它按落点决定是取消选中还是选别的零件。
            //
            // 拖动和轻点并进同一个 DragGesture，按松手时挪了多远区分：两个手势 Simultaneous
            // 挂着的话，拖完松手会连带触发一次轻点（见 gestureCatcher 里的实测）。
            Rectangle()
                .fill(Color.white.opacity(0.001))
                .frame(width: max(r.width, 1), height: max(r.height, 1))
                // contentShape 必须在 position **之前**：position 会把视图撑满整个画布，
                // 挂在它后面的话热区也跟着铺满 —— 框外随手一拖，挪走的是框而不是图。
                .contentShape(Rectangle())
                .position(x: r.midX, y: r.midY)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in dragChanged(.move, value.translation) }
                        .onEnded { value in
                            dragEnded(.move, value.translation, at: value.startLocation)
                        }
                )
                // 放大到框盖住大半个画布时，框身不再接手势，单指拖交还给画布挪图。
                // 否则放大之后手指落在哪儿都是框，想把图挪到某条边附近去调它都做不到。
                // 这时要挪框先缩小；轻点落到手势层上，点中的还是这个框，照样取消选中。
                .allowsHitTesting(!coversMostOfCanvas(r))

            // 边把手写在框身后面，画在上层：两者重叠的地方归把手。
            edgeHandle(.top, in: r)
            edgeHandle(.bottom, in: r)
            edgeHandle(.left, in: r)
            edgeHandle(.right, in: r)
        }
    }

    private func coversMostOfCanvas(_ r: CGRect) -> Bool {
        let canvas = CGRect(origin: .zero, size: transform.size)
        let visible = r.intersection(canvas)
        guard !visible.isNull, canvas.width > 0, canvas.height > 0 else { return false }
        return visible.width * visible.height >= canvas.width * canvas.height * 0.7
    }

    private func edgeHandle(_ edge: Edge, in r: CGRect) -> some View {
        let horizontal = (edge == .top || edge == .bottom)
        let side = horizontal ? r.height : r.width
        // 热区厚 28pt，**大半压在框外**，伸进框里的那部分最多是边长的四分之一。
        // 这张图纸上大半零件在屏幕上只有三四十 pt 高，热区要是以边线为中心，
        // 上下两块一叠，框身就一点不剩，「按住框内挪位置」和「点框身取消选中」都摸不到了。
        // 框中间一半始终留给框身。
        let across: CGFloat = 28
        let inside = min(across / 2, side / 4)
        let outward = across / 2 - inside
        let along = min(44, max(24, horizontal ? r.width : r.height))
        let edgePoint: CGPoint
        let hotCenter: CGPoint
        switch edge {
        case .top:
            edgePoint = CGPoint(x: r.midX, y: r.minY)
            hotCenter = CGPoint(x: r.midX, y: r.minY - outward)
        case .bottom:
            edgePoint = CGPoint(x: r.midX, y: r.maxY)
            hotCenter = CGPoint(x: r.midX, y: r.maxY + outward)
        case .left:
            edgePoint = CGPoint(x: r.minX, y: r.midY)
            hotCenter = CGPoint(x: r.minX - outward, y: r.midY)
        case .right:
            edgePoint = CGPoint(x: r.maxX, y: r.midY)
            hotCenter = CGPoint(x: r.maxX + outward, y: r.midY)
        }
        return ZStack {
            Rectangle()
                .fill(Color.white.opacity(0.001))
                .frame(width: horizontal ? along : across,
                       height: horizontal ? across : along)
                .contentShape(Rectangle())
                .position(hotCenter)
                .gesture(
                    // 改大小只认 translation：整次拖动按「相对起点挪了多少」算，起点就是
                    // 零件现在的框，跟手指按在热区的哪一点无关。按下的位置只在判成轻点时用，
                    // 交给上层去命中零件。
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in dragChanged(.edge(edge), value.translation) }
                        .onEnded { value in
                            dragEnded(.edge(edge), value.translation, at: value.startLocation)
                        }
                )
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Color.orange)
                .frame(width: horizontal ? 26 : 9, height: horizontal ? 9 : 26)
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .stroke(Color.white, lineWidth: 1.5)
                )
                .position(edgePoint)
                .allowsHitTesting(false)
        }
    }

    private func dragChanged(_ kind: DragKind, _ translation: CGSize) {
        if session == nil { session = DragSession(kind: kind) }
        guard session?.kind == kind else { return }
        if isPinching { session?.cancelled = true }
        guard session?.cancelled == false else {
            preview = nil
            return
        }
        switch kind {
        case .move:
            preview = moved(bounds, by: transform.normalizedDelta(translation))
        case .edge(let edge):
            preview = resized(edge, from: bounds, by: transform.normalizedDelta(translation))
        }
    }

    /// - Parameter start: 手指按下的位置。两处手势都挂在 `.position` **之后**的视图上，
    ///   那个视图铺满画布，所以这个点就是画布坐标，可以直接交给上层去命中零件。
    private func dragEnded(_ kind: DragKind, _ translation: CGSize, at start: CGPoint) {
        guard let ended = session, ended.kind == kind else { return }
        let final = preview
        session = nil
        preview = nil
        guard !ended.cancelled else { return }

        let distance = hypot(translation.width, translation.height)
        if distance < dragSlop {
            if kind == .move || !transform.screenRect(bounds).contains(start) { onTap(start) }
            return
        }
        guard let final, !sameRect(final, bounds) else { return }
        onCommit(final)
    }

    /// 整体平移，夹住四边别拖出零件区。
    ///
    /// 夹的是**这次挪动的量**，不是框本身：框原来就有一点越出零件区的（拆分出来的零件
    /// 只夹在整张图里），不能一挪就先被拽回来一截。
    private func moved(_ start: CGRect, by d: CGSize) -> CGRect {
        let dx = max(min(0, roi.minX - start.minX), min(max(0, roi.maxX - start.maxX), d.width))
        let dy = max(min(0, roi.minY - start.minY), min(max(0, roi.maxY - start.maxY), d.height))
        return start.offsetBy(dx: dx, dy: dy)
    }

    /// 把某条边从零件现在的位置挪 d：只动那条边，对侧固定，夹在零件区内并保底最小边长。
    ///
    /// 两条规则都只管「往外 / 往里拖了多少」，不去纠正框原来的样子：
    ///   · 这个方向没挪（d 为 0）直接原样返回，不重新拼矩形；
    ///   · 最小边长取 `minSide` 和框原来边长里小的那个 —— 一颗豆宽的边条按一下不会被撑开；
    ///   · 零件区边界放宽到框原来的边 —— 原来就越出去一点的框，按一下不会被拽回来。
    private func resized(_ edge: Edge, from start: CGRect, by d: CGSize) -> CGRect {
        switch edge {
        case .top:
            guard d.height != 0 else { return start }
            let floor = min(roi.minY, start.minY)
            let y = min(max(start.minY + d.height, floor), start.maxY - min(minSide, start.height))
            return CGRect(x: start.minX, y: y, width: start.width, height: start.maxY - y)
        case .bottom:
            guard d.height != 0 else { return start }
            let ceil = max(roi.maxY, start.maxY)
            let y = max(min(start.maxY + d.height, ceil), start.minY + min(minSide, start.height))
            return CGRect(x: start.minX, y: start.minY, width: start.width, height: y - start.minY)
        case .left:
            guard d.width != 0 else { return start }
            let floor = min(roi.minX, start.minX)
            let x = min(max(start.minX + d.width, floor), start.maxX - min(minSide, start.width))
            return CGRect(x: x, y: start.minY, width: start.maxX - x, height: start.height)
        case .right:
            guard d.width != 0 else { return start }
            let ceil = max(roi.maxX, start.maxX)
            let x = max(min(start.maxX + d.width, ceil), start.minX + min(minSide, start.width))
            return CGRect(x: start.minX, y: start.minY, width: x - start.minX, height: start.height)
        }
    }
}

// MARK: - 缩略图格

private struct PartThumbnailCell: View {
    let title: String
    let order: Int
    /// 在哪个分组。写在缩略图上，不然取消选择之后就看不出哪些已经分过了。
    let groupName: String?
    /// 跟图上描框的颜色一致，nil = 不标颜色
    let groupColor: Color?
    /// 一共拼几份，一份的不写
    let copies: Int
    let image: UIImage?
    let isSelected: Bool
    let isOverlapping: Bool

    /// 选中时用橙色，跟图上选中框的橙色对应，上下两处同时亮起来才看得出「图上那个 = 这个」。
    /// 选中优先于重叠的红色，跟图上反过来：缩略图没有图上那层橙色底，
    /// 描边再被红色占掉就看不出选中了。
    private var borderColor: Color {
        if isSelected { return .orange }
        if isOverlapping { return .red }
        return Theme.ColorToken.Border.default
    }

    var body: some View {
        VStack(spacing: Theme.Spacing.xs) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                    .fill(Theme.ColorToken.Surface.elevated)
                    .frame(height: 78)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(height: 70)
                        .frame(maxWidth: .infinity)
                }
                Text("\(order)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.ColorToken.Text.onAccent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.ColorToken.Morandi.mauve))
                    .padding(4)
            }
            .overlay(alignment: .bottom) {
                if let groupName {
                    Text(groupName)
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                        .foregroundStyle(Theme.ColorToken.Text.primary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Theme.ColorToken.Surface.background))
                        .overlay(Capsule().stroke(groupColor ?? .clear, lineWidth: 1.5))
                        .padding(4)
                }
            }
            .overlay(alignment: .topTrailing) {
                if copies > 1 {
                    Text(verbatim: "×\(copies)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Theme.ColorToken.Text.primary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Theme.ColorToken.Surface.background))
                        .padding(4)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                    .stroke(borderColor, lineWidth: (isSelected || isOverlapping) ? 2.5 : 1)
            )

            Text(title)
                .font(.caption2)
                .foregroundStyle(Theme.ColorToken.Text.secondary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
    }
}

extension CGRect {
    /// 由拖动的起点和当前点构造矩形（两点顺序任意）
    init(corner a: CGPoint, to b: CGPoint) {
        self.init(x: Swift.min(a.x, b.x), y: Swift.min(a.y, b.y),
                  width: abs(b.x - a.x), height: abs(b.y - a.y))
    }
}

// MARK: - 裁图

enum PartsThumbnailMaker {
    /// 按零件 bbox 从整图上裁小图。四周留 6% 余量，免得描边紧贴缩略图边缘看不清。
    /// 每个零件从它自己那张图纸上裁（见 `BeadPart.page`）。
    static func make(for parts: [BeadPart], from pages: PartsPages) -> [UUID: UIImage] {
        var result: [UUID: UIImage] = [:]
        for part in parts {
            guard let work = pages.work(for: part) else { continue }
            let padded = part.bounds.insetBy(dx: -part.bounds.width * 0.06,
                                             dy: -part.bounds.height * 0.06)
            if let cropped = crop(work, normalized: padded) {
                result[part.id] = cropped
            }
        }
        return result
    }

    /// `rect` 是**相对整张图纸**的归一化矩形，由工作图自己翻译到它手里那块图上。
    static func crop(_ work: PartsWorkImage, normalized rect: CGRect) -> UIImage? {
        cropExact(work, normalized: rect)?.image
    }

    /// 同 `crop`，另外把**真正裁到的那一块**（同样是相对整张图纸的归一化矩形）一起交回来。
    ///
    /// 为什么要这个：裁的时候会把像素矩形取整（`.integral`，向外扩到整像素），
    /// 所以裁出来的图往往比要的那块**大一点点**，每边最多一个源像素。谁只是拿它当缩略图
    /// 谁就不用管；而「擦掉 / 补上」那一屏要把这张图铺回格子上跟格线对齐，
    /// 按要的那块铺就会整体拉伸一点点，格线跟豆子对不上 —— 而用户只会以为网格没量准。
    static func cropExact(_ work: PartsWorkImage, normalized rect: CGRect) -> (image: UIImage, rect: CGRect)? {
        guard let cg = work.image.cgImage, cg.width > 0, cg.height > 0 else { return nil }
        let local = work.localRect(rect)
        let pixels = CGRect(
            x: local.minX * CGFloat(cg.width),
            y: local.minY * CGFloat(cg.height),
            width: local.width * CGFloat(cg.width),
            height: local.height * CGFloat(cg.height)
        ).intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height)).integral
        guard pixels.width >= 1, pixels.height >= 1,
              let cropped = cg.cropping(to: pixels) else { return nil }
        let image = UIImage(cgImage: cropped, scale: work.image.scale,
                            orientation: work.image.imageOrientation)
        let exact = CGRect(x: pixels.minX / CGFloat(cg.width),
                           y: pixels.minY / CGFloat(cg.height),
                           width: pixels.width / CGFloat(cg.width),
                           height: pixels.height / CGFloat(cg.height))
        return (image, work.wholeRect(exact))
    }

    private static func crop(
        _ cg: CGImage,
        normalized rect: CGRect,
        scale: CGFloat,
        orientation: UIImage.Orientation
    ) -> UIImage? {
        let pixels = CGRect(
            x: rect.minX * CGFloat(cg.width),
            y: rect.minY * CGFloat(cg.height),
            width: rect.width * CGFloat(cg.width),
            height: rect.height * CGFloat(cg.height)
        ).intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height)).integral
        guard pixels.width >= 1, pixels.height >= 1,
              let cropped = cg.cropping(to: pixels) else { return nil }
        return UIImage(cgImage: cropped, scale: scale, orientation: orientation)
    }
}
