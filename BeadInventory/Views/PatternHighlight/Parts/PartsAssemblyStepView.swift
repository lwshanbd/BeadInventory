//
//  PartsAssemblyStepView.swift
//  BeadInventory
//
//  多零件模式 · 组装（最后一屏；整条流程的屏序见 PartsSheetFlowView 的头注释）
//
//  几块板拼好、烫好了，桌上摊着这几块板，零件还嵌在板上。这时候用户是照着图纸粘：
//  图纸上看到「下一块该粘这个」，然后要去几块板上把它找出来。
//
//  零件一上板就跟图纸长得不一样了（可能转过、翻过，挨着一堆别的零件），
//  几十个零件里靠形状认，认错一块就粘错一块。所以这一屏只回答一个问题：
//  **图纸上这一块，现在在哪块板的哪个位置。**
//
//  点图纸上的零件 → 下面画出它所在的那块板，它自己亮着，同板别的零件压成灰当参照。
//  一个零件拼了两份、分在两块板上，就画两块。
//
//  粘好的勾掉，图纸上那块跟着蒙白打勾。几十个零件要粘好几个晚上，
//  下次进来得一眼看出还剩哪些（存在 `BeadPartsSheet.assembledPartIds`）。
//
//  零件之间怎么拼到一起，图纸上看不出来，得看画手另发的组装图。用户可以传一张，
//  摆在图纸旁边对照（`AssemblyReferencePane`）。
//

import SwiftUI
import PhotosUI

struct PartsAssemblyStepView: View {
    /// 只读：组装这一步不改零件本身
    let parts: [BeadPart]
    let pages: PartsPages
    let boards: [PartsBoard]
    @Binding var assembled: Set<UUID>
    let colorSystem: ColorSystem
    let projectId: UUID
    /// 勾一下就存。粘了一晚上，切出去回个消息被系统杀掉，勾过的不能丢。
    let onPersist: () -> Void
    let onFinish: () -> Void
    /// 这个项目已经点过「拼完了」。这时主按钮换成「移回正在拼」：在哪儿标的就在哪儿撤回。
    var isFinished = false
    var onUnfinish: () -> Void = {}
    /// 按了「拼完了」，等用户确认
    @State private var confirmFinish = false

    @EnvironmentObject var inventoryManager: InventoryManager

    @State private var page = 0
    @State private var selection: UUID?
    /// 这一张图纸上有零件的那一块，裁出来摆着。整张图上下往往还有色号表和成品图，
    /// 那些组装时用不上，留着只会把零件挤小。
    @State private var pageImage: UIImage?
    /// `pageImage` 实际对应整张图纸的哪一块（归一化）
    @State private var pageImageRegion: CGRect = .zero
    @State private var colorCache: [String: Color] = [:]
    /// 板子缩略图左右翻过来画。默认翻：烫完揭下来，拿在手上粘的是贴着板子那一面，
    /// 跟板上看到的正好左右相反。跟着人走不跟着图纸，同一个人的习惯不会换。
    @AppStorage("assemblyBoardMirrored") private var mirrored = true

    /// 组装图。文件在 `PatternSourceStore`，这里是缩到能放心上屏的那一份。
    @State private var reference: UIImage?
    /// 查过本机有没有组装图了。没查完不摆「添加」，免得有图的项目进来先闪一下
    @State private var referenceChecked = false
    @AppStorage("assemblyReferenceVisible") private var referenceVisible = true
    @State private var referencePickerShown = false
    @State private var referenceItem: PhotosPickerItem?
    @State private var referenceLoading = false
    @State private var confirmDeleteReference = false
    @State private var referenceError: ReferenceError?
    @State private var showsSpace = false

    private enum ReferenceError: Error, Identifiable {
        case unreadable, saveFailed, deleteFailed
        var id: Self { self }
        var message: LocalizedStringKey {
            switch self {
            case .unreadable: return "无法读取此图，请更换一张。"
            case .saveFailed: return "组装图保存失败，请检查设备存储空间后重试。"
            case .deleteFailed: return "组装图删除失败，请稍后重试。"
            }
        }
    }

    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var lastPan: CGSize = .zero
    @State private var pinchContentAnchor: CGPoint?
    @State private var pinchScreenPoint: CGPoint = .zero

