//
//  PartsSheetGridStepView.swift
//  BeadInventory
//
//  分区对齐模式 · 对齐；屏序见 PartsSheetFlowView 头注释
//
//  用户在图上一个一个地圈区：A 区、B 区、C 区……每圈一个，量准它的网格，
//  再把连在一起的豆子切成零件（见 `PartsSheetGrid`）。切出来的零件用色块标在图上。
//
//  选中的区四角和四边中点有把手，拖它改大小。
//  其余手势跟「量格子」一样：单指推格线，双指放大和移动。
//  缩到看不清一格的时候不画格线（画出来是一片糊），这时单指也不推格线，免得误碰。
//
//  自动量不出来、或者量错了，用户点「重新选择网格大小」自己框一格：格线全部收起来，只留一个黄框，
//  拖法跟「量格子」那一屏一样。框个大概就行，确认后照这个大小在整个区上收准。
//

import SwiftUI

struct PartsSheetGridStepView: View {
    let work: PartsWorkImage
    let roi: CGRect
    /// 第几张图纸
    let page: Int
    /// 上次切好的零件，和当时的分区。没动过的区直接用它们：
    /// 用户给零件起的名字、改过的框、判好的颜色都在上面，重切就没了。
    let keptParts: [BeadPart]
    let keptBlocks: [PartsGridBlock]
    @Binding var blocks: [PartsGridBlock]
    /// 每个区逐格看过的结果。切完就交出去，零件清单里改零件时要用，不用再看一遍
    @Binding var surveys: [UUID: PartsSheetCells]
    /// 后面还有图纸没分区
    let hasNextPage: Bool
    let onContinue: ([BeadPart]) -> Void

    @State private var selectedId: UUID?
    @State private var measuring = false
    /// 正在图上圈一块新区域
    @State private var drawing = false
    @State private var draftStart: CGPoint?
    @State private var draftRect: CGRect?
    /// 每个区切出来的零件。没有这一项 = 还没切
    @State private var cutouts: [UUID: Cutout] = [:]
    /// 「逐角检查」轮到第几个了
    @State private var cornerIndex = 0

    private struct Cutout: Equatable {
        /// 切的时候这个区长什么样。跟现在的对不上就得重切
        let block: PartsGridBlock
        /// 这个区切出来的全部零件。`parts` 是去掉跟前面的区重复的之后剩下的
        var found: [BeadPart]
        /// 从存档拿回来的：`found` 里没有当时归了前面那些区的零件
        var restored = false
        var parts: [BeadPart] = []
        var singles = 0
        /// 每个零件的豆子，一行里连着的合成一条（归一化）。画色块用
        var runs: [[CGRect]] = []
    }

    private struct CutTrigger: Equatable {
        let blocks: [PartsGridBlock]
        let measuring: Bool
    }

    /// 手指正推着格线时挪了多少（归一化），松手才写进 `blocks`
    @State private var liveShift: CGSize = .zero
    @State private var pushingGrid = false
    /// 正在拖选中那个区的哪个把手，和拖动中的框（归一化）。松手才写进 `blocks`
    @State private var resizing: Knob?
    @State private var liveRect: CGRect?
    /// 这一屏打开之后自动量出来、用户没有手动调过网格的区。改了框只重新量它们和还没量出来的，
    /// 手动对好的网格不能因为改了一下框就被换掉。
    @State private var autoFitted: Set<UUID> = []
    @State private var canvasSize: CGSize = .zero
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var lastPan: CGSize = .zero
    @State private var pinchAnchor: CGPoint?
    /// 正在重新选择网格大小。nil = 没有在选
    @State private var picking: Picking?

    private struct Picking {
        /// 黄框，也就是一格（归一化）
        var cell: CGRect
        /// 正拖着黄框：拖的是不是右下角，和开始拖的时候框在哪
        var drag: (resizes: Bool, from: CGRect)?
        /// 选完、取消之后回到原来看着的地方
        let zoom: CGFloat
        let pan: CGSize
    }

    /// 一格在屏幕上小于这么多点就不画格线
    private static let minCellPoints: CGFloat = 7
    /// 重新选择网格大小时要放大到一格有九十点，大图纸得放大得多一些：图上一个像素最多放到 12 点
    private var maxZoom: CGFloat {
        guard picking != nil, transform.display.width > 0 else { return 24 }
        return max(24, 12 * work.image.size.width / transform.display.width)
    }

