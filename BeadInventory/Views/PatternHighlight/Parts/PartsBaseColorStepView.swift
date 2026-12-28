//
//  PartsBaseColorStepView.swift
//  BeadInventory
//
//  多零件模式 · 指认底色和任意色（第四屏；整条流程的屏序见 PartsSheetFlowView 的头注释）
//
//  ## 为什么这一屏必须存在
//
//  判色那一步会把每一类颜色配到图纸色号表里最近的那个色号上。问题是图上有两大片
//  **不是色号**的东西：
//
//    底色    零件外面、零件中间镂空的那一片，就是图纸的背景。每张图纸的底色都不一样
//            （这张是浅粉，别的可能是白、米、格纹）。
//    任意色  色号表里单独写了一行「任意色」的那种豆子。这张图纸上它有两千多颗。
//
//  这两样如果不先摘出去，就会被硬套到最近的色号上，而且是**混进已有的那一类里** ——
//  用户在核对页看到的是「这个色号里掺了一大堆不该有的格子」，跟真的混在一起，
//  整类改也不是、一格一格挑也不是。所以只能在判色之前就把它们指认掉。
//
//  ## 为什么不能自动认
//
//  底色还能猜（取零件区边上一圈的众数色，多数图纸猜得对，所以这一屏给了初值）。
//  任意色**猜不出来**：它在图上就是一种普通的淡紫豆子，跟别的豆子长得没有任何区别，
//  「它代表任意色」这件事只写在色号表那一行字里。与其赌，不如让用户点一下。
//
//  ## 交互
//
//  下面两行是两个槽，点一下选中要指认哪个，再点图上对应的颜色。取的是落点周围
//  一小片的众数色 —— 手指点不准，而豆子之间还有深色格线，正好点在线上会取到
//  一个图上根本不存在的颜色。
//
//  没有任意色的图纸直接跳过：那一行留空就是了。
//
//  ## 这一屏是「已经判过色」之后一路返回必经的地方
//
//  核对颜色是下一屏，用户从那儿按返回（或者不小心划回来）就落在这里。这时候屏幕上
//  唯一那个主按钮要是「开始判色」，他就只有一条路：再判一遍 —— 而判色是从头重算每一格，
//  他几天来一格一格改过的色号当场全没。用户报的就是这件事。
//
//  所以判过色之后主按钮换成「回核对颜色」（原样回去，什么都不重算），重判降成下面一行
//  小字，并且**要求**外面再问一句才真的跑（见各 flow 的 `requestClassification`）。
//  重判仍然留着：用户特地退回这一屏，多半就是因为底色 / 任意色指认错了要重来 ——
//  而那种时候主按钮不重算这件事得说出来，否则他改完底色按下大按钮，看到的还是照旧的颜色。
//

import SwiftUI

struct PartsBaseColorStepView: View {
    let work: PartsWorkImage
    let roi: CGRect
    /// 一格多大（归一化）。取色时按半格取样。
    let calibration: PartsGridCalibration?
    @Binding var emptyHex: String?
    @Binding var anyColorHex: String?
    /// 判色只在项目录入的色号里选，不去整个色库找
    @Binding var legendOnly: Bool
    /// 录入的色号里有几个是色库认得的。0 = 没有可选的范围，不显示那个开关。
    let legendColorCount: Int
    let onContinue: () -> Void

    /// 要不要问「任意色」。单图纸模式不要：任意色是立体图纸色号表里的一行字，
    /// 平面图纸上没有这个概念，摆在那儿只会让用户去猜自己是不是漏点了什么。
    var showsAnyColor: Bool = true
    /// 「底色」那一行的副标题。单图纸上底色是格子之外的留白，不是「零件外面」。
    var emptyHint: LocalizedStringKey = "零件范围外的区域，无需放置豆子"
    var title: LocalizedStringKey = "底色和任意色"

