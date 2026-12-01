import CoreGraphics
import SwiftUI
import UIKit

/// 零拷贝 CALayer 预览通道：
/// 后台线程完成 CoreGraphics 离屏渲染后，直接把 `CGImage` 交给 `CALayer.contents` 提交到 GPU 合成器，
/// 完全绕开 SwiftUI `Image` 重建与视图树 diff，保证列表/首页滚动稳定 60–120 FPS 零掉帧。
@MainActor
final class HUDPreviewSurfaceHub {
    private final class WeakHost {
        weak var view: HUDLayerHostView?
        init(_ view: HUDLayerHostView) { self.view = view }
    }

    private var hosts: [WeakHost] = []
    private var latestImage: CGImage?

    func register(_ host: HUDLayerHostView) {
        hosts.removeAll { $0.view == nil || $0.view === host }
        hosts.append(WeakHost(host))
        if let latestImage {
            host.display(latestImage)
        }
    }

    func unregister(_ host: HUDLayerHostView) {
        hosts.removeAll { $0.view == nil || $0.view === host }
    }

    var hasVisibleSurface: Bool {
        hosts.contains { $0.view?.window != nil }
    }

    func present(_ image: CGImage) {
        latestImage = image
        hosts.removeAll { $0.view == nil }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for entry in hosts {
            entry.view?.display(image)
        }
        CATransaction.commit()
    }
}

final class HUDLayerHostView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        layer.contentsGravity = .resizeAspect
        layer.magnificationFilter = .linear
        layer.minificationFilter = .trilinear
        isOpaque = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func display(_ image: CGImage) {
        layer.contents = image
    }
}

struct HUDCanvasView: UIViewRepresentable {
    let hub: HUDPreviewSurfaceHub

    func makeUIView(context: Context) -> HUDLayerHostView {
        let view = HUDLayerHostView()
        hub.register(view)
        return view
    }

    func updateUIView(_ uiView: HUDLayerHostView, context: Context) {
        hub.register(uiView)
    }

    static func dismantleUIView(_ uiView: HUDLayerHostView, coordinator: ()) {
        // 自动通过弱引用清理
    }
}
