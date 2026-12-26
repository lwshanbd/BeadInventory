//
//  PartsSpaceView.swift
//  BeadInventory
//
//  网站图纸的 3D 视图：每个零件摆在作者给它的立体位置上，可以转着看它挨着谁、插在哪儿。
//
//  网站数据里的位置**本来就是散开的**（作者建模时就拆开了），没有「装好之后」的位置，
//  所以这里只能在原来的位置上再拉开，合不拢。
//
//  格子内容读的是零件现在的 `cells`，用户改过的色号这里也跟着变。
//

import SwiftUI
import SceneKit

struct PartsSpaceView: View {
    let parts: [BeadPart]
    let boards: [PartsBoard]
    /// `PartCellFill.groupKey` → 颜色，跟拼豆板上用的是同一份
    let colors: [String: Color]

    @Environment(\.dismiss) private var dismiss
    @State private var spacing = 10.0
    @State private var selection: UUID?
    @State private var resetToken = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                PartsSceneView(parts: parts, colors: colors, spacing: spacing,
                               selection: $selection, resetToken: resetToken)
                    .patternWatermark()
                    .ignoresSafeArea(edges: .horizontal)
                Divider()
                panel
            }
            .background(Theme.ColorToken.Surface.subtle)
            .navigationTitle("3D 视图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { resetToken += 1 } label: { Image(systemName: "arrow.counterclockwise") }
                        .accessibilityLabel("还原视角")
                }
            }
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack {
                if let index = parts.firstIndex(where: { $0.id == selection }) {
                    Text(parts[index].displayName(order: index)).font(.headline)
                    Text(boardText(for: parts[index].id))
                        .font(.headline)
                        .foregroundStyle(Theme.ColorToken.Morandi.mauve)
                    Spacer()
                    Button("取消选中") { selection = nil }.font(.subheadline)
                } else {
                    Text("点按零件查看它在哪块板上")
                        .font(.subheadline)
                        .foregroundStyle(Theme.ColorToken.Text.secondary)
                    Spacer()
                }
            }
            .frame(minHeight: 28)
            HStack(spacing: Theme.Spacing.md) {
                Text("零件间距").font(.subheadline)
                Slider(value: $spacing, in: 0...30)
                    .tint(Theme.ColorToken.Fill.mauve)
                    .accessibilityLabel("零件间距")
            }
        }
        .padding()
        .background(.regularMaterial)
    }

    private func boardText(for id: UUID) -> String {
        let spots = boards.indices.filter { boards[$0].placements.contains { $0.partId == id } }
        return spots.isEmpty
            ? String(localized: "未排到拼豆板上")
            : spots.map { String(localized: "板 \($0 + 1)") }.joined(separator: "、")
    }
}

// MARK: - 场景

private struct PartsSceneView: UIViewRepresentable {
    let parts: [BeadPart]
    let colors: [String: Color]
    let spacing: Double
    @Binding var selection: UUID?
    let resetToken: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.allowsCameraControl = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.scene = context.coordinator.makeScene(parts: parts, colors: colors, spacing: spacing)
        context.coordinator.resetCamera(of: view)
        view.addGestureRecognizer(UITapGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.tapped(_:))))
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onSelect = { selection = $0 }
        coordinator.spread(to: spacing)
        coordinator.highlight(selection)
        if coordinator.resetToken != resetToken {
            coordinator.resetToken = resetToken
            coordinator.resetCamera(of: view)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var onSelect: (UUID?) -> Void = { _ in }
        var resetToken = 0
        private var pieces: [(id: UUID, node: SCNNode, push: SCNVector3)] = []
        private var center = SCNVector3Zero
        private var radius: Float = 100
        private var selected: UUID?

        func makeScene(parts: [BeadPart], colors: [String: Color], spacing: Double) -> SCNScene {
            let scene = SCNScene()
            let builder = PartMeshBuilder(colors: colors)
            for part in parts {
                guard let space = part.space, let geometry = builder.geometry(of: part, in: space) else { continue }
                let node = SCNNode(geometry: geometry)
                node.name = part.id.uuidString
                scene.rootNode.addChildNode(node)
                let push = PartMeshBuilder.sceneVector(space.push) * Float(space.level)
                pieces.append((part.id, node, SCNVector3(push)))
            }
            spread(to: spacing)
            let (sphereCenter, sphereRadius) = scene.rootNode.boundingSphere
            center = sphereCenter
            radius = max(sphereRadius, 1)
            return scene
        }

        func spread(to spacing: Double) {
            let s = Float(spacing)
            for piece in pieces {
                piece.node.position = SCNVector3(piece.push.x * s, piece.push.y * s, piece.push.z * s)
            }
        }

        func highlight(_ id: UUID?) {
            guard id != selected else { return }
            selected = id
            for piece in pieces { piece.node.opacity = id == nil || piece.id == id ? 1 : 0.12 }
        }

        /// 从正面偏右、略高处看过去，整个作品差不多占满宽度
        func resetCamera(of view: SCNView) {
            let camera = SCNCamera()
            camera.fieldOfView = 36
            // 手机竖着拿时窄的是宽
            camera.projectionDirection = .horizontal
            let distance = radius / sin(18 * .pi / 180) * 0.75
            camera.zNear = 1
            camera.zFar = Double(distance + radius * 6)
            let node = SCNNode()
            node.camera = camera
            let direction = simd_normalize(SIMD3<Float>(0.5, 0.35, 1))
            node.simdPosition = SIMD3(center) + direction * distance
            node.look(at: center)
            view.scene?.rootNode.childNodes.filter { $0.camera != nil }.forEach { $0.removeFromParentNode() }
            view.scene?.rootNode.addChildNode(node)
            view.pointOfView = node
            view.defaultCameraController.target = center
        }

        @objc func tapped(_ tap: UITapGestureRecognizer) {
            guard let view = tap.view as? SCNView else { return }
            let hits = view.hitTest(tap.location(in: view), options: [.searchMode: SCNHitTestSearchMode.closest.rawValue])
            let id = hits.first?.node.name.flatMap(UUID.init)
            onSelect(id == selected ? nil : id)
        }
    }
}