    /// 「不重判，原样回核对颜色」。**非 nil 就等于「图上已经有判过的格子」**：
    /// 主按钮变成它，重判退成一行小字（理由见文件头注释）。nil = 还没判过色，只有「开始判色」。
    ///
    /// 刻意不拆成「一个 Bool + 一个闭包」：那样 `true + nil` 是可表示的，
    /// 而它渲染出来正好是改动前那个大号「开始判色」—— 朝着原 bug 的方向静默失败。
    /// 也刻意不给默认值：漏传的代价是数据没了，不是版式难看。
    let onKeepExisting: (() -> Void)?

    private enum Slot { case empty, anyColor }

    @State private var armed: Slot = .anyColor

    /// 这一点要指认哪一个。不显示任意色时永远是底色 —— 用 `armed` 的初值去迁就
    /// 两种模式，只会在某次改初值时静默把单图纸的点击全喂给一个看不见的槽。
    private var activeSlot: Slot { showsAnyColor ? armed : .empty }
    /// 上一次点图没取到颜色时要说的那句话。nil = 一切正常。
    @State private var note: String?
    /// 这次进来之后真的改过底色 / 任意色 / 判色范围。
    ///
    /// 判过色的人退回这一屏多半就是为了改这两样，而主按钮「回核对颜色」什么都不重算 ——
    /// 不说一句，他改完按下去看到的还是照旧的颜色，会以为是没生效还是自己点错了。
    @State private var repickedThisVisit = false
    @State private var image: UIImage?
    @State private var imageRegion: CGRect = .zero
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var lastPan: CGSize = .zero
    @State private var pinchScreenPoint: CGPoint = .zero
    @State private var pinchContentAnchor: CGPoint?
    @State private var canvasSize: CGSize = .zero

    private var displayRect: CGRect {
        PartsRegionStepView.aspectFitRect(
            imageSize: image?.size ?? CGSize(width: 1, height: 1), in: canvasSize
        )
    }

    private var transform: PartsCanvasTransform {
        PartsCanvasTransform(region: activeImageRegion, display: displayRect,
                             size: canvasSize, zoom: zoom, pan: pan)
    }

    private var activeImageRegion: CGRect {
        imageRegion.width > 0 && imageRegion.height > 0 ? imageRegion : roi
    }

    var body: some View {
        VStack(spacing: 0) {
            canvas
            footer
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        // 工作图也算进 id：低清兜底版换成高清版之后要重裁，否则取色取的是糊图
        .task(id: "\(work.image.size)") { await load() }
    }

    // MARK: - 画布

    private var canvas: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Theme.ColorToken.Surface.subtle

                if let image, canvasSize.width > 0, activeImageRegion.width > 0 {
                    let box = transform.screenRect(activeImageRegion)
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.none)
                        .frame(width: box.width, height: box.height)
                        .position(x: box.midX, y: box.midY)
                }