    var body: some View {
        VStack(spacing: 0) {
            if pageCount > 1 {
                PartsPagePicker(count: pageCount, selection: $page)
            }
            if pages[page] == nil {
                Text("本机没有这张图纸的原图")
                    .font(.footnote)
                    .foregroundColor(Theme.ColorToken.Text.secondary)
                    .padding(.vertical, Theme.Spacing.xs)
            }
            workArea
            Divider()
            bottomCard
        }
        .photosPicker(isPresented: $referencePickerShown, selection: $referenceItem,
                      matching: .images, preferredItemEncoding: .current)
        .onChange(of: referenceItem) { _, item in
            guard let item else { return }
            referenceItem = nil
            Task { await saveReference(item) }
        }
        .alert("删除组装图？", isPresented: $confirmDeleteReference) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { deleteReference() }
        }
        .background {
            Color.clear.alert(item: $referenceError) { error in
                Alert(title: Text(error.message))
            }
        }
        .fullScreenCover(isPresented: $showsSpace) {
            PartsSpaceView(parts: parts, boards: boards, colors: colorCache)
        }
        .task { await loadReference() }
        .navigationTitle("组装")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if isFinished {
                    Button(action: onUnfinish) {
                        PatternToolbarLabel("移回正在拼", systemImage: "arrow.uturn.backward")
                    }
                } else {
                    Button { confirmFinish = true } label: {
                        PatternToolbarLabel("拼完了", systemImage: "checkmark")
                    }
                }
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
        .onChange(of: page) { _, _ in
            selection = nil
            resetZoom()
        }
        // 图纸那一栏变窄 / 变宽了，原来的平移量对不上新的大小
        .onChange(of: showsReference) { _, _ in resetZoom() }
        .task { colorCache = makeColorCache() }
        // 带上图的尺寸：再次进来时先用的是低清图，高清的稍后才换上来，换了要重裁
        .task(id: "\(page)|\(pages[page]?.image.size ?? .zero)") { await loadPageImage() }
    }

    // MARK: - 组装图

    private var showsReference: Bool { reference != nil && referenceVisible }

    /// 图纸，加上摆在旁边的组装图。
    ///
    /// 默认左右各一半。手机竖着拿、组装图又是横的时候改成上下摆：
    /// 左右摆的话一张横图只剩窄窄一条，上下摆能占满屏幕宽。
    private var workArea: some View {
        GeometryReader { geo in
            let imageSize = reference?.size ?? .zero
            let isWideImage = imageSize.width > imageSize.height * 1.2
            let stacked = geo.size.width < 600 && isWideImage
            // AnyLayout：换排法、收起组装图时图纸还是同一个 view，不会重建
            let layout = stacked ? AnyLayout(VStackLayout(spacing: 1)) : AnyLayout(HStackLayout(spacing: 1))
            layout {
                sheetCanvas
                if showsReference, let reference {
                    AssemblyReferencePane(
                        image: reference,
                        onReplace: { referencePickerShown = true },
                        onDelete: { confirmDeleteReference = true },
                        onCollapse: { referenceVisible = false }
                    )
                    .frame(width: stacked ? nil : geo.size.width / 2,
                           height: stacked ? geo.size.height / 2 : nil)
                }
            }
            .background(Theme.ColorToken.Surface.strong, ignoresSafeAreaEdges: [])
        }
        // 导航栏底下透出来的是这一层。两栏各铺各的话，导航栏会左右两个颜色
        .background(Theme.ColorToken.Surface.subtle)
    }

    /// 没摆出组装图时的入口：没传过就去选图，收起来了就再摆出来。
    /// 放在底部卡片里，不浮在图纸上：图纸铺满时会盖住角上的零件。
    @ViewBuilder
    private var referenceButton: some View {
        if referenceLoading {
            ProgressView()
        } else if referenceChecked, !showsReference {
            Button {
                if reference == nil { referencePickerShown = true } else { referenceVisible = true }
            } label: {
                Label(reference == nil ? "添加组装图" : "组装图",
                      systemImage: reference == nil ? "photo.badge.plus" : "photo")
            }
            .font(.subheadline)
            .buttonStyle(.bordered)
        }
    }

    /// 上屏用的那一份。组装图上的字和箭头很小，留够放大的余地，又不至于把几千万像素整张解开
    private nonisolated static func decodeReference(_ data: Data) -> UIImage? {
        ImageDownsampler.downsampleToUIImage(data, maxPixelSize: 4096)
    }

    private func loadReference() async {
        guard !referenceChecked else { return }
        let id = projectId
        let loaded = await Task.detached(priority: .userInitiated) { () -> (found: Bool, image: UIImage?) in
            guard let data = PatternSourceStore.assemblyData(for: id) else { return (false, nil) }
            return (true, Self.decodeReference(data))
        }.value
        guard !Task.isCancelled else { return }
        reference = loaded.image
        referenceChecked = true
        if loaded.found, loaded.image == nil { referenceError = .unreadable }
    }

    private func saveReference(_ item: PhotosPickerItem) async {
        referenceLoading = true
        defer { referenceLoading = false }
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            referenceError = .unreadable
            return
        }
        let id = projectId
        let result = await Task.detached(priority: .userInitiated) { () -> Result<UIImage, ReferenceError> in
            // 先确认打得开再存，不然会拿一张坏图盖掉原来那张
            guard let image = Self.decodeReference(data) else { return .failure(.unreadable) }
            return PatternSourceStore.saveAssembly(data, for: id) ? .success(image) : .failure(.saveFailed)
        }.value
        switch result {
        case .success(let image):
            reference = image
            referenceVisible = true
        case .failure(let error):
            referenceError = error
        }
    }

    private func deleteReference() {
        if PatternSourceStore.removeAssembly(for: projectId) {
            reference = nil
        } else {
            // 等确认弹窗收完再弹，理由同「拼完了」
            DispatchQueue.main.async { referenceError = .deleteFailed }
        }
    }

    private func resetZoom() {
        zoom = 1; lastZoom = 1
        pan = .zero; lastPan = .zero
    }

    // MARK: - 图纸

    /// 按零件算有几张，不按本机有几张图算：原图不走 iCloud，换台设备打开时后面几张可能没有图，
    /// 但那几张上的零件照样要能点、能找到在哪块板上
    private var pageCount: Int {
        max(pages.count, (parts.map(\.pageIndex).max() ?? 0) + 1)
    }

    /// 零件 id → 清单里排第几（1-based），跟零件清单、拼豆板上写的号是同一个
    private var partOrder: [UUID: Int] {
        Dictionary(uniqueKeysWithValues: parts.enumerated().map { ($1.id, $0 + 1) })
    }

    /// 这一张图纸上零件所在的那一块，四周留一点边
    private var partsRegion: CGRect {
        let onPage = parts.filter { $0.pageIndex == page }
        guard var union = onPage.first?.bounds else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        for part in onPage.dropFirst() { union = union.union(part.bounds) }
        let pad = max(union.width, union.height) * 0.03
        return union.insetBy(dx: -pad, dy: -pad)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    private func loadPageImage() async {
        let region = partsRegion
        let work = pages[page]
        let cropped = await Task.detached(priority: .userInitiated) {
            work.flatMap { PartsThumbnailMaker.cropExact($0, normalized: region) }
        }.value
        guard !Task.isCancelled else { return }
        pageImage = cropped?.image
        pageImageRegion = cropped?.rect ?? region
    }

    private var sheetCanvas: some View {
        GeometryReader { geo in
            let region = pageImageRegion.width > 0 && pageImageRegion.height > 0
                ? pageImageRegion : partsRegion
            // 没图（本机没有这张的原图）时照样画框，框也照样能点 —— 位置信息不靠图
            let display = PartsRegionStepView.aspectFitRect(
                imageSize: pageImage?.size ?? CGSize(width: region.width, height: region.height),
                in: geo.size
            )
            let transform = PartsCanvasTransform(region: region, display: display,
                                                 size: geo.size, zoom: zoom, pan: pan)
            ZStack(alignment: .topLeading) {
                if let pageImage {
                    // 按最终尺寸摆图，不用 scaleEffect（理由同零件清单那屏）
                    let box = transform.screenRect(region)
                    Image(uiImage: pageImage)
                        .resizable()
                        .interpolation(box.width >= pageImage.size.width ? .none : .high)
                        .frame(width: box.width, height: box.height)
                        .position(x: box.midX, y: box.midY)
                }
                AssemblyBoxOverlay(parts: parts, page: page, selection: selection,
                                   assembled: assembled, transform: transform)
                gestureCatcher(in: geo.size, transform: transform)
            }
            .simultaneousGesture(pinchGesture(in: geo.size))
        }
        // 图按放大后的尺寸摆，会伸出画布；`.clipped()` 只裁画面不裁点按，
        // 不加 contentShape 的话伸出去那截会盖住上面的翻页条
        .clipped()
        .contentShape(Rectangle())
        // 底色放在裁剪之后，才能伸进侧边安全区（理由同单图纸拼图那屏的画布）
        .background { Theme.ColorToken.Surface.subtle.ignoresSafeArea(.container, edges: .horizontal) }
    }

    private func gestureCatcher(in size: CGSize, transform: PartsCanvasTransform) -> some View {
        // 点选和拖动并进同一个 SimultaneousGesture，分开挂的话拖动会吃掉点按
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                SimultaneousGesture(
                    SpatialTapGesture()
                        .onEnded { value in select(atNormalized: transform.normalized(value.location)) },
                    DragGesture(minimumDistance: 4)
                        .onChanged { value in
                            pan = clampPan(CGSize(
                                width: lastPan.width + value.translation.width,
                                height: lastPan.height + value.translation.height
                            ), in: size)
                        }
                        .onEnded { _ in lastPan = pan }
                )
            )
    }

    private func pinchGesture(in size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if pinchContentAnchor == nil {
                    pinchScreenPoint = value.startLocation
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    pinchContentAnchor = CGPoint(
                        x: center.x + (value.startLocation.x - pan.width - center.x) / zoom,
                        y: center.y + (value.startLocation.y - pan.height - center.y) / zoom
                    )
                }
                guard let anchor = pinchContentAnchor else { return }
                zoom = max(1, min(8, lastZoom * value.magnification))
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                pan = clampPan(CGSize(
                    width: pinchScreenPoint.x - center.x - (anchor.x - center.x) * zoom,
                    height: pinchScreenPoint.y - center.y - (anchor.y - center.y) * zoom
                ), in: size)
            }
            .onEnded { _ in
                lastZoom = zoom
                lastPan = pan
                pinchContentAnchor = nil
            }
    }

    private func clampPan(_ offset: CGSize, in size: CGSize) -> CGSize {
        let limitX = max(0, (zoom - 1) * size.width / 2)
        let limitY = max(0, (zoom - 1) * size.height / 2)
        return CGSize(width: min(max(offset.width, -limitX), limitX),
                      height: min(max(offset.height, -limitY), limitY))
    }

    /// 点在零件上就选它（再点一次取消），点空白处取消选中
    private func select(atNormalized n: CGPoint) {
        // 框互相重叠时取面积最小的，用户点的多半是压在上面的小零件
        let hit = parts
            .filter { $0.pageIndex == page && $0.bounds.contains(n) }
            .min { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
        selection = (hit?.id == selection) ? nil : hit?.id
    }

    // MARK: - 下：在哪块板上

    @ViewBuilder
    private var bottomCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            if let id = selection, let part = parts.first(where: { $0.id == id }) {
                selectedCard(part)
            } else {
                summary
            }
        }
        .padding()
        // 高度固定：选没选零件都一样高。跟着内容变的话，一点零件上面的图纸就被压小一截，
        // 连着点几块，手指要找的那块每次都挪了位置
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .frame(height: 340)
        .background(.regularMaterial)
    }

    /// 没选零件时：还剩多少没粘
    private var summary: some View {
        let done = parts.filter { assembled.contains($0.id) }.count
        return VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack {
                Text("已组装 \(done)/\(parts.count)")
                    .font(.headline.monospacedDigit())
                Spacer()
                // 只有网站导入的图纸知道零件的立体位置
                if parts.contains(where: { $0.space != nil }) {
                    Button { showsSpace = true } label: { Label("3D 视图", systemImage: "cube") }
                        .font(.subheadline)
                        .buttonStyle(.bordered)
                }
                referenceButton
            }
            Text("点按图纸上的零件查看它在哪块板上")
                .font(.subheadline)
                .foregroundColor(Theme.ColorToken.Text.secondary)
        }
    }

    /// 这个零件分在哪几块板上：板号 + 这块板上属于它的摆放。拼了两份可能在同一块板上，也可能分开。
    private func locations(of part: BeadPart) -> [(index: Int, board: PartsBoard, placements: Set<UUID>)] {
        boards.enumerated().compactMap { index, board in
            let mine = Set(board.placements.filter { $0.partId == part.id }.map(\.id))
            return mine.isEmpty ? nil : (index, board, mine)
        }
    }

    private func selectedCard(_ part: BeadPart) -> some View {
        let order = partOrder[part.id] ?? 0
        let spots = locations(of: part)
        let isDone = assembled.contains(part.id)
        let boardText = spots.isEmpty
            ? String(localized: "未排到拼豆板上")
            : spots.map { String(localized: "板 \($0.index + 1)") }.joined(separator: "、")

        return VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack(alignment: .firstTextBaseline) {
                Text(part.displayName(order: order - 1))
                    .font(.headline)
                Text(boardText)
                    .font(.headline)
                    .foregroundColor(Theme.ColorToken.Morandi.mauve)
                Spacer()
                if !spots.isEmpty { mirrorButton }
                Button {
                    if isDone { assembled.remove(part.id) } else { assembled.insert(part.id) }
                    onPersist()
                } label: {
                    if isDone {
                        Label("标记未组装", systemImage: "arrow.uturn.backward")
                    } else {
                        Label("标记已组装", systemImage: "checkmark")
                    }
                }
                .font(.subheadline)
                .buttonStyle(.bordered)
                .tint(isDone ? nil : Theme.ColorToken.Status.success)
            }

            if spots.count == 1, let spot = spots.first {
                thumbnail(spot.board, focus: spot.placements)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if spots.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Theme.Spacing.md) {
                        ForEach(spots, id: \.index) { spot in
                            VStack(spacing: Theme.Spacing.xs) {
                                Text("板 \(spot.index + 1)")
                                    .font(.caption.weight(.medium))
                                    .foregroundColor(Theme.ColorToken.Text.secondary)
                                thumbnail(spot.board, focus: spot.placements)
                                    .frame(width: 230, height: 230)
                            }
                        }
                    }
                }
            }
        }
    }

    private func thumbnail(_ board: PartsBoard, focus: Set<UUID>) -> some View {
        AssemblyBoardThumbnail(board: board, focus: focus, parts: parts,
                               partOrder: partOrder, colorCache: colorCache, mirrored: mirrored)
            .patternWatermark()
    }

    private var mirrorButton: some View {
        Button { mirrored.toggle() } label: {
            Label("镜像", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                .font(.footnote)
        }
        .buttonStyle(.bordered)
        .tint(mirrored ? Theme.ColorToken.Morandi.mauve : nil)
    }

    private func makeColorCache() -> [String: Color] {
        var result: [String: Color] = ["#any": Theme.ColorToken.Morandi.mauve]
        for part in parts {
            for row in part.cells {
                for cell in row {
                    guard case .code(let code) = cell, result[code] == nil else { continue }
                    result[code] = inventoryManager.findColor(inCell: code, system: colorSystem)?.color
                        ?? Theme.ColorToken.Surface.strong
                }
            }
        }
        return result
    }
}