// MARK: - 把零件做成网格

/// 一颗豆子一个小方块。只画露在外面的面，几万颗豆子转起来才不卡。
private struct PartMeshBuilder {
    private var colors: [String: SIMD3<Float>] = [:]
    private let material: SCNMaterial

    /// 模型里 z 朝上、y 小的一侧是正面；SceneKit 里 y 朝上、z 大的一侧朝着人
    static func sceneVector(_ v: [Int]) -> SIMD3<Float> {
        SIMD3(Float(v[0]), Float(v[2]), Float(-v[1]))
    }

    init(colors source: [String: Color]) {
        // SceneKit 把顶点颜色当线性值，不换算的话整体发白
        func linear(_ c: CGFloat) -> Float {
            Float(c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4))
        }
        for (key, color) in source {
            var (r, g, b, a) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
            UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
            colors[key] = SIMD3(linear(r), linear(g), linear(b))
        }
        material = SCNMaterial()
        // 不打光：打了光同一个色号朝不同方向会差很多，认不出是哪个颜色。明暗直接算进顶点颜色
        material.lightingModel = .constant
        material.isDoubleSided = true
        material.diffuse.contents = Self.tile
        material.diffuse.mipFilter = .linear
        material.diffuse.maxAnisotropy = 8
    }

    /// 带一圈细边的白色方格，靠它分得清一颗一颗的豆子
    ///
    /// 不用 `UIGraphicsImageRenderer`：图里只有灰色时它会给出 Metal 不认的像素格式，一渲染就崩。
    private static let tile: CGImage? = {
        let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        let area = CGRect(x: 0, y: 0, width: 64, height: 64)
        context?.setFillColor(red: 0.55, green: 0.55, blue: 0.55, alpha: 1)
        context?.fill(area)
        context?.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context?.fill(area.insetBy(dx: 3, dy: 3))
        return context?.makeImage()
    }()

    func geometry(of part: BeadPart, in space: PartSpace) -> SCNGeometry? {
        let origin = Self.sceneVector(space.origin)
        let right = Self.sceneVector(space.right), down = Self.sceneVector(space.down)
        let depth = simd_cross(right, down)
        var vertices: [SCNVector3] = []
        var tints: [Float] = []
        var uvs: [CGPoint] = []
        var indices: [Int32] = []

        func isBead(_ row: Int, _ col: Int) -> Bool {
            part.cells.indices.contains(row) && part.cells[row].indices.contains(col)
                && part.cells[row][col].needsBead
        }
        func addFace(at middle: SIMD3<Float>, facing normal: SIMD3<Float>,
                     _ u: SIMD3<Float>, _ v: SIMD3<Float>, color: SIMD3<Float>) {
            let shade: Float = normal.y > 0.5 ? 1 : normal.y < -0.5 ? 0.55 : abs(normal.x) > 0.5 ? 0.7 : 0.88
            let tint = color * shade
            let base = Int32(vertices.count)
            let face = middle + normal * 0.5
            for (a, b) in [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)] as [(Float, Float)] {
                vertices.append(SCNVector3(face + u * a + v * b))
                tints += [tint.x, tint.y, tint.z]
                uvs.append(CGPoint(x: CGFloat(a + 0.5), y: CGFloat(b + 0.5)))
            }
            indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }

        for (row, line) in part.cells.enumerated() {
            for (col, cell) in line.enumerated() where cell.needsBead {
                let color = colors[cell.groupKey] ?? SIMD3(repeating: 0.5)
                let middle = origin + right * Float(col) + down * Float(row)
                addFace(at: middle, facing: depth, right, down, color: color)
                addFace(at: middle, facing: -depth, right, down, color: color)
                if !isBead(row, col - 1) { addFace(at: middle, facing: -right, down, depth, color: color) }
                if !isBead(row, col + 1) { addFace(at: middle, facing: right, down, depth, color: color) }
                if !isBead(row - 1, col) { addFace(at: middle, facing: -down, right, depth, color: color) }
                if !isBead(row + 1, col) { addFace(at: middle, facing: down, right, depth, color: color) }
            }
        }
        guard !indices.isEmpty else { return nil }

        let tintSource = SCNGeometrySource(
            data: tints.withUnsafeBytes { Data($0) }, semantic: .color, vectorCount: vertices.count,
            usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12
        )
        let geometry = SCNGeometry(
            sources: [SCNGeometrySource(vertices: vertices), tintSource, SCNGeometrySource(textureCoordinates: uvs)],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        geometry.materials = [material]
        return geometry
    }
}
