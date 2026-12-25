//
//  PartsSheetGridStepView.swift
//  BeadInventory
//
//  分区对齐模式 · 对齐；屏序见 PartsSheetFlowView 头注释
//
//  一个区只对一次格子，里面的零件一起定好。进来先自动分区，分得不对可以删掉、自己在图上圈。
//  零件框的颜色就是核对结果：绿的落在网格上，橙的没对上，之后到「量格子」单独对。
//
//  手势跟「量格子」一样：单指推格线，双指放大和移动。
//  缩到看不清一格的时候不画格线（画出来是一片糊），这时单指也不推格线，免得误碰。
//

import SwiftUI

struct PartsSheetGridStepView: View {
    let work: PartsWorkImage
    let roi: CGRect
    /// 只有这一张图纸上的
    let parts: [BeadPart]
    /// 空的 = 还没量过，进来先自动分区
    @Binding var blocks: [PartsGridBlock]
    let onContinue: () -> Void

    @State private var selectedId: UUID?
    @State private var measuring = false
    /// 正在图上圈一块新区域
    @State private var drawing = false
    @State private var draftStart: CGPoint?
    @State private var draftRect: CGRect?
    /// 每一块里对得上的零件。拖格线时整片一起动，结论不变，所以只在网格或分区变了之后算。
    @State private var aligned: Set<UUID> = []
    /// 「逐角检查」「查看未对齐」轮到第几个了
    @State private var cornerIndex = 0
    @State private var strayIndex = 0

    /// 手指正推着格线时挪了多少（归一化），松手才写进 `blocks`
    @State private var liveShift: CGSize = .zero
    @State private var pushingGrid = false
    @State private var canvasSize: CGSize = .zero
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var lastPan: CGSize = .zero
    @State private var pinchAnchor: CGPoint?

    /// 一格在屏幕上小于这么多点就不画格线
    private static let minCellPoints: CGFloat = 7
    private static let maxZoom: CGFloat = 24

    private var selected: PartsGridBlock? { blocks.first { $0.id == selectedId } ?? blocks.first }
    private var selectedIndex: Int? { blocks.firstIndex { $0.id == selected?.id } }
    private var strays: [BeadPart] { parts.filter { !aligned.contains($0.id) } }
    private var sheet: CGSize { PartsSheetGrid.sheetPixels(of: work) }

    private var transform: PartsCanvasTransform {
        PartsCanvasTransform(
            region: work.region,
            display: PartsRegionStepView.aspectFitRect(imageSize: work.image.size, in: canvasSize),
            size: canvasSize, zoom: zoom, pan: pan
        )
    }

    private func cellPoints(_ calibration: PartsGridCalibration) -> CGFloat {
        transform.screenRect(CGRect(x: 0, y: 0, width: calibration.cellWidth, height: calibration.cellHeight)).width
    }

    private var linesVisible: Bool {
        guard let c = selected?.calibration else { return false }
        return cellPoints(c) >= Self.minCellPoints
    }

    var body: some View {
        VStack(spacing: 0) {
            canvas
            footer
        }
        .background(Theme.ColorToken.Surface.background)
        .navigationTitle("分区对齐")
        .navigationBarTitleDisplayMode(.inline)
        .task { await measureIfNeeded() }
        .onChange(of: blocks) { _, _ in recheck() }
        .onChange(of: parts) { _, _ in recheck() }
    }

    // MARK: - 画布

