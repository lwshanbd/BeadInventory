//
//  AssemblyReferencePane.swift
//  BeadInventory
//
//  组装那一屏摆在图纸旁边的「组装图」：画手另发的爆炸图、成品图、说明书截图。
//
//  图纸只说每个零件长什么样，零件之间怎么拼到一起画在组装图上。用户原来得切到相册里看，
//  看完再切回来找零件，所以把它跟图纸摆在同一屏。
//
//  组装图上的细节很小（插槽、箭头、编号），缩在半屏里看不清：栏里可以直接双指放大，
//  也可以全屏看。
//

import SwiftUI
import UIKit

struct AssemblyReferencePane: View {
    let image: UIImage
    let onReplace: () -> Void
    let onDelete: () -> Void
    let onCollapse: () -> Void

    @State private var showsFullScreen = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Menu {
                    Button(action: onReplace) { Label("更换", systemImage: "photo") }
                    Button(role: .destructive, action: onDelete) { Label("删除", systemImage: "trash") }
                } label: {
                    HStack(spacing: 4) {
                        Text("组装图").font(.subheadline.weight(.medium))
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                    }
                    .frame(height: 40)
                    .contentShape(Rectangle())
                }
                Spacer(minLength: 0)
                iconButton("arrow.up.left.and.arrow.down.right", label: "全屏查看") { showsFullScreen = true }
                iconButton("xmark", label: "收起", action: onCollapse)
            }
            .padding(.leading, Theme.Spacing.md)
            .background(Theme.ColorToken.Surface.elevated, ignoresSafeAreaEdges: [])

            ZoomableImageView(image: image)
                .background(Theme.ColorToken.Surface.subtle, ignoresSafeAreaEdges: [])
                .clipped()
        }
        .fullScreenCover(isPresented: $showsFullScreen) {
            AssemblyReferenceFullScreen(image: image)
        }
    }

    private func iconButton(_ name: String, label: LocalizedStringKey,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.footnote.weight(.semibold))
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }
}

private struct AssemblyReferenceFullScreen: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZoomableImageView(image: image)
                .ignoresSafeArea(edges: .bottom)
                .background(Theme.ColorToken.Surface.subtle)
                .navigationTitle("组装图")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("关闭") { dismiss() }
                    }
                }
        }
    }
}

// MARK: - 可缩放的图

/// 双指缩放、拖动、双击放大 / 还原。
///
/// 用 `UIScrollView`：这里只看图，不用在图上点选，系统那套捏合跟手、惯性和回弹都是现成的。
private struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ZoomingScrollView { ZoomingScrollView() }

    func updateUIView(_ view: ZoomingScrollView, context: Context) { view.show(image) }

    final class ZoomingScrollView: UIScrollView, UIScrollViewDelegate {
        private let imageView = UIImageView()
        /// 上一次按多大的地方摆的图。变了（转屏、换了排法）就重新摆。
        private var fittedBounds: CGSize = .zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            delegate = self
            backgroundColor = .clear
            showsHorizontalScrollIndicator = false
            showsVerticalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            minimumZoomScale = 1
            addSubview(imageView)

            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
            doubleTap.numberOfTapsRequired = 2
            addGestureRecognizer(doubleTap)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func show(_ image: UIImage) {
            guard imageView.image !== image else { return }
            imageView.image = image
            fittedBounds = .zero
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // 缩放和拖动也会走到这里，只有地方的大小变了才重新摆
            if bounds.size != fittedBounds { fit() }
            center()
        }

        private func fit() {
            guard let size = imageView.image?.size, size.width > 0, size.height > 0,
                  bounds.width > 0, bounds.height > 0 else { return }
            fittedBounds = bounds.size
            zoomScale = 1
            let scale = min(bounds.width / size.width, bounds.height / size.height)
            let fitted = CGSize(width: size.width * scale, height: size.height * scale)
            imageView.frame = CGRect(origin: .zero, size: fitted)
            contentSize = fitted
            // 长条图缩进来会特别小，至少要能放大到图上一个像素占一个点
            maximumZoomScale = max(6, 1 / scale)
        }

        /// 图比可视区小时居中
        private func center() {
            let x = max(0, (bounds.width - imageView.frame.width) / 2)
            let y = max(0, (bounds.height - imageView.frame.height) / 2)
            let inset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
            guard contentInset != inset else { return }
            contentInset = inset
            if x > 0 { contentOffset.x = -x }
            if y > 0 { contentOffset.y = -y }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

        @objc private func handleDoubleTap(_ tap: UITapGestureRecognizer) {
            guard zoomScale <= 1.01 else { return setZoomScale(1, animated: true) }
            let target = min(3, maximumZoomScale)
            let point = tap.location(in: imageView)
            let size = CGSize(width: bounds.width / target, height: bounds.height / target)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                            width: size.width, height: size.height), animated: true)
        }
    }
}