// MARK: - 图纸上的框

private struct AssemblyBoxOverlay: View {
    let parts: [BeadPart]
    let page: Int
    let selection: UUID?
    let assembled: Set<UUID>
    let transform: PartsCanvasTransform

    var body: some View {
        Canvas { context, _ in
            for (index, part) in parts.enumerated() where part.pageIndex == page {
                let r = transform.screenRect(part.bounds)
                let path = Path(roundedRect: r, cornerRadius: 2)
                let selected = selection == part.id
                let done = assembled.contains(part.id)

                if selected {
                    // 选中用橙色（同零件清单），这张图上没有哪个颜色跟它撞
                    context.fill(path, with: .color(.orange.opacity(0.3)))
                    context.stroke(path, with: .color(.orange), lineWidth: 2.5)
                } else if done {
                    // 粘好的蒙一层白：剩下没粘的在图上自己就跳出来了
                    context.fill(path, with: .color(.white.opacity(0.65)))
                    context.stroke(path, with: .color(Theme.ColorToken.Status.success), lineWidth: 1)
                } else {
                    context.stroke(path, with: .color(.cyan), lineWidth: 1)
                }

                // 号和勾太小就不画，五十几个挤在一起谁都看不清；点一下选中的那个总会画
                guard min(r.width, r.height) >= 16 || selected else { continue }
                let badgeY = r.minY > 8 ? r.minY - 5 : r.minY + 5
                let badgeColor: Color = selected ? .orange : (done ? Theme.ColorToken.Status.success : .cyan)
                context.fill(
                    Path(ellipseIn: CGRect(x: r.minX - 6, y: badgeY - 6, width: 13, height: 13)),
                    with: .color(badgeColor)
                )
                context.draw(
                    Text("\(index + 1)").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.black),
                    at: CGPoint(x: r.minX + 0.5, y: badgeY)
                )
                if done, !selected {
                    let size = min(22, min(r.width, r.height) * 0.6)
                    var mark = context.resolve(Image(systemName: "checkmark.circle.fill"))
                    mark.shading = .color(Theme.ColorToken.Status.success)
                    context.draw(mark, in: CGRect(x: r.midX - size / 2, y: r.midY - size / 2,
                                                  width: size, height: size))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 板子缩略图

/// 一整块板，只有 `focus` 那几个摆放亮着。画法跟拼豆板那屏是同一份（`BoardCanvasRenderer`），
/// 用户在这里看到的板跟他拼的时候看到的长得一样，才对得上手边那块实物。
private struct AssemblyBoardThumbnail: View {
    let board: PartsBoard
    let focus: Set<UUID>
    let parts: [BeadPart]
    let partOrder: [UUID: Int]
    let colorCache: [String: Color]
    /// 左右翻过来画，理由见 `PartsAssemblyStepView.mirrored`
    let mirrored: Bool

    var body: some View {
        let byId = Dictionary(uniqueKeysWithValues: parts.map { ($0.id, $0) })
        var footprints: [UUID: PartFootprint] = [:]
        var labels: [UUID: String] = [:]
        for placement in board.placements {
            guard let part = byId[placement.partId] else { continue }
            footprints[placement.id] = part.footprint(for: placement)
            if focus.contains(placement.id), let order = partOrder[part.id] {
                labels[placement.id] = "\(order)"
            }
        }
        let renderer = BoardCanvasRenderer(
            board: board,
            footprints: footprints,
            colorCache: colorCache,
            // 翻过来画时号要另写：跟着一起翻的话「42」会变成反字
            labels: mirrored ? [:] : labels,
            selected: focus,
            focus: focus
        )
        return Canvas { context, size in
            let layout = BoardCanvasLayout.fitting(board, in: size, padding: 4)
            guard mirrored else {
                renderer.draw(in: context, canvas: size, layout: layout)
                return
            }
            var flipped = context
            flipped.translateBy(x: size.width, y: 0)
            flipped.scaleBy(x: -1, y: 1)
            renderer.draw(in: flipped, canvas: size, layout: layout)

            let fontSize = min(max(layout.cell * 1.7, 10), 20)
            for placement in board.placements {
                guard let text = labels[placement.id], let footprint = footprints[placement.id] else { continue }
                let box = layout.boundingRect(of: footprint, col: placement.col, row: placement.row)
                let center = CGPoint(x: size.width - box.midX, y: box.midY)
                let resolved = context.resolve(
                    Text(text).font(.system(size: fontSize, weight: .bold)).foregroundStyle(Color.black)
                )
                let measured = resolved.measure(in: CGSize(width: 400, height: 400))
                let pill = CGRect(x: center.x - measured.width / 2 - fontSize * 0.28,
                                  y: center.y - measured.height / 2 - fontSize * 0.1,
                                  width: measured.width + fontSize * 0.56,
                                  height: measured.height + fontSize * 0.2)
                context.fill(Path(roundedRect: pill, cornerRadius: pill.height / 2),
                             with: .color(Theme.ColorToken.Morandi.honey))
                context.draw(resolved, at: center, anchor: .center)
            }
        }
    }
}