    private var canvas: some View {
        GeometryReader { geo in
            let box = transform.screenRect(work.region)
            ZStack(alignment: .topLeading) {
                Image(uiImage: work.image)
                    .resizable()
                    .interpolation(box.width >= work.image.size.width ? .none : .high)
                    .frame(width: max(box.width, 1), height: max(box.height, 1))
                    .position(x: box.midX, y: box.midY)

                overlay.allowsHitTesting(false)

                CanvasTouchLayer(
                    onOneFingerBegan: beginDrag,
                    onOneFingerChanged: dragChanged,
                    onOneFingerEnded: dragEnded,
                    onOneFingerCancel: dragCancelled,
                    onTwoFingerBegan: { pinchAnchor = unzoomed($0) },
                    onTwoFingerChanged: pinchChanged,
                    onTwoFingerEnded: {
                        lastZoom = zoom
                        lastPan = pan
                        pinchAnchor = nil
                    }
                )

                if measuring {
                    ProgressView("正在测量…")
                        .padding()
                        .background(.regularMaterial)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
            }
            .onAppear { canvasSize = geo.size }
            .onChange(of: geo.size) { _, new in canvasSize = new }
        }
        .overlay(
            Rectangle()
                .stroke(Theme.ColorToken.Morandi.honey, lineWidth: drawing ? 3 : 0)
                .allowsHitTesting(false)
        )
        .clipped()
        .contentShape(Rectangle())
    }

    private var overlay: some View {
        Canvas { context, size in
            let t = transform
            let screen = CGRect(origin: .zero, size: size)
            for block in blocks {
                let area = t.screenRect(block.rect)
                if let c = block.calibration, cellPoints(c) >= Self.minCellPoints {
                    let shift = block.id == selected?.id ? liveShift : .zero
                    context.stroke(gridPath(c, shift: shift, in: area.intersection(screen), transform: t),
                                   with: .color(.cyan.opacity(0.85)), lineWidth: 1)
                }
                // 只有一整片时不画边界：它就是上一步圈的零件区，多一个框只会让人以为要去调它
                if !isWhole {
                    context.stroke(Path(area),
                                   with: .color(Theme.ColorToken.Morandi.mauve),
                                   lineWidth: block.id == selected?.id ? 3 : 1.5)
                }
            }
            for part in parts {
                let r = t.screenRect(part.bounds).insetBy(dx: -1.5, dy: -1.5)
                guard r.intersects(screen), !measuring else { continue }
                let ok = aligned.contains(part.id)
                context.stroke(Path(r),
                               with: .color(ok ? Theme.ColorToken.Status.success : Theme.ColorToken.Status.warning),
                               lineWidth: ok ? 1.5 : 3)
            }
            // 名字最后画，免得被零件框压住
            if !isWhole {
                for (index, block) in blocks.enumerated() {
                    let area = t.screenRect(block.rect)
                    let badge = CGRect(x: area.minX - 4, y: area.minY - 12, width: 24, height: 24)
                    context.fill(Path(ellipseIn: badge), with: .color(Theme.ColorToken.Fill.mauve))
                    context.draw(Text(Self.zoneName(index)).font(.footnote.bold()).foregroundColor(Theme.ColorToken.Text.onAccent),
                                 at: CGPoint(x: badge.midX, y: badge.midY))
                }
            }
            if let draftRect {
                context.fill(Path(draftRect), with: .color(Theme.ColorToken.Morandi.honey.opacity(0.2)))
                context.stroke(Path(draftRect), with: .color(Theme.ColorToken.Morandi.honey), lineWidth: 2)
            }
        }
    }

    private func gridPath(_ c: PartsGridCalibration, shift: CGSize, in area: CGRect,
                          transform t: PartsCanvasTransform) -> Path {
        var path = Path()
        guard !area.isNull, area.width > 0, area.height > 0 else { return path }
        let origin = t.screen(CGPoint(x: c.originX + shift.width, y: c.originY + shift.height))
        let cell = t.screenRect(CGRect(x: 0, y: 0, width: c.cellWidth, height: c.cellHeight)).size
        var x = origin.x + ((area.minX - origin.x) / cell.width).rounded(.up) * cell.width
        while x <= area.maxX {
            path.move(to: CGPoint(x: x, y: area.minY))
            path.addLine(to: CGPoint(x: x, y: area.maxY))
            x += cell.width
        }
        var y = origin.y + ((area.minY - origin.y) / cell.height).rounded(.up) * cell.height
        while y <= area.maxY {
            path.move(to: CGPoint(x: area.minX, y: y))
            path.addLine(to: CGPoint(x: area.maxX, y: y))
            y += cell.height
        }
        return path
    }

    // MARK: - 手势

    private func beginDrag(at point: CGPoint) {
        if drawing {
            draftStart = point
        } else {
            pushingGrid = linesVisible && !measuring
        }
    }

    private func dragChanged(_ translation: CGSize) {
        if let draftStart {
            draftRect = CGRect(corner: draftStart, to: CGPoint(x: draftStart.x + translation.width,
                                                               y: draftStart.y + translation.height))
        } else if pushingGrid {
            liveShift = transform.normalizedDelta(translation)
        } else {
            pan = clampPan(CGSize(width: lastPan.width + translation.width,
                                  height: lastPan.height + translation.height), zoom: zoom)
        }
    }

    private func dragEnded() {
        if draftStart != nil {
            let drawn = draftRect
            dragCancelled()
            if let drawn { addBlock(drawn) }
        } else if pushingGrid {
            let shift = liveShift
            liveShift = .zero
            pushingGrid = false
            shiftGrid(by: shift)
        } else {
            lastPan = pan
        }
    }

    private func dragCancelled() {
        draftStart = nil
        draftRect = nil
        liveShift = .zero
        pushingGrid = false
        pan = lastPan
    }

    private func unzoomed(_ point: CGPoint) -> CGPoint {
        let c = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
        return CGPoint(x: c.x + (point.x - pan.width - c.x) / zoom,
                       y: c.y + (point.y - pan.height - c.y) / zoom)
    }

    private func pinchChanged(center: CGPoint, scale: CGFloat) {
        guard let anchor = pinchAnchor else { return }
        zoom = max(1, min(Self.maxZoom, lastZoom * scale))
        let c = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
        pan = clampPan(CGSize(width: center.x - c.x - (anchor.x - c.x) * zoom,
                              height: center.y - c.y - (anchor.y - c.y) * zoom), zoom: zoom)
    }

    private func clampPan(_ offset: CGSize, zoom: CGFloat) -> CGSize {
        let limitX = max(0, (zoom - 1) * canvasSize.width / 2)
        let limitY = max(0, (zoom - 1) * canvasSize.height / 2)
        return CGSize(width: min(max(offset.width, -limitX), limitX),
                      height: min(max(offset.height, -limitY), limitY))
    }

    /// 放大到图上某一块，让它摆在画布中间
    private func focus(on rect: CGRect) {
        let flat = PartsCanvasTransform(region: work.region, display: transform.display,
                                        size: canvasSize, zoom: 1, pan: .zero).screenRect(rect)
        guard flat.width > 0, flat.height > 0 else { return }
        let z = max(1, min(Self.maxZoom, min(canvasSize.width / flat.width, canvasSize.height / flat.height) * 0.85))
        withAnimation(.easeInOut(duration: 0.25)) {
            zoom = z
            pan = clampPan(CGSize(width: -(flat.midX - canvasSize.width / 2) * z,
                                  height: -(flat.midY - canvasSize.height / 2) * z), zoom: z)
        }
        lastZoom = zoom
        lastPan = pan
    }

    // MARK: - 底部

    private var footer: some View {
        VStack(spacing: Theme.Spacing.md) {
            status
            blockBar
            // 圈区域时控件只是藏起来，不撤掉：底部一变矮，图就会往下跳一截，手指会圈偏
            controls
                .opacity(drawing ? 0 : 1)
                .allowsHitTesting(!drawing)
                .accessibilityHidden(drawing)
                .overlay {
                    if drawing {
                        Text("在图上拖动，圈出一块区域")
                            .font(.subheadline)
                            .foregroundStyle(Theme.ColorToken.Text.secondary)
                    }
                }

            Button(action: onContinue) {
                Label("下一步：零件清单", systemImage: "arrow.right")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(measuring || drawing || aligned.isEmpty)
        }
        .padding()
        .background(.regularMaterial)
    }

    @ViewBuilder
    private var status: some View {
        HStack(spacing: Theme.Spacing.sm) {
            if measuring {
                Text("正在测量…").foregroundStyle(Theme.ColorToken.Text.secondary)
            } else if aligned.isEmpty {
                Label("未能测出网格，请添加区域或改用多零件模式", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.ColorToken.Status.warning)
            } else {
                Label("\(aligned.count) / \(parts.count) 个零件已对齐", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(strays.isEmpty ? Theme.ColorToken.Status.success : Theme.ColorToken.Text.primary)
            }
            Spacer()
            if !measuring, !strays.isEmpty, !aligned.isEmpty {
                Button("查看未对齐") {
                    let part = strays[strayIndex % strays.count]
                    strayIndex += 1
                    focus(on: part.bounds)
                }
            }
        }
        .font(.subheadline.weight(.medium))
    }

    private var blockBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.sm) {
                if isWhole {
                    chip("全部零件", on: true) {}
                } else {
                    ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                        chip("\(Self.zoneName(index)) 区", on: block.id == selected?.id) {
                            selectedId = block.id
                            focus(on: block.rect)
                        }
                    }
                }
                chip(drawing ? "取消" : "添加区域", systemImage: drawing ? "xmark" : "plus", on: false) {
                    drawing.toggle()
                    if drawing { resetView() }
                }
                if !isWhole, !drawing {
                    chip("删除区域", systemImage: "trash", on: false, action: removeSelected)
                }
            }
        }
        .disabled(measuring)
    }

    /// A、B、C……跟图纸上的叫法一样
    private static func zoneName(_ index: Int) -> String {
        index < 26 ? String(UnicodeScalar(UInt8(65 + index))) : "\(index + 1)"
    }

    private var isWhole: Bool { blocks.count <= 1 && (blocks.first?.rect ?? roi) == roi }

    private func chip(_ title: LocalizedStringKey, systemImage: String? = nil, on: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.xs) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title)
            }
            .font(.footnote.weight(.medium))
            .foregroundColor(on ? Theme.ColorToken.Text.onAccent : Theme.ColorToken.Text.primary)
            .padding(.horizontal, Theme.Spacing.md)
            .frame(minHeight: 36)
            .background(Capsule().fill(on ? Theme.ColorToken.Fill.mauve : Theme.ColorToken.Surface.elevated))
        }
        .buttonStyle(.plain)
    }

    private var controls: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.lg) {
            VStack(spacing: 4) {
                arrow("chevron.up", 0, -1)
                HStack(spacing: 4) {
                    arrow("chevron.left", -1, 0)
                    Color.clear.frame(width: 44, height: 44)
                    arrow("chevron.right", 1, 0)
                }
                arrow("chevron.down", 0, 1)
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                HStack(spacing: Theme.Spacing.xs) {
                    Text("一格").foregroundStyle(Theme.ColorToken.Text.secondary)
                    Text(pitchText).monospacedDigit()
                }
                .font(.footnote)
                HStack(spacing: Theme.Spacing.sm) {
                    ForEach([-0.1, -0.01, 0.01, 0.1], id: \.self) { delta in
                        Button { changePitch(by: delta) } label: {
                            Text(verbatim: delta > 0 ? "+\(delta.formatted())" : "−\((-delta).formatted())")
                                .font(.footnote.monospacedDigit().weight(.semibold))
                                .frame(minWidth: 44, minHeight: 44)
                                .background(Theme.ColorToken.Surface.elevated)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                HStack(spacing: Theme.Spacing.lg) {
                    Button { Task { await measureSelected() } } label: {
                        Label("自动对齐", systemImage: "wand.and.stars")
                    }
                    Button(action: checkNextCorner) {
                        Label("逐角检查", systemImage: "viewfinder")
                    }
                }
                .font(.footnote)
                .frame(minHeight: 36)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundColor(Theme.ColorToken.Text.primary)
        .disabled(measuring || selected?.calibration == nil)
    }

    private func arrow(_ icon: String, _ dx: Double, _ dy: Double) -> some View {
        Button {
            guard sheet.width > 0 else { return }
            shiftGrid(by: CGSize(width: dx / sheet.width, height: dy / sheet.height))
        } label: {
            Image(systemName: icon)
                .font(.subheadline.weight(.bold))
                .frame(width: 44, height: 44)
                .background(Theme.ColorToken.Surface.elevated)
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
    }

    private var pitchText: String {
        guard let c = selected?.calibration else { return "—" }
        return String(format: String(localized: "%.2f 像素"), c.cellWidth * sheet.width)
    }

    // MARK: - 改网格

    private func shiftGrid(by shift: CGSize) {
        guard shift != .zero, let index = selectedIndex, var c = blocks[index].calibration else { return }
        c.originX += shift.width
        c.originY += shift.height
        blocks[index].calibration = c
    }

    /// 以画布中间那条格线为准改大小：用户正盯着的地方不动，偏差往两头散。
    private func changePitch(by delta: Double) {
        guard let index = selectedIndex, var c = blocks[index].calibration, sheet.width > 0 else { return }
        let next = c.cellWidth * sheet.width + delta
        guard next >= 2 else { return }
        let center = transform.normalized(CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2))
        c.originX = c.snappedX(center.x)
        c.originY = c.snappedY(center.y)
        c.cellWidth = next / sheet.width
        c.cellHeight = next / sheet.height
        blocks[index].calibration = c
    }

    /// 依次放大到这一块的四个角。格距差一点点时中间看不出来，角上偏得最多。
    private func checkNextCorner() {
        guard let block = selected, let c = block.calibration else { return }
        let members = parts.filter { block.contains($0) && aligned.contains($0.id) }
        guard !members.isEmpty else { return }
        let corners = [CGPoint(x: block.rect.minX, y: block.rect.minY), CGPoint(x: block.rect.maxX, y: block.rect.minY),
                       CGPoint(x: block.rect.maxX, y: block.rect.maxY), CGPoint(x: block.rect.minX, y: block.rect.maxY)]
        let corner = corners[cornerIndex % 4]
        cornerIndex += 1
        func distance(_ part: BeadPart) -> CGFloat {
            hypot((part.bounds.midX - corner.x) * sheet.width, (part.bounds.midY - corner.y) * sheet.height)
        }
        guard let nearest = members.min(by: { distance($0) < distance($1) }) else { return }
        // 零件很大时只看靠角的那一截，保证一格在屏幕上够大
        let side = CGSize(width: c.cellWidth * 14, height: c.cellHeight * 14)
        let b = nearest.bounds
        focus(on: CGRect(x: b.midX - side.width / 2, y: b.midY - side.height / 2,
                         width: side.width, height: side.height))
    }

    private func resetView() {
        zoom = 1; lastZoom = 1
        pan = .zero; lastPan = .zero
    }

    // MARK: - 分区

    private func addBlock(_ screenRect: CGRect) {
        let a = transform.normalized(screenRect.origin)
        let b = transform.normalized(CGPoint(x: screenRect.maxX, y: screenRect.maxY))
        let rect = CGRect(corner: a, to: b).intersection(roi)
        // 圈到的地方没有零件就留在圈选状态，让他接着圈
        guard !rect.isNull, screenRect.width >= 10, screenRect.height >= 10,
              parts.contains(where: { PartsGridBlock(rect: rect).contains($0) }) else { return }
        let block = PartsGridBlock(rect: rect)
        // 圈第一块时换掉「全部零件」那一片：用户开始分区，就是说整张图不是一张网格
        blocks = (isWhole ? [] : blocks) + [block]
        selectedId = block.id
        drawing = false
        Task { await measure(block.id) }
    }

    private func removeSelected() {
        guard let id = selected?.id else { return }
        blocks.removeAll { $0.id == id }
        selectedId = blocks.first?.id
        if blocks.isEmpty { Task { await measureIfNeeded() } }
    }

    // MARK: - 测量

    private func measureIfNeeded() async {
        if blocks.isEmpty {
            let source = work, all = parts, area = roi
            measuring = true
            blocks = await Task.detached(priority: .userInitiated) {
                PartsSheetGrid.split(work: source, parts: all, roi: area)
            }.value
            measuring = false
        } else {
            recheck()
        }
    }

    private func measureSelected() async {
        if let id = selected?.id { await measure(id) }
    }

    private func measure(_ id: UUID) async {
        guard let block = blocks.first(where: { $0.id == id }) else { return }
        // 圈的时候难免蹭到旁边的区，那边已经对好的零件不算进来，免得把这个区带偏
        let elsewhere = PartsSheetGrid.assignments(blocks.filter { $0.id != id }, parts: parts)
        let members = parts.filter { block.contains($0) && elsewhere[$0.id] == nil }
        let source = work
        measuring = true
        let fitted = await Task.detached(priority: .userInitiated) {
            PartsSheetGrid.fit(work: source, parts: members)
        }.value
        measuring = false
        // 没量出来就别动现有的
        guard let fitted, let index = blocks.firstIndex(where: { $0.id == id }) else { return }
        blocks[index].calibration = fitted
    }

    private func recheck() {
        var preview = parts.map { part -> BeadPart in
            var p = part
            // 只借 `apply` 算「谁对得上」，判过色的也照样给个结论
            p.cells = []
            return p
        }
        PartsSheetGrid.apply(blocks, to: &preview, page: preview.first?.pageIndex ?? 0, keepingConfirmed: false)
        aligned = Set(preview.filter(\.isGridConfirmed).map(\.id))
        strayIndex = 0
    }
}