    /// 把手在框上的位置：-1 / 0 / 1 分别是左（上）、中、右（下）
    private struct Knob: Equatable {
        let x: Int
        let y: Int

        static let all = [Knob(x: -1, y: -1), Knob(x: 1, y: -1), Knob(x: -1, y: 1), Knob(x: 1, y: 1),
                          Knob(x: 0, y: -1), Knob(x: 0, y: 1), Knob(x: -1, y: 0), Knob(x: 1, y: 0)]

        func point(in rect: CGRect) -> CGPoint {
            CGPoint(x: rect.midX + CGFloat(x) * rect.width / 2, y: rect.midY + CGFloat(y) * rect.height / 2)
        }

        func resize(_ rect: CGRect, by d: CGSize, within limit: CGRect, minSize: CGSize) -> CGRect {
            var x0 = rect.minX, x1 = rect.maxX, y0 = rect.minY, y1 = rect.maxY
            if x < 0 { x0 = max(limit.minX, min(x0 + d.width, x1 - minSize.width)) }
            if x > 0 { x1 = min(limit.maxX, max(x1 + d.width, x0 + minSize.width)) }
            if y < 0 { y0 = max(limit.minY, min(y0 + d.height, y1 - minSize.height)) }
            if y > 0 { y1 = min(limit.maxY, max(y1 + d.height, y0 + minSize.height)) }
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
    }

    /// 框在屏幕上太小时只留四个角，不然把手会挤成一团
    private static func knobs(for area: CGRect) -> [Knob] {
        Knob.all.filter { ($0.x != 0 || area.width >= 90) && ($0.y != 0 || area.height >= 90) }
    }
    private static let partColors: [Color] = [.blue, .orange, .green, .purple, .red, .teal, .yellow]

    private var selected: PartsGridBlock? { blocks.first { $0.id == selectedId } ?? blocks.first }
    private var selectedIndex: Int? { blocks.firstIndex { $0.id == selected?.id } }
    private var ready: Bool {
        !measuring && blocks.allSatisfy { $0.calibration == nil || cutouts[$0.id]?.block == $0 }
    }
    private var parts: [BeadPart] { blocks.flatMap { cutouts[$0.id]?.parts ?? [] } }
    private var singles: Int { blocks.reduce(0) { $0 + (cutouts[$1.id]?.singles ?? 0) } }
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
        .onAppear {
            keepExisting()
            if blocks.isEmpty { drawing = true }
        }
        // 量完发现网格不用换时 `blocks` 不会变，所以也看 `measuring`
        .task(id: CutTrigger(blocks: blocks, measuring: measuring)) { await cutChanged() }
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

