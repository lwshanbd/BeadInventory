//
//  PatternWatermark.swift
//  BeadInventory
//
//  网站图纸的水印：把下载者的 QQ 号淡淡地铺满画面，截图传出去能看出是谁的。
//
//  QQ 号记在图纸数据里（`BeadPartsSheet.ownerQQ`），`PartsSheetFlowView` 把它放进环境，
//  要盖水印的地方加一句 `.patternWatermark()`。用户自己扫描的图纸没有 QQ 号，什么都不画。
//
//  只盖画着图纸的那一块，不盖按钮和文字。图纸图片本身已经印了水印（见 `PatternSheetRenderer`），
//  直接显示整张图纸的地方不用再盖一层。
//
//  外接显示器和投影仪不盖：那是照着往板上摆豆子的，多出来的字会干扰。
//

import SwiftUI

private struct PatternOwnerQQKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// 当前这份图纸是谁从网站下载的。nil = 不是网站图纸。
    var patternOwnerQQ: String? {
        get { self[PatternOwnerQQKey.self] }
        set { self[PatternOwnerQQKey.self] = newValue }
    }
}

extension View {
    func patternWatermark() -> some View { modifier(PatternWatermarkModifier()) }
}

private struct PatternWatermarkModifier: ViewModifier {
    @Environment(\.patternOwnerQQ) private var ownerQQ

    func body(content: Content) -> some View {
        content.overlay {
            if let ownerQQ {
                PatternWatermark(text: "QQ \(ownerQQ)")
            }
        }
    }
}

private struct PatternWatermark: View {
    let text: String

    var body: some View {
        Canvas { context, size in
            // 中灰：深浅底色上都看得出来，又不改变豆子的颜色倾向
            let label = context.resolve(
                Text(verbatim: text).font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(white: 0.5).opacity(0.18))
            )
            let step = CGSize(width: label.measure(in: size).width + 44, height: 78)
            let reach = hypot(size.width, size.height) / 2
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.rotate(by: .degrees(-24))
            for (index, y) in stride(from: -reach, through: reach, by: step.height).enumerated() {
                let shift = index.isMultiple(of: 2) ? 0 : step.width / 2
                for x in stride(from: -reach - shift, through: reach, by: step.width) {
                    context.draw(label, at: CGPoint(x: x, y: y))
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
