//
//  ProjectImageEncoderTests.swift
//  BeadInventoryTests
//
//  图片重新压缩后写回原处，压坏了找不回来：不能越压越大，不能丢方向和透明，也不能反复压。
//

import XCTest
import UIKit
@testable import BeadInventory

final class ProjectImageEncoderTests: XCTestCase {

    // MARK: - 夹具

    /// 造一张「拼豆图纸」形态的图：rows×cols 个纯色格 + 深色网格线。
    /// 这是 App 的真实输入形态（用户上传的图纸大多是这种合成图），
    /// 也是 JPEG 最不擅长的形态（纯色块边界会 ringing）—— 故意选最难的。
    private func makePatternImage(
        longEdge: Int,
        rows: Int,
        cols: Int,
        palette: [UIColor]
    ) -> UIImage {
        let width = longEdge
        let height = Int(Double(longEdge) * Double(rows) / Double(cols))
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: width, height: height), format: format
        )
        return renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let cellW = Double(width) / Double(cols)
            let cellH = Double(height) / Double(rows)
            for r in 0..<rows {
                for c in 0..<cols {
                    // 确定性取色，保证两次构造完全一致
                    palette[(r * cols + c) % palette.count].setFill()
                    ctx.fill(CGRect(x: Double(c) * cellW, y: Double(r) * cellH,
                                    width: cellW, height: cellH))
                }
            }
            // 网格线 —— 真实图纸都有，且是 JPEG ringing 的主要来源
            UIColor(white: 0.25, alpha: 1).setStroke()
            let path = UIBezierPath()
            path.lineWidth = 1
            for c in 0...cols {
                let x = Double(c) * cellW
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: Double(height)))
            }
            for r in 0...rows {
                let y = Double(r) * cellH
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: Double(width), y: y))
            }
            path.stroke()
        }
    }

    /// 造一张「实拍拼豆成品照」形态的图：格子仍是调色板色，但每像素叠加确定性噪声
    /// （模拟传感器噪声 / 豆子表面纹理 / 光照不均）。
    ///
    /// 这才是真正把库撑爆的那类图：用户数据 2400px / 13 MB ≈ 2.2 字节每像素，
    /// 纯色块合成图不可能到这个密度，只有照片型内容才会。噪声让 deflate 失效（PNG 巨大），
    /// 但 DCT 仍能压（JPEG 小）—— 正是本次修复的目标形态。
    private func makeNoisyPatternImage(
        longEdge: Int,
        rows: Int,
        cols: Int,
        palette: [UIColor],
        jitter: Int = 26
    ) -> UIImage {
        let width = longEdge
        let height = Int(Double(longEdge) * Double(rows) / Double(cols))
        var buffer = [UInt8](repeating: 0, count: width * height * 4)

        // 调色板取 RGB 分量
        let rgb: [(UInt8, UInt8, UInt8)] = palette.map { color in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            return (UInt8(r * 255), UInt8(g * 255), UInt8(b * 255))
        }

        // 确定性 LCG —— 测试必须可复现，不能用 arc4random
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func next() -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) & 0xFF)
        }

        let cellW = Double(width) / Double(cols)
        let cellH = Double(height) / Double(rows)
        for y in 0..<height {
            let row = min(Int(Double(y) / cellH), rows - 1)
            let onHLine = abs(Double(y).truncatingRemainder(dividingBy: cellH)) < 1
            for x in 0..<width {
                let col = min(Int(Double(x) / cellW), cols - 1)
                let onVLine = abs(Double(x).truncatingRemainder(dividingBy: cellW)) < 1
                let base = rgb[(row * cols + col) % rgb.count]
                let idx = (y * width + x) * 4
                if onHLine || onVLine {
                    buffer[idx] = 64; buffer[idx + 1] = 64; buffer[idx + 2] = 64
                } else {
                    let n = next() % (jitter * 2 + 1) - jitter
                    buffer[idx] = UInt8(clamping: Int(base.0) + n)
                    buffer[idx + 1] = UInt8(clamping: Int(base.1) + n)
                    buffer[idx + 2] = UInt8(clamping: Int(base.2) + n)
                }
                buffer[idx + 3] = 255
            }
        }

        let cs = CGColorSpaceCreateDeviceRGB()
        let provider = CGDataProvider(data: Data(buffer) as CFData)!
        let cg = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        return UIImage(cgImage: cg)
    }

    /// **真有透明像素**且 PNG 必然超预算的夹具。
    ///
    /// 图里没有真透明的像素、或者 PNG 本来就不大，都试不出「把透明压没了」。
    /// 这个夹具两条都满足：左半完全透明，噪声让 PNG 到 ~4.8 MB 稳超预算。
    private func makeTransparentOverBudgetImage(longEdge: Int = 2400) -> UIImage {
        let w = longEdge, h = longEdge
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        var seed: UInt64 = 0x243F6A8885A308D3
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let n = UInt8((seed >> 33) & 0xFF)
                let a: UInt8 = x < w / 2 ? 0 : 255          // 左半完全透明
                // premultipliedLast：透明区的颜色分量必须是 0
                buf[i] = a == 0 ? 0 : n
                buf[i + 1] = a == 0 ? 0 : (n &+ 40)
                buf[i + 2] = a == 0 ? 0 : (n &+ 80)
                buf[i + 3] = a
            }
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        let provider = CGDataProvider(data: Data(buf) as CFData)!
        let cg = CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: w * 4, space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        return UIImage(cgImage: cg)
    }

    /// 调色板 + 与之对应的 BeadColor 表，色号就是十六进制本身，方便断言。
    private func makePalette() -> (colors: [UIColor], beads: [BeadColor]) {
        let hexes = ["FFFFFF", "E8112D", "1B5FAA", "F4C400", "1E8A3C",
                     "000000", "F08CAE", "7A4EA3", "F5811F", "8C6239"]
        let ui = hexes.map { hex -> UIColor in
            let v = UInt32(hex, radix: 16)!
            return UIColor(red: CGFloat((v >> 16) & 0xFF) / 255,
                           green: CGFloat((v >> 8) & 0xFF) / 255,
                           blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        let beads = hexes.map { BeadColor(colorHex: $0, mardCode: $0) }
        return (ui, beads)
    }

    // MARK: - 1. 体积

    /// **回归钉**：纯色块合成图纸 PNG 本来就压得极好（2400px 的 100×100 色块图只有 ~228 KB），
    /// 同一张图 JPEG 0.92 反而要 ~1 MB。编码器早期版本无脑上 JPEG，会把这批用户的图
    /// 放大 4-5 倍 —— 修崩溃的过程中把一部分人搞得更糟。编码器必须两种都试、取小的。
    func test_encode_does_not_inflate_flat_pattern_chart() throws {
        let (palette, _) = makePalette()
        let image = makePatternImage(longEdge: 2400, rows: 100, cols: 100, palette: palette)

        let pngBytes = try XCTUnwrap(image.pngData()).count
        let result = try XCTUnwrap(ProjectImageEncoder.encodeResult(image))

        print("[encoder] flat 2400px  PNG=\(pngBytes)B  encoded=\(result.data.count)B  lossless=\(result.usedLossless)")

        XCTAssertLessThanOrEqual(
            result.data.count, pngBytes,
            "纯色块图纸被编码器放大了 —— 这类图必须原样走 PNG"
        )
        XCTAssertTrue(result.usedLossless, "PNG 已经够小时必须选无损分支，不该白白牺牲画质")
    }

    /// 分辨率必须原样保留 —— 拼图模式的网格识别依赖它，这是 `730cd29` 当初改动里**对**的那半。
    func test_encode_preserves_pixel_dimensions_under_cap() throws {
        let (palette, _) = makePalette()
        let image = makePatternImage(longEdge: 2400, rows: 60, cols: 60, palette: palette)
        let encoded = try XCTUnwrap(ProjectImageEncoder.encode(image))
        let decoded = try XCTUnwrap(UIImage(data: encoded))

        XCTAssertEqual(decoded.size.width, image.size.width, accuracy: 1)
        XCTAssertEqual(decoded.size.height, image.size.height, accuracy: 1)
    }

    // MARK: - 1b. 方向 / alpha（双审 C1：会让整个修复对相机照片失效）

    /// **回归钉。** 早期实现里 `renderToCGImage` 硬编码 `format.opaque = false`，
    /// 产物一律带 alpha 通道，而带 alpha 就禁用 JPEG 分支 —— 于是**任何 orientation
    /// 不是 `.up` 的图都只剩 PNG 阶梯**，永远进不了预算。
    ///
    /// iPhone 相机照片的 orientation 就是 `.right`，也就是说最常见的输入路径产出的东西
    /// 比修复前更糟：同样的无损 PNG 体积 + 额外掉到 1600px。实测 4,318,567B vs 1,429,323B。
    /// 更要命的是 4.3MB 高于 `compactionThresholdBytes`，这类行**永远不收敛**。
    func test_rotated_photo_is_not_forced_down_the_lossless_path() throws {
        let (palette, _) = makePalette()
        let upright = makeNoisyPatternImage(longEdge: 2400, rows: 100, cols: 100, palette: palette)
        let cg = try XCTUnwrap(upright.cgImage)

        let uprightResult = try XCTUnwrap(ProjectImageEncoder.encodeResult(upright))

        for orientation: UIImage.Orientation in [.right, .left, .down, .upMirrored] {
            let rotated = UIImage(cgImage: cg, scale: 1, orientation: orientation)
            let result = try XCTUnwrap(ProjectImageEncoder.encodeResult(rotated))

            XCTAssertFalse(
                result.usedLossless,
                "orientation=\(orientation.rawValue) 被逼进无损分支 —— 相机照片就是 .right，"
                + "这条一旦回归，修复对大多数用户直接失效"
            )
            XCTAssertLessThan(
                result.data.count, ProjectImageEncoder.compactionThresholdBytes,
                "orientation=\(orientation.rawValue) 输出 \(result.data.count)B 高于扫描阈值 → 迁移不收敛"
            )
            // 跟正立版本应该在同一个量级（±50%），不该出现数倍差异
            XCTAssertLessThan(
                Double(result.data.count), Double(uprightResult.data.count) * 1.5,
                "orientation=\(orientation.rawValue) 比正立版本大太多：\(result.data.count) vs \(uprightResult.data.count)"
            )
        }
    }

    /// 裁剪路径同样中招：`ImageCropView.normalizeImageOrientation` 用
    /// `UIGraphicsBeginImageContextWithOptions(size, false, scale)`（`opaque: false`），
    /// 产物带 alpha 通道但没有真正的透明度。
    func test_cropped_opaque_image_still_takes_the_lossy_path() throws {
        let (palette, _) = makePalette()
        let source = makeNoisyPatternImage(longEdge: 2400, rows: 100, cols: 100, palette: palette)

        // 复刻裁剪路径的产物形态：opaque=false 的 renderer 输出
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: source.size, format: format)
        let cropped = renderer.image { _ in
            source.draw(in: CGRect(origin: .zero, size: source.size))
        }
        XCTAssertTrue(
            cropped.cgImage.map { img -> Bool in
                let a = img.alphaInfo
                return a == .premultipliedFirst || a == .premultipliedLast || a == .first || a == .last
            } ?? false,
            "夹具前提：裁剪产物确实带 alpha 通道，否则这个测试没在测该测的东西"
        )

        let result = try XCTUnwrap(ProjectImageEncoder.encodeResult(cropped))
        XCTAssertLessThan(
            result.data.count, ProjectImageEncoder.compactionThresholdBytes,
            "裁剪过的不透明照片没能压到阈值下方（\(result.data.count)B），迁移不收敛"
        )
    }

    /// 反向守卫：**真的**有透明像素的图必须仍然走无损分支，不能被压平。
    /// 上面两条是「别把不透明图误判成透明」，这条防止修过头。
    ///
    /// 这条是双审在 round 2 抓出来的真 bug 的回归钉：`containsTransparency` 里
    /// alpha 缓冲预填了 255，而 `CGContext.draw` 是 source-over 合成 ——
    /// `dst = src + 1·(1−src) = 1` 恒不透明，函数结构上不可能返回 true。
    /// 后果是**任何透明图都被 JPEG 压平，不可逆，而且迁移器会在后台自动对存量图执行**。
    func test_genuinely_transparent_image_still_uses_lossless() throws {
        let image = makeTransparentOverBudgetImage()

        // 前提：必须超预算，否则第一次 PNG 尝试就返回了，alpha 闸门根本不参与
        let pngBytes = try XCTUnwrap(image.pngData()).count
        XCTAssertGreaterThan(
            pngBytes, ProjectImageEncoder.targetByteBudget,
            "夹具没超预算，alpha 闸门不会被求值 —— 这个测试就什么都没测"
        )

        let result = try XCTUnwrap(ProjectImageEncoder.encodeResult(image))
        XCTAssertTrue(
            result.usedLossless,
            "真带透明像素的图被压成了有损格式（\(result.data.count)B）—— 透明度不可逆丢失"
        )

        // 解码回来 alpha 通道必须还在
        let decoded = try XCTUnwrap(UIImage(data: result.data)?.cgImage)
        let alpha = decoded.alphaInfo
        XCTAssertTrue(
            alpha == .first || alpha == .last
                || alpha == .premultipliedFirst || alpha == .premultipliedLast,
            "重编码后 alpha 通道没了，alphaInfo=\(alpha.rawValue)"
        )
    }

    /// 迁移路径同样要认得透明 —— 存量老图走的是 `recompress`（从 Data 解码），
    /// 与写入路径是两条独立的判定链路。
    func test_recompress_preserves_transparency() throws {
        let png = try XCTUnwrap(makeTransparentOverBudgetImage().pngData())
        XCTAssertGreaterThan(png.count, ProjectImageEncoder.compactionThresholdBytes,
                             "夹具必须超扫描阈值，否则 recompress 直接返回 nil")

        guard let result = ProjectImageEncoder.recompress(png) else {
            return   // 压不下去 → 原样保留，也是安全的
        }
        XCTAssertTrue(
            result.usedLossless,
            "迁移器把用户的透明图压成了有损格式 —— 这是后台自动执行的不可逆数据破坏"
        )
        let decoded = try XCTUnwrap(UIImage(data: result.data)?.cgImage)
        let alpha = decoded.alphaInfo
        XCTAssertTrue(
            alpha == .first || alpha == .last
                || alpha == .premultipliedFirst || alpha == .premultipliedLast,
            "recompress 后 alpha 通道没了，alphaInfo=\(alpha.rawValue)"
        )
    }

    // MARK: - 3. 收敛性（迁移必须停得下来）

    /// 重编码结果必须落在扫描阈值下方，否则迁移器会把同一行反复选中重写 —— 那就是
    /// 又一次 68 GB 写放大，只是换了个触发器。
    func test_recompress_output_is_below_scan_threshold_and_is_idempotent() throws {
        let (palette, _) = makePalette()
        let image = makeNoisyPatternImage(longEdge: 2400, rows: 100, cols: 100, palette: palette)
        let pngData = try XCTUnwrap(image.pngData())

        let first = try XCTUnwrap(ProjectImageEncoder.recompress(pngData))
        XCTAssertLessThan(
            first.data.count, ProjectImageEncoder.compactionThresholdBytes,
            "重编码结果仍在扫描阈值之上 → 迁移不收敛"
        )
        XCTAssertNil(
            ProjectImageEncoder.recompress(first.data),
            "对已经够小的字节再次 recompress 必须返回 nil（不做无谓重写）"
        )
    }
}