                if let picking {
                    CellFrameOverlay(rect: transform.screenRect(picking.cell)).allowsHitTesting(false)
                } else {
                    overlay.allowsHitTesting(false)
                }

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
                let area = t.screenRect(shownRect(block))
                if let c = block.calibration, cellPoints(c) >= Self.minCellPoints {
                    let shift = block.id == selected?.id ? liveShift : .zero
                    context.stroke(gridPath(c, shift: shift, in: area.intersection(screen), transform: t),
                                   with: .color(.cyan.opacity(0.85)), lineWidth: 1)
                }
                context.stroke(Path(area),
                               with: .color(block.calibration == nil ? Theme.ColorToken.Status.warning
                                                                     : Theme.ColorToken.Morandi.mauve),
                               lineWidth: block.id == selected?.id ? 3 : 1.5)
            }
            // 挨着的零件颜色不同，粘在一起还是分开了一眼能看出来。放大对格线时淡一点，别挡住缝
            for block in blocks {
                guard let cutout = cutouts[block.id], cutout.block == block else { continue }
                for (index, runs) in cutout.runs.enumerated() {
                    var path = Path()
                    for run in runs { path.addRect(t.screenRect(run)) }
                    context.fill(path, with: .color(Self.partColors[index % Self.partColors.count]
                        .opacity(linesVisible ? 0.2 : 0.6)))
                }
            }
            // 名字最后画，免得被零件框压住
            do {
                for (index, block) in blocks.enumerated() {
                    let area = t.screenRect(shownRect(block))
                    // 让开角上的把手
                    let badge = CGRect(x: area.minX + 14, y: area.minY - 12, width: 24, height: 24)
                    context.fill(Path(ellipseIn: badge), with: .color(Theme.ColorToken.Fill.mauve))
                    context.draw(Text(Self.zoneName(index)).font(.footnote.bold()).foregroundColor(Theme.ColorToken.Text.onAccent),
                                 at: CGPoint(x: badge.midX, y: badge.midY))
                }
            }
            if let block = selected, !drawing, !measuring {
                let area = t.screenRect(shownRect(block))
                for knob in Self.knobs(for: area) {
                    let p = knob.point(in: area)
                    let dot = Path(ellipseIn: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16))
                    context.fill(dot, with: .color(Theme.ColorToken.Fill.mauve))
                    context.stroke(dot, with: .color(.white), lineWidth: 2)
                }
            }
            if let draftRect {
                context.fill(Path(draftRect), with: .color(Theme.ColorToken.Morandi.honey.opacity(0.2)))
                context.stroke(Path(draftRect), with: .color(Theme.ColorToken.Morandi.honey), lineWidth: 2)
            }
        }
    }

    /// 图上画的框。拖把手时跟着手指走
    private func shownRect(_ block: PartsGridBlock) -> CGRect {
        block.id == selected?.id ? liveRect ?? block.rect : block.rect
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
        if let cell = picking?.cell {
            let box = transform.screenRect(cell)
            if hypot(point.x - box.maxX, point.y - box.maxY) <= 34 {
                picking?.drag = (true, cell)
            } else if box.insetBy(dx: -8, dy: -8).contains(point) {
                picking?.drag = (false, cell)
            }
        } else if drawing {
            draftStart = point
        } else if let knob = knob(at: point) {
            resizing = knob
        } else {
            pushingGrid = linesVisible && !measuring
        }
    }

    private func knob(at point: CGPoint) -> Knob? {
        guard !measuring, let block = selected else { return nil }
        let area = transform.screenRect(block.rect)
        func distance(_ knob: Knob) -> CGFloat {
            let p = knob.point(in: area)
            return hypot(p.x - point.x, p.y - point.y)
        }
        return Self.knobs(for: area).filter { distance($0) <= 24 }.min { distance($0) < distance($1) }
    }

    private func dragChanged(_ translation: CGSize) {
        if let drag = picking?.drag {
            let d = transform.normalizedDelta(translation)
            picking?.cell = drag.resizes ? resized(drag.from, by: d) : drag.from.offsetBy(dx: d.width, dy: d.height)
        } else if let draftStart {
            draftRect = CGRect(corner: draftStart, to: CGPoint(x: draftStart.x + translation.width,
                                                               y: draftStart.y + translation.height))
        } else if let resizing, let block = selected {
            liveRect = resizing.resize(block.rect, by: transform.normalizedDelta(translation), within: roi,
                                       minSize: transform.normalizedDelta(CGSize(width: 24, height: 24)))
        } else if pushingGrid {
            liveShift = transform.normalizedDelta(translation)
        } else {
            pan = clampPan(CGSize(width: lastPan.width + translation.width,
                                  height: lastPan.height + translation.height), zoom: zoom)
        }
    }

    private func dragEnded() {
        if picking?.drag != nil {
            picking?.drag = nil
        } else if draftStart != nil {
            let drawn = draftRect
            dragCancelled()
            if let drawn { addBlock(drawn) }
        } else if resizing != nil {
            let rect = liveRect
            resizing = nil
            liveRect = nil
            if let rect { resizeSelected(to: rect) }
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
        if let drag = picking?.drag {
            picking?.cell = drag.from
            picking?.drag = nil
        }
        draftStart = nil
        draftRect = nil
        resizing = nil
        liveRect = nil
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
        zoom = max(1, min(maxZoom, lastZoom * scale))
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
        withAnimation(.easeInOut(duration: 0.25)) {
            look(at: rect) { min(canvasSize.width / $0.width, canvasSize.height / $0.height) * 0.85 }
        }
    }

    /// - Parameter scale: 要放大几倍，参数是这一块没放大时在屏幕上有多大
    private func look(at rect: CGRect, scale: (CGSize) -> CGFloat) {
        let flat = PartsCanvasTransform(region: work.region, display: transform.display,
                                        size: canvasSize, zoom: 1, pan: .zero).screenRect(rect)
        guard flat.width > 0, flat.height > 0 else { return }
        zoom = max(1, min(maxZoom, scale(flat.size)))
        pan = clampPan(CGSize(width: -(flat.midX - canvasSize.width / 2) * zoom,
                              height: -(flat.midY - canvasSize.height / 2) * zoom), zoom: zoom)
        lastZoom = zoom
        lastPan = pan
    }

    // MARK: - 底部

    private var footer: some View {
        VStack(spacing: Theme.Spacing.md) {
            status
            blockBar
            // 圈区域、选网格大小时控件只是藏起来，不撤掉：底部一变矮，图就会往下跳一截，手指会圈偏
            controls
                .opacity(drawing || picking != nil ? 0 : 1)
                .allowsHitTesting(!drawing && picking == nil)
                .accessibilityHidden(drawing || picking != nil)
                .overlay {
                    if picking != nil {
                        pickingControls
                    } else if drawing {
                        Text("在图上拖动，圈出 \(Self.zoneName(blocks.count)) 区")
                            .font(.headline)
                            .foregroundStyle(Theme.ColorToken.Text.primary)
                    }
                }

            Button { onContinue(parts) } label: {
                Label(hasNextPage ? "下一步：下一张图纸" : "下一步：零件清单", systemImage: "arrow.right")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            // 有几张图纸时，不是每一张上都有零件
            .disabled(!ready || picking != nil || (drawing && !blocks.isEmpty) || (parts.isEmpty && !hasNextPage && page == 0))
        }
        .padding()
        .background(.regularMaterial)
    }

    @ViewBuilder
    private var status: some View {
        HStack(spacing: Theme.Spacing.sm) {
            if blocks.isEmpty {
                Text("尚未划分区域").foregroundStyle(Theme.ColorToken.Text.secondary)
            } else if measuring {
                Text("正在测量…").foregroundStyle(Theme.ColorToken.Text.secondary)
            } else if let failed = blocks.firstIndex(where: { $0.calibration == nil }) {
                Label("未能测出 \(Self.zoneName(failed)) 区的网格，请调整区域边框，或重新选择网格大小", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.ColorToken.Status.warning)
            } else if !ready {
                Text("正在识别零件…").foregroundStyle(Theme.ColorToken.Text.secondary)
            } else {
                Label("\(parts.count) 个零件", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.ColorToken.Status.success)
            }
            Spacer()
            if ready, singles > 0 {
                Text("已忽略 \(singles) 个单格").foregroundStyle(Theme.ColorToken.Text.secondary)
            }
        }
        .font(.subheadline.weight(.medium))
    }

    private var blockBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.sm) {
                ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                    chip("\(Self.zoneName(index)) 区", on: !drawing && block.id == selected?.id) {
                        drawing = false
                        selectedId = block.id
                        focus(on: block.rect)
                    }
                }
                if blocks.isEmpty {
                    chip("整张为一个区", on: false) { add(roi) }
                } else {
                    chip(drawing ? "取消" : "添加区域", systemImage: drawing ? "xmark" : "plus", on: false) {
                        drawing.toggle()
                        if drawing { resetView() }
                    }
                    if !drawing {
                        chip("删除区域", systemImage: "trash", on: false, action: removeSelected)
                    }
                }
            }
        }
        .disabled(measuring || picking != nil)
    }

    /// A、B、C……跟图纸上的叫法一样
    private static func zoneName(_ index: Int) -> String {
        index < 26 ? String(UnicodeScalar(UInt8(65 + index))) : "\(index + 1)"
    }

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
            .disabled(selected?.calibration == nil)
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
                .disabled(selected?.calibration == nil)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: Theme.Spacing.lg) {
                        Button { Task { await measureSelected() } } label: {
                            Label("自动对齐", systemImage: "wand.and.stars")
                        }
                        Button(action: checkNextCorner) {
                            Label("逐角检查", systemImage: "viewfinder")
                        }
                    }
                    .frame(minHeight: 34)
                    .disabled(selected?.calibration == nil)
                    // 量不出网格的时候最需要它，所以不跟上面几个一起变灰
                    Button(action: startPicking) {
                        Label("重新选择网格大小", systemImage: "square.dashed.inset.filled")
                            .frame(minHeight: 34)
                    }
                    .disabled(selected == nil)
                }
                .font(.footnote)
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundColor(Theme.ColorToken.Text.primary)
        .disabled(measuring)
    }

    private var pickingControls: some View {
        VStack(spacing: Theme.Spacing.md) {
            Text("黄色方框代表一格：拖动框体可移动位置，拖动右下角圆点可调整大小；在空白处拖动可平移图片。")
                .font(.footnote)
                .foregroundStyle(Theme.ColorToken.Text.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Theme.Spacing.md) {
                Button(action: endPicking) {
                    Text("取消").frame(maxWidth: .infinity, minHeight: 32)
                }
                Button { Task { await usePicked() } } label: {
                    Label("使用此大小", systemImage: "checkmark").frame(maxWidth: .infinity, minHeight: 32)
                }
            }
            .buttonStyle(.bordered)
        }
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
        autoFitted.remove(blocks[index].id)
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
        autoFitted.remove(blocks[index].id)
        blocks[index].calibration = c
    }

    /// 依次放大到这一块的四个角。格距差一点点时中间看不出来，角上偏得最多。
    private func checkNextCorner() {
        guard let block = selected, let c = block.calibration else { return }
        let members = parts.filter(block.contains)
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

    // MARK: - 重新选择网格大小

    /// 黄框先摆在离画面中间最近的一颗豆子上，再放大到它有九十点左右，手指才拖得准。
    private func startPicking() {
        guard let block = selected, sheet.width > 0 else { return }
        // 这个区没量出来就先照别的区的大小，同一张图纸上多半一样大。都没有就取短边的二十分之一，让用户去拖
        let known = block.calibration ?? blocks.lazy.compactMap(\.calibration).first
        let width = known.map { CGFloat($0.cellWidth) }
            ?? min(block.rect.width, block.rect.height * sheet.height / sheet.width) / 20
        let size = CGSize(width: width, height: width * sheet.width / sheet.height)
        let middle = zoom > 1 ? transform.normalized(CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2))
                              : CGPoint(x: block.rect.midX, y: block.rect.midY)
        func gap(_ run: CGRect) -> CGFloat {
            hypot(max(run.minX - middle.x, 0, middle.x - run.maxX) * sheet.width,
                  max(run.minY - middle.y, 0, middle.y - run.maxY) * sheet.height)
        }
        var cell = CGRect(x: middle.x - size.width / 2, y: middle.y - size.height / 2, width: size.width, height: size.height)
        if let run = cutouts[block.id]?.runs.joined().min(by: { gap($0) < gap($1) }) {
            let before = ((min(max(middle.x, run.minX), run.maxX - size.width / 2) - run.minX) / size.width).rounded(.down)
            cell.origin = CGPoint(x: run.minX + max(0, before) * size.width, y: run.minY)
        }
        picking = Picking(cell: cell, zoom: zoom, pan: pan)
        look(at: cell) { 90 / $0.width }
    }

    /// 左上角钉住不动。豆子是方的，横竖按同一个比例走。
    private func resized(_ cell: CGRect, by d: CGSize) -> CGRect {
        guard let block = selected, sheet.width > 0 else { return cell }
        let scale = 1 + (d.width / cell.width + d.height / cell.height) / 2
        // 再小就量不了了，再大一个区也装不下几格
        let width = min(max(cell.width * scale, 4 / sheet.width), block.rect.width / 2)
        return CGRect(x: cell.minX, y: cell.minY, width: width, height: width * sheet.width / sheet.height)
    }

    private func endPicking() {
        guard let picking else { return }
        self.picking = nil
        (zoom, lastZoom) = (picking.zoom, picking.zoom)
        (pan, lastPan) = (picking.pan, picking.pan)
    }

    /// 照用户框的大小在整个区上收准。附近找不到合拍的格线，就原样用他框的那一格。
    private func usePicked() async {
        guard let cell = picking?.cell, let block = selected else { return }
        endPicking()
        // 大小没动过就不用重量
        if let current = block.calibration, abs(cell.width - current.cellWidth) < current.cellWidth * 0.001 { return }
        let source = work
        measuring = true
        let fitted = await Task.detached(priority: .userInitiated) {
            PartsSheetGrid.fit(work: source, rect: block.rect, picked: cell.width)
        }.value
        measuring = false
        guard let index = blocks.firstIndex(where: { $0.id == block.id }) else { return }
        // 用户定的大小，之后改框不再自动重量
        autoFitted.remove(block.id)
        blocks[index].calibration = fitted ?? PartsGridCalibration(
            cellWidth: cell.width, cellHeight: cell.height, originX: cell.minX, originY: cell.minY
        )
    }

    // MARK: - 分区

    private func addBlock(_ screenRect: CGRect) {
        let a = transform.normalized(screenRect.origin)
        let b = transform.normalized(CGPoint(x: screenRect.maxX, y: screenRect.maxY))
        let rect = CGRect(corner: a, to: b).intersection(roi)
        // 手抖点出来的小框不算，留在圈选状态让他接着圈
        guard !rect.isNull, screenRect.width >= 20, screenRect.height >= 20 else { return }
        add(rect)
    }

    private func add(_ rect: CGRect) {
        let block = PartsGridBlock(rect: rect)
        blocks.append(block)
        selectedId = block.id
        drawing = false
        Task { await measure(block.id) }
    }

    private func resizeSelected(to rect: CGRect) {
        guard let index = selectedIndex, blocks[index].rect != rect else { return }
        blocks[index].rect = rect
        let block = blocks[index]
        guard block.calibration == nil || autoFitted.contains(block.id) else { return }
        Task { await measure(block.id, keepingSimilar: true) }
    }

    private func removeSelected() {
        guard let id = selected?.id else { return }
        recutRestored(after: id)
        blocks.removeAll { $0.id == id }
        cutouts[id] = nil
        selectedId = blocks.first?.id
        resetView()
        if blocks.isEmpty { drawing = true }
        resolveOverlaps()
    }

    // MARK: - 测量

    private func measureSelected() async {
        if let id = selected?.id { await measure(id) }
    }

    /// - Parameter keepingSimilar: 量出来跟现有的差不多就留着现有的。改框之后用：
    ///   网格一点没变，框里原来那些零件才认得出是同一个，名字和颜色才留得住。
    private func measure(_ id: UUID, keepingSimilar: Bool = false) async {
        guard let block = blocks.first(where: { $0.id == id }) else { return }
        let source = work
        measuring = true
        let fitted = await Task.detached(priority: .userInitiated) {
            PartsSheetGrid.fit(work: source, rect: block.rect)
        }.value
        measuring = false
        // 没量出来就别动现有的
        guard let fitted, let index = blocks.firstIndex(where: { $0.id == id }) else { return }
        autoFitted.insert(id)
        if keepingSimilar, let current = blocks[index].calibration,
           Self.agrees(current, fitted, over: blocks[index].rect) { return }
        blocks[index].calibration = fitted
    }

    /// 两张网格铺满这个区，四个角上都差不到五分之一格
    private static func agrees(_ a: PartsGridCalibration, _ b: PartsGridCalibration, over rect: CGRect) -> Bool {
        // 格距差一点点，铺过去也可能差出整整一格，那时两头的格线照样对得上，中间是错开的
        guard abs(a.cellWidth - b.cellWidth) * rect.width < a.cellWidth * a.cellWidth * 0.2,
              abs(a.cellHeight - b.cellHeight) * rect.height < a.cellHeight * a.cellHeight * 0.2 else { return false }
        return [rect.minX, rect.maxX].allSatisfy { x in
            let line = a.snappedX(x)
            return abs(b.snappedX(line) - line) < a.cellWidth * 0.2
        } && [rect.minY, rect.maxY].allSatisfy { y in
            let line = a.snappedY(y)
            return abs(b.snappedY(line) - line) < a.cellHeight * 0.2
        }
    }

    // MARK: - 切零件

    /// 上次切好、这次没动过的区，零件原样拿来用
    private func keepExisting() {
        for (index, block) in keptBlocks.enumerated() where blocks.contains(block) && cutouts[block.id] == nil {
            // 前面有区改过、还没重切就退出了，理由同 `recutRestored`
            guard !keptBlocks[..<index].contains(where: { !blocks.contains($0) && $0.rect.intersects(block.rect) }) else { continue }
            let members = keptParts.filter { part in keptBlocks.first { $0.contains(part) }?.id == block.id }
            guard !members.isEmpty else { continue }
            cutouts[block.id] = Cutout(block: block, found: members, restored: true)
        }
        resolveOverlaps()
    }

    /// 区变了就重切那一个。推格线、点加减号会连着变好几次，停下来再切。
    private func cutChanged() async {
        try? await Task.sleep(for: .milliseconds(300))
        for block in blocks where block.calibration != nil && cutouts[block.id]?.block != block {
            // 正在重新量这个区的格子，量完再切，不然白切一遍
            guard !Task.isCancelled, !measuring else { return }
            let source = work, limit = roi, index = page
            let found = await Task.detached(priority: .userInitiated) {
                PartsSheetGrid.extract(work: source, block: block, within: limit, page: index)
            }.value
            guard !Task.isCancelled else { return }
            surveys[block.id] = found.cells
            // 形状没变的零件还用原来那份：名字、颜色、摆放都跟着它。
            // 清单里改过形状的不算，上次切的那份还是改之前的样子，不能拿它的 id 冒充
            let listed = Set(keptParts.map(\.id))
            let known = keptParts + (cutouts[block.id]?.found.filter { !listed.contains($0.id) } ?? [])
            recutRestored(after: block.id)
            cutouts[block.id] = Cutout(
                block: block,
                found: found.parts.map { part in known.first { Self.isSame($0, part) } ?? part },
                singles: found.singles
            )
            resolveOverlaps()
        }
    }

    /// 这个区改了或者删了：排在它后面、跟它原来的框叠着、又是从存档拿回来的区要重切。
    /// 存档里没有它们让给这个区的零件，不重切就两边都没有了。
    private func recutRestored(after id: UUID) {
        guard let old = cutouts[id]?.block.rect, let index = blocks.firstIndex(where: { $0.id == id }) else { return }
        for later in blocks[(index + 1)...] {
            if let cutout = cutouts[later.id], cutout.restored, cutout.block.rect.intersects(old) { cutouts[later.id] = nil }
        }
    }

    /// 两个区圈得叠在一起时，零件归先圈的那个。哪个区变了都要重算：前面的区缩小了，
    /// 让出来的零件得回到后面的区里。
    private func resolveOverlaps() {
        var earlier: [BeadPart] = []
        for block in blocks {
            guard var cutout = cutouts[block.id] else { continue }
            cutout.parts = cutout.found.filter { part in !earlier.contains { Self.overlaps($0, part) } }
            cutout.runs = cutout.parts.map(Self.runs)
            cutouts[block.id] = cutout
            earlier += cutout.parts
        }
    }

    /// 是不是同一个零件：占的格子一样，位置也一样
    private static func isSame(_ a: BeadPart, _ b: BeadPart) -> Bool {
        guard let ra = a.gridRect, let rb = b.gridRect, a.beadMask == b.beadMask, a.cols > 0, a.rows > 0 else { return false }
        return abs(ra.minX - rb.minX) < ra.width / CGFloat(a.cols) * 0.1
            && abs(ra.minY - rb.minY) < ra.height / CGFloat(a.rows) * 0.1
            && abs(ra.width - rb.width) < ra.width / CGFloat(a.cols) * 0.1
            && abs(ra.height - rb.height) < ra.height / CGFloat(a.rows) * 0.1
    }

    /// 两个零件的豆子叠在一起（不是框叠在一起：圆环里套着小零件是正常的）
    private static func overlaps(_ a: BeadPart, _ b: BeadPart) -> Bool {
        guard a.bounds.intersects(b.bounds) else { return false }
        return runs(b).contains { a.hasMaskedBead(at: CGPoint(x: $0.midX, y: $0.midY)) }
    }

    private static func runs(_ part: BeadPart) -> [CGRect] {
        guard let mask = part.maskCells else { return [part.bounds] }
        var result: [CGRect] = []
        for r in mask.indices {
            var c = 0
            while c < mask[r].count {
                guard mask[r][c] == BeadPart.maskBead else { c += 1; continue }
                let start = c
                while c < mask[r].count, mask[r][c] == BeadPart.maskBead { c += 1 }
                result.append(part.cellRect(row: r, col: start).union(part.cellRect(row: r, col: c - 1)))
            }
        }
        return result
    }
}