                gestureCatcher
            }
            .onAppear { canvasSize = geo.size }
            .onChange(of: geo.size) { _, new in canvasSize = new }
        }
        .clipped()
    }

    private var gestureCatcher: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                SimultaneousGesture(
                    SimultaneousGesture(
                        SpatialTapGesture().onEnded { value in
                            pick(at: value.location)
                        },
                        DragGesture(minimumDistance: 4)
                            .onChanged { value in
                                pan = clampPan(CGSize(width: lastPan.width + value.translation.width,
                                                      height: lastPan.height + value.translation.height))
                            }
                            .onEnded { _ in lastPan = pan }
                    ),
                    MagnifyGesture()
                        .onChanged { value in
                            if pinchContentAnchor == nil {
                                pinchScreenPoint = value.startLocation
                                pinchContentAnchor = unzoomed(value.startLocation)
                            }
                            guard let anchor = pinchContentAnchor else { return }
                            zoom = max(1, min(12, lastZoom * value.magnification))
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

    // MARK: - 底部

    private var footer: some View {
        VStack(spacing: Theme.Spacing.md) {
            slotRow(
                slot: .empty,
                title: String(localized: "底色（空白）"),
                hint: emptyHint,
                hex: emptyHex
            )
            if showsAnyColor {
                slotRow(
                    slot: .anyColor,
                    title: String(localized: "任意色"),
                    hint: anyColorHex == nil
                        ? "色号表中标注为「任意色」的豆子，若没有可不选。"
                        : "使用任意颜色的豆子拼装均可",
                    hex: anyColorHex
                )
            }

            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(Theme.ColorToken.Status.error)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(activeSlot == .empty
                     ? "请点击图上的**底色**"
                     : "请点击图上标记为**任意色**的豆子")
                    .font(.footnote)
                    .foregroundStyle(Theme.ColorToken.Morandi.honey)
            }

            if legendColorCount > 0 { legendOnlyRow }

            if let onKeepExisting {
                // 刚改完底色就按「回核对颜色」＝什么都不会变。这一句是那次点击的唯一说法。
                if repickedThisVisit {
                    Text("修改后需要重新识别颜色才能生效，否则返回后仍是原来的识别结果。")
                        .font(.footnote)
                        .foregroundStyle(Theme.ColorToken.Morandi.honey)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // 从核对页返回落到这一屏时，用户九成九是想回去接着核对。
                // 主按钮就是那件事，而且什么都不重算。
                Button(action: onKeepExisting) {
                    Label("返回核对颜色", systemImage: "checklist")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                // 重判仍然留着（底色指认错了就得重来），但降成一行小字，
                // 并且写清楚代价 —— 一样大的两个按钮并排放，误按的就是丢东西的那个。
                //
                // 带个图标：上面那条取色失败提示也是红色 footnote，光看颜色和字号
                // 分不出哪一行是能点的。撑到 44pt 也是为这个 —— 小归小，不能点不中。
                Button(action: onContinue) {
                    Label("重新识别颜色（核对时修改过的色号将被清除）", systemImage: "arrow.clockwise")
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.ColorToken.Status.error)
            } else {
                Button(action: onContinue) {
                    Label("开始判色", systemImage: "eyedropper")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .background(.regularMaterial)
    }

    private var legendOnlyRow: some View {
        Toggle(isOn: Binding(
            get: { legendOnly },
            set: { legendOnly = $0; repickedThisVisit = true }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("仅匹配已录入的色号")
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(Theme.ColorToken.Text.primary)
                Text("共 \(legendColorCount) 个色号")
                    .font(.caption)
                    .foregroundColor(Theme.ColorToken.Text.secondary)
            }
        }
        .padding(.horizontal, Theme.Spacing.sm)
    }

    private func slotRow(slot: Slot, title: String, hint: LocalizedStringKey, hex: String?) -> some View {
        Button {
            armed = slot
        } label: {
            HStack(spacing: Theme.Spacing.md) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hex.map { Color(hex: $0) } ?? Theme.ColorToken.Surface.subtle)
                    .frame(width: 34, height: 34)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Theme.ColorToken.Border.default, lineWidth: 1)
                    )
                    .overlay {
                        if hex == nil {
                            Image(systemName: "questionmark")
                                .font(.footnote.weight(.bold))
                                .foregroundStyle(Theme.ColorToken.Text.tertiary)
                        }
                    }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(Theme.ColorToken.Text.primary)
                    Text(hint)
                        .font(.caption)
                        .foregroundColor(Theme.ColorToken.Text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: Theme.Spacing.sm)

                if hex != nil, slot == .anyColor {
                    Button("清除") { anyColorHex = nil; repickedThisVisit = true }
                        .font(.caption)
                        .buttonStyle(.plain)
                        .foregroundColor(Theme.ColorToken.Status.error)
                }
            }
            .contentShape(Rectangle())
            .padding(Theme.Spacing.sm)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                    .fill(activeSlot == slot ? Theme.ColorToken.Morandi.honey.opacity(0.15) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                    .stroke(activeSlot == slot ? Theme.ColorToken.Morandi.honey : Color.clear, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 逻辑

    private func load() async {
        let source = work
        let region = roi
        let cropped = await Task.detached(priority: .userInitiated) {
            PartsThumbnailMaker.cropExact(source, normalized: region)
        }.value
        image = cropped?.image
        imageRegion = cropped?.rect ?? .zero
        // 底色先猜一个填进去 —— 多数图纸猜得对，用户点个头就行，
        // 真正非点不可的只有任意色。
        if emptyHex == nil {
            let guessed = await Task.detached(priority: .userInitiated) {
                PartsCellClassifier.autoEmptyHex(work: source, roi: region)
            }.value
            if emptyHex == nil { emptyHex = guessed }
        }
    }

    private func pick(at screenPoint: CGPoint) {
        guard image != nil, canvasSize.width > 0, activeImageRegion.width > 0 else { return }
        let normalized = transform.normalized(screenPoint)
        guard CGRect(x: 0, y: 0, width: 1, height: 1).contains(normalized) else { return }
        let source = work
        let patch = samplePatch()
        Task {
            let hex = await Task.detached(priority: .userInitiated) {
                PartsCellClassifier.sampleHex(work: source, at: normalized, patch: patch)
            }.value
            guard let hex else {
                // 屏幕上正写着「现在点图上的任意色豆子」，用户照做了。
                // 静默 return 的话他只会一直点，什么都不发生。
                note = String(localized: "无法取到该处颜色，请更换位置重试；若始终无法取色，请返回第一步，通过提示条补充原图")
                return
            }
            note = nil
            switch activeSlot {
            case .empty:
                if emptyHex != hex { repickedThisVisit = true }
                emptyHex = hex
            case .anyColor:
                if anyColorHex != hex { repickedThisVisit = true }
                anyColorHex = hex
            }
        }
    }

    /// 取样方块的边长（归一化，相对整张图纸）。
    ///
    /// 半格起步（整格会把周围的格线也圈进来），但**必须够 `PartsBitmap` 的 8×8 像素下限**：
    /// 走压缩图兜底时一格才十来个像素，半格 ≈ 5px，取色于是必然失败 ——
    /// 用户点一下毫无反应，反复点还是毫无反应。所以这里按工作图的真实分辨率把取样区撑到够，
    /// 撑到超出图纸也没关系，`sampleHex` 会跟图纸边界求交，实际取到多少算多少。
    private func samplePatch() -> Double {
        let half = calibration.map { max($0.cellWidth, $0.cellHeight) / 2 } ?? 0.004
        let size = work.image.size
        guard size.width > 0, size.height > 0,
              work.region.width > 0, work.region.height > 0 else { return half }
        // 归一化长度 1 在这张工作图上分别是多少像素（横竖不一样，图纸不是正方形）
        let pixelsPerUnitX = Double(size.width) / Double(work.region.width)
        let pixelsPerUnitY = Double(size.height) / Double(work.region.height)
        return max(half, Self.minSamplePixels / min(pixelsPerUnitX, pixelsPerUnitY))
    }

    /// 取样方块的像素下限。`PartsBitmap.make` 低于 8×8 直接返回 nil，留一点余量。
    private static let minSamplePixels: Double = 10

    private func unzoomed(_ point: CGPoint) -> CGPoint {
        guard zoom > 0 else { return point }
        let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
        return CGPoint(x: center.x + (point.x - pan.width - center.x) / zoom,
                       y: center.y + (point.y - pan.height - center.y) / zoom)
    }

    private func clampPan(_ offset: CGSize) -> CGSize {
        let limitX = max(0, (zoom - 1) * canvasSize.width / 2)
        let limitY = max(0, (zoom - 1) * canvasSize.height / 2)
        return CGSize(width: min(max(offset.width, -limitX), limitX),
                      height: min(max(offset.height, -limitY), limitY))
    }
}
