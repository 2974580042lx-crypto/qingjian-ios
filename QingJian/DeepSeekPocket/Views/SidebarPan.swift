import Observation
import SwiftUI
import UIKit

/// Pure-UIKit drawer host for 120Hz sidebar dragging with zero SwiftUI body
/// invalidations mid-gesture, lazy sidebar mounting while closed, and cached
/// shadow geometry. 1.47: the chat page steps back as the drawer opens: it shrinks
/// a little, rounds its corners and dims, all tied to the finger.
@MainActor
struct SidebarDrawerContainer<Sidebar: View, Main: View>: UIViewControllerRepresentable {
    @Binding var isOpen: Bool
    let reduceMotion: Bool
    let appearanceRaw: String
    let styleRevision: Int
    let composerExcludedHeight: CGFloat
    let sidebarBuilder: () -> Sidebar
    let main: Main

    func makeUIViewController(context: Context) -> Controller {
        Controller(
            isOpen: isOpen,
            isOpenChanged: { open in isOpen = open },
            reduceMotion: reduceMotion,
            appearanceRaw: appearanceRaw,
            composerExcludedHeight: composerExcludedHeight,
            sidebarBuilder: sidebarBuilder,
            main: main
        )
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.isOpenChanged = { open in isOpen = open }
        controller.reduceMotion = reduceMotion
        controller.composerExcludedHeight = composerExcludedHeight
        controller.sidebarBuilder = sidebarBuilder
        controller.mainHost.rootView = main
        controller.refreshIfNeeded(
            targetOpen: isOpen,
            appearanceRaw: appearanceRaw,
            styleRevision: styleRevision
        )
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.detachWindowPan()
    }

    @MainActor
    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        let mainHost: UIHostingController<Main>
        private var sidebarHost: UIHostingController<Sidebar>?
        var sidebarBuilder: () -> Sidebar
        var isOpenChanged: (Bool) -> Void
        var reduceMotion: Bool { didSet { if oldValue != reduceMotion && isViewLoaded { applyProgress(currentOpen ? 1 : 0, revealed: currentOpen) } } }
        var composerExcludedHeight: CGFloat

        private var currentOpen: Bool
        private var appearanceRaw: String
        private var styleRevision: Int = -1
        private var isDragging = false
        private var dragStartOpen = false
        private var dragStartFraction: CGFloat = 0
        private var touchStart: CGPoint?
        private weak var gestureWindow: UIWindow?
        private let tracesPan = ProcessInfo.processInfo.arguments.contains("--trace-sidebar-pan")
        private var panTrace: [String] = []

        private func trace(_ message: @autoclosure () -> String) {
            guard tracesPan else { return }
            panTrace.append(message())
            if panTrace.count > 15 { panTrace.removeFirst() }
            view.window?.accessibilityIdentifier = panTrace.joined(separator: " / ")
        }

        fileprivate func detachWindowPan() {
            gestureWindow?.removeGestureRecognizer(pan)
            gestureWindow = nil
        }
        private func attachWindowPan() {
            guard let window = view.window, gestureWindow !== window else { return }
            detachWindowPan()
            gestureWindow = window
            window.addGestureRecognizer(pan)
            trace("mounted")
        }
        private var hasLaidOut = false
        private var lastBoundsSize: CGSize = .zero
        private var lastShadowCornerRadius: CGFloat = -1
        private var lastShadowSize: CGSize = .zero

        private let backContainerView = UIView()
        private let frontShadowView = UIView()
        private let frontClipView = UIView()
        private let frontTapOverlay = UIView()
        // Darkens the page as it steps back; never takes touches.
        private let frontDimView = UIView()

        private lazy var pan: UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            recognizer.delegate = self
            recognizer.maximumNumberOfTouches = 1
            return recognizer
        }()

        private lazy var tapOverlayGesture = UITapGestureRecognizer(target: self, action: #selector(handleOverlayTap))

        init(
            isOpen: Bool,
            isOpenChanged: @escaping (Bool) -> Void,
            reduceMotion: Bool,
            appearanceRaw: String,
            composerExcludedHeight: CGFloat,
            sidebarBuilder: @escaping () -> Sidebar,
            main: Main
        ) {
            self.currentOpen = isOpen
            self.isOpenChanged = isOpenChanged
            self.reduceMotion = reduceMotion
            self.appearanceRaw = appearanceRaw
            self.composerExcludedHeight = composerExcludedHeight
            self.sidebarBuilder = sidebarBuilder
            self.mainHost = UIHostingController(rootView: main)
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override func viewDidLoad() {
            super.viewDidLoad()

            backContainerView.clipsToBounds = true
            backContainerView.layer.cornerCurve = .continuous
            backContainerView.alpha = 0
            view.addSubview(backContainerView)

            frontShadowView.backgroundColor = .clear
            frontShadowView.layer.shadowColor = UIColor.black.cgColor
            frontShadowView.layer.shadowRadius = 18
            frontShadowView.layer.shadowOffset = CGSize(width: -4, height: 0)
            frontShadowView.layer.shadowOpacity = 0
            view.addSubview(frontShadowView)

            frontClipView.clipsToBounds = true
            frontClipView.layer.cornerCurve = .continuous
            frontShadowView.addSubview(frontClipView)

            mainHost.view.backgroundColor = .clear
            addChild(mainHost)
            frontClipView.addSubview(mainHost.view)
            mainHost.didMove(toParent: self)

            frontDimView.backgroundColor = .black
            frontDimView.alpha = 0
            frontDimView.isUserInteractionEnabled = false
            frontClipView.addSubview(frontDimView)

            frontTapOverlay.backgroundColor = .clear
            frontTapOverlay.isHidden = !currentOpen
            frontTapOverlay.addGestureRecognizer(tapOverlayGesture)
            frontClipView.addSubview(frontTapOverlay)

            attachWindowPan()

            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (controller: Controller, _) in
                controller.applyThemeColors()
            }

            applyAppearanceStyle()
            applyThemeColors()
        }

        private var drawerWidth: CGFloat {
            let width = view.bounds.width > 0
                ? view.bounds.width
                : (view.window?.windowScene?.screen.bounds.width ?? 390)
            return min(width * 0.82, 360)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            attachWindowPan()
            let bounds = view.bounds
            guard bounds.width > 0, bounds.height > 0 else { return }

            let width = min(bounds.width * 0.82, 360)
            if lastBoundsSize != bounds.size {
                lastBoundsSize = bounds.size

                // Use bounds + center instead of frame so active transforms never corrupt layout.
                backContainerView.bounds = CGRect(origin: .zero, size: CGSize(width: width, height: bounds.height))
                backContainerView.center = CGPoint(x: width / 2, y: bounds.midY)
                if let sidebarView = sidebarHost?.view {
                    sidebarView.frame = backContainerView.bounds
                }

                frontShadowView.bounds = bounds
                frontShadowView.center = CGPoint(x: bounds.midX, y: bounds.midY)
                frontClipView.frame = frontShadowView.bounds
                mainHost.view.frame = frontClipView.bounds
                frontDimView.frame = frontClipView.bounds
                frontTapOverlay.frame = frontClipView.bounds
            }

            if !hasLaidOut {
                hasLaidOut = true
                if currentOpen {
                    ensureSidebarMounted()
                }
                applyProgress(currentOpen ? 1 : 0, revealed: currentOpen)
            } else if !isDragging {
                applyProgress(currentOpen ? 1 : 0, revealed: currentOpen)
            }
        }

        func refreshIfNeeded(targetOpen: Bool, appearanceRaw: String, styleRevision: Int) {
            let appearanceChanged = self.appearanceRaw != appearanceRaw
                || self.styleRevision != styleRevision
            self.appearanceRaw = appearanceRaw
            self.styleRevision = styleRevision

            if appearanceChanged {
                applyAppearanceStyle()
                applyThemeColors()
                if !isDragging {
                    applyProgress(currentOpen ? 1 : 0, revealed: currentOpen)
                }
            }

            if let sidebarHost {
                sidebarHost.rootView = sidebarBuilder()
            }

            if !isDragging && targetOpen != currentOpen {
                setOpen(targetOpen, animated: hasLaidOut)
            }
        }

        private func applyAppearanceStyle() {
            switch AppearanceMode(rawValue: appearanceRaw) ?? .system {
            case .system: overrideUserInterfaceStyle = .unspecified
            case .light: overrideUserInterfaceStyle = .light
            case .dark: overrideUserInterfaceStyle = .dark
            }
        }

        private func applyThemeColors() {
            let effectiveStyle: UIUserInterfaceStyle = overrideUserInterfaceStyle != .unspecified
                ? overrideUserInterfaceStyle
                : traitCollection.userInterfaceStyle
            let resolvedTraits = UITraitCollection(userInterfaceStyle: effectiveStyle)
            let sheetColor = UIColor(Ink.sheet)
            view.backgroundColor = sheetColor
            backContainerView.backgroundColor = sheetColor
            let borderColor = UIColor(Ink.line).resolvedColor(with: resolvedTraits).cgColor
            backContainerView.layer.borderColor = nil
            frontClipView.layer.borderColor = borderColor
        }

        private func ensureSidebarMounted() {
            guard sidebarHost == nil else { return }
            let host = UIHostingController(rootView: sidebarBuilder())
            host.view.backgroundColor = .clear
            host.view.frame = backContainerView.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addChild(host)
            backContainerView.addSubview(host.view)
            host.didMove(toParent: self)
            sidebarHost = host
        }

        private func detachSidebarIfClosed() {
            guard !currentOpen, !isDragging, let host = sidebarHost else { return }
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            sidebarHost = nil
        }

        private func updateShadowPathIfNeeded(cornerRadius: CGFloat) {
            let size = frontShadowView.bounds.size
            guard size.width > 0, size.height > 0 else { return }
            guard size != lastShadowSize || abs(cornerRadius - lastShadowCornerRadius) > 0.2 else { return }
            lastShadowSize = size
            lastShadowCornerRadius = cornerRadius
            frontShadowView.layer.shadowPath = UIBezierPath(
                roundedRect: CGRect(origin: .zero, size: size),
                cornerRadius: cornerRadius
            ).cgPath
        }

        private func applyProgress(_ progress: CGFloat, revealed: Bool) {
            let p = min(1, max(0, progress))
            let width = drawerWidth
            // The page shrinks about its centre while it slides, so it reads as stepping back.
            if reduceMotion {
                if view.subviews.last !== backContainerView { view.bringSubviewToFront(backContainerView) }
                frontShadowView.transform = .identity
                backContainerView.transform = .identity
                backContainerView.alpha = revealed ? p : 0
                frontShadowView.layer.shadowOpacity = 0
                frontClipView.layer.cornerRadius = 0
                frontClipView.layer.borderWidth = 0
                let dark = traitCollection.userInterfaceStyle == .dark || overrideUserInterfaceStyle == .dark
                frontDimView.alpha = revealed ? p * (dark ? Motion.Drawer.dimDark : Motion.Drawer.dimLight) : 0
                frontTapOverlay.isHidden = !revealed
                frontClipView.accessibilityElementsHidden = revealed
                return
            }
            if view.subviews.last !== frontShadowView { view.bringSubviewToFront(frontShadowView) }
            let depth: CGFloat = 1 - Motion.Drawer.pageShrink * p
            frontShadowView.transform = CGAffineTransform(translationX: width * p, y: 0).scaledBy(x: depth, y: depth)
            // The drawer comes in from slightly behind and a touch small, then settles.
            let sidebarScale: CGFloat = reduceMotion ? 1 : 1 - Motion.Drawer.sidebarShrink * (1 - p)
            backContainerView.transform = CGAffineTransform(translationX: -width * 0.16 * (1 - p), y: 0)
                .scaledBy(x: sidebarScale, y: sidebarScale)
            backContainerView.alpha = revealed ? min(1, max(0.01, p * 2.5)) : 0
            frontShadowView.layer.shadowOpacity = revealed ? SurfaceStyle.drawerOpacity * Float(min(1, p * 3)) : 0
            let dark = traitCollection.userInterfaceStyle == .dark || overrideUserInterfaceStyle == .dark
            frontDimView.alpha = revealed ? p * (dark ? Motion.Drawer.dimDark : Motion.Drawer.dimLight) : 0

            // Corners grow with the slide instead of snapping round at the first pixel.
            let frontRadius: CGFloat = revealed ? Radius.pageFront * min(1, p * 4) : 0
            frontClipView.layer.cornerRadius = frontRadius
            frontClipView.layer.borderWidth = revealed ? 0.5 : 0
            backContainerView.layer.cornerRadius = 0
            backContainerView.layer.borderWidth = 0
            updateShadowPathIfNeeded(cornerRadius: frontRadius)

            frontTapOverlay.isHidden = !revealed
            frontClipView.accessibilityElementsHidden = revealed
        }

        func setOpen(_ open: Bool, animated: Bool) {
            trace("set \(open)")
            currentOpen = open
            if open {
                ensureSidebarMounted()
            }
            let targetProgress: CGFloat = open ? 1 : 0
            if animated && hasLaidOut {
                UIView.animate(
                    withDuration: reduceMotion ? Motion.Appearance.duration : Motion.Drawer.duration,
                    delay: 0,
                    usingSpringWithDamping: reduceMotion ? 1 : Motion.Drawer.damping,
                    initialSpringVelocity: reduceMotion ? 0 : Motion.Drawer.velocity,
                    options: [.allowUserInteraction, .beginFromCurrentState],
                    animations: {
                        // Keep page rounded corners & shadow during the slide; snap to flat once shut.
                        self.applyProgress(targetProgress, revealed: true)
                        if !open {
                            self.backContainerView.alpha = 0
                            self.frontShadowView.layer.shadowOpacity = 0
                        }
                    },
                    completion: { _ in
                        if !self.currentOpen && !self.isDragging {
                            self.applyProgress(0, revealed: false)
                        }
                        self.detachSidebarIfClosed()
                    }
                )
            } else {
                applyProgress(targetProgress, revealed: open)
                detachSidebarIfClosed()
            }
        }

        @objc private func handleOverlayTap() {
            guard currentOpen else { return }
            isOpenChanged(false)
            setOpen(false, animated: true)
        }

        // MARK: - UIGestureRecognizerDelegate

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window = view.window, touch.window === window,
                  view.bounds.contains(touch.location(in: view)),
                  presentedViewController == nil, mainHost.presentedViewController == nil,
                  window.rootViewController?.presentedViewController == nil else {
                trace("outside or presented")
                return false
            }
            var current = touch.view
            while let candidate = current {
                if candidate is UITabBar || candidate is PhotoStackGestureHostView { return false }
                if candidate.isFirstResponder && (candidate is UITextField || candidate is UITextView) {
                    trace("editor")
                    return false
                }
                // Non-editing selectable text may itself be hosted in a UIScrollView.
                // Reserve truly horizontal surfaces (wide tables, source code, galleries).
                if let scroll = candidate as? UIScrollView, !(scroll is UITextView),
                   scroll.isScrollEnabled, scroll.bounds.width > 0,
                   scroll.contentSize.width > scroll.bounds.width + 2,
                   scroll.alwaysBounceHorizontal || scroll.contentSize.height <= scroll.bounds.height + 2 {
                    trace("horizontal \(Int(scroll.contentSize.width))/\(Int(scroll.bounds.width))")
                    return false
                }
                current = candidate.superview
            }
            touchStart = touch.location(in: window)
            trace("touch \(Int(touch.location(in: view).y))")
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard presentedViewController == nil,
                  view.window?.rootViewController?.presentedViewController == nil,
                  let recognizer = gestureRecognizer as? UIPanGestureRecognizer else {
                return false
            }
            let velocity = recognizer.velocity(in: view)
            let translation = recognizer.translation(in: view)
            // Velocity at recognition can be zero after coalesced touch events.
            // Give established travel priority and keep diagonal/vertical scrolls native.
            let travel = max(abs(translation.x), abs(translation.y))
            let direction = travel >= Motion.Drawer.directionTravel ? translation : velocity
            trace("axis \(Int(direction.x)),\(Int(direction.y))")
            guard abs(direction.x) > abs(direction.y) * Motion.Drawer.axisRatio else { return false }
            let underway = visibleFraction()
            if underway > 0.01 && underway < 0.99 { return true }
            if !currentOpen {
                let startY = recognizer.location(in: view).y
                let maxStartY = max(120, view.bounds.height - composerExcludedHeight)
                if startY > maxStartY { trace("composer \(Int(maxStartY))"); return false }
                return direction.x > 0
            }
            return direction.x < 0
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        private func visibleFraction() -> CGFloat {
            guard drawerWidth > 0 else { return 0 }
            if reduceMotion {
                return CGFloat(backContainerView.layer.presentation()?.opacity ?? backContainerView.layer.opacity)
            }
            let transform = frontShadowView.layer.presentation()?.affineTransform() ?? frontShadowView.transform
            return min(1, max(0, transform.tx / drawerWidth))
        }

        @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
            let width = drawerWidth
            guard width > 0 else { return }
            // Window coordinates remain stable while the chat view transforms.
            // UIKit may coalesce the initial travel before the pan begins.
            let travel = recognizer.translation(in: view)
            let dx: CGFloat
            let dy: CGFloat
            if let touchStart, let window = gestureWindow {
                let point = recognizer.location(in: window)
                dx = point.x - touchStart.x
                dy = point.y - touchStart.y
            } else {
                dx = travel.x
                dy = travel.y
            }
            switch recognizer.state {
            case .began:
                isDragging = true
                dragStartOpen = currentOpen
                dragStartFraction = visibleFraction()
                trace("began")
                frontShadowView.layer.removeAllAnimations()
                backContainerView.layer.removeAllAnimations()
                frontDimView.layer.removeAllAnimations()
                frontClipView.layer.removeAllAnimations()
                ensureSidebarMounted()
                cancelVerticalScrollPans(in: mainHost.view)
                if let sidebarView = sidebarHost?.view {
                    cancelVerticalScrollPans(in: sidebarView)
                }
                let position = min(width, max(0, dragStartFraction * width + dx))
                applyProgress(position / width, revealed: position > 0 || dragStartOpen)
            case .changed:
                let position = min(width, max(0, dragStartFraction * width + dx))
                applyProgress(position / width, revealed: position > 0 || dragStartOpen)
            case .ended:
                isDragging = false
                let vx = recognizer.velocity(in: view).x
                let position = min(width, max(0, dragStartFraction * width + dx))
                let shouldOpen: Bool
                if dragStartFraction > 0.01 && dragStartFraction < 0.99 {
                    shouldOpen = (position + vx * 0.18) > width * 0.5
                } else {
                    let prediction = dx + vx * 0.18
                    let horizontal = abs(dx) > abs(dy) * Motion.Drawer.axisRatio
                    let threshold = min(32, width * 0.1)
                    let commit = horizontal && (dragStartOpen
                        ? (dx < -threshold || prediction < -width * 0.45)
                        : (dx > threshold || prediction > width * 0.45))
                    shouldOpen = commit ? !dragStartOpen : dragStartOpen
                }
                if shouldOpen {
                    view.window?.endEditing(true)
                }
                touchStart = nil
                trace("end \(Int(dx)) → \(shouldOpen)")
                currentOpen = shouldOpen
                if shouldOpen {
                    ensureSidebarMounted()
                }
                if shouldOpen != dragStartOpen {
                    isOpenChanged(shouldOpen)
                }
                setOpen(shouldOpen, animated: true)
            case .cancelled, .failed:
                trace("cancel")
                touchStart = nil
                isDragging = false
                setOpen(dragStartOpen, animated: true)
            default:
                break
            }
        }

        private func cancelVerticalScrollPans(in root: UIView) {
            if let scroll = root as? UIScrollView, !(root is UITextView) {
                let pan = scroll.panGestureRecognizer
                if pan.state == .began || pan.state == .changed {
                    pan.isEnabled = false
                    pan.isEnabled = true
                }
            }
            for child in root.subviews {
                cancelVerticalScrollPans(in: child)
            }
        }
    }
}

/// Shared offset holder for Claude-style left-swipe message timestamps so dragging
/// never invalidates `ChatScreen` or `KeyboardChatLayout`.
@MainActor @Observable
final class SwipeTimeRevealModel {
    var offset: CGFloat = 0
}

/// Native UIKit left-pan recognizer scoped to the transcript bounds. Vertical
/// pans fail in `gestureRecognizerShouldBegin` before recognition, so vertical
/// `ScrollView` scrolling never stalls on iOS 18/26.
@MainActor
struct TranscriptLeftSwipePan: UIViewRepresentable {
    let enabled: Bool
    let model: SwipeTimeRevealModel

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeUIView(context: Context) -> AttachmentView {
        let view = AttachmentView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        context.coordinator.attachmentView = view
        view.windowChanged = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
        return view
    }

    func updateUIView(_ view: AttachmentView, context: Context) {
        context.coordinator.owner = self
        context.coordinator.attachmentView = view
        context.coordinator.attach(to: view.window)
        if !enabled {
            context.coordinator.cancelAndResetIfNeeded()
        }
    }

    static func dismantleUIView(_ view: AttachmentView, coordinator: Coordinator) {
        coordinator.attach(to: nil)
    }

    final class AttachmentView: UIView {
        var windowChanged: ((UIWindow?) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            windowChanged?(window)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var owner: TranscriptLeftSwipePan
        weak var attachmentView: AttachmentView?
        private weak var window: UIWindow?

        private lazy var pan: UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
            recognizer.delegate = self
            recognizer.maximumNumberOfTouches = 1
            return recognizer
        }()

        init(owner: TranscriptLeftSwipePan) {
            self.owner = owner
        }

        func attach(to next: UIWindow?) {
            guard window !== next else { return }
            resetOffset(animated: false)
            window?.removeGestureRecognizer(pan)
            window = next
            next?.addGestureRecognizer(pan)
        }

        func cancelAndResetIfNeeded() {
            if pan.state == .began || pan.state == .changed {
                pan.isEnabled = false
                pan.isEnabled = true
            }
            resetOffset(animated: false)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if pan.state == .possible && owner.model.offset != 0 {
                resetOffset(animated: false)
            }
            guard owner.enabled,
                  let window,
                  let host = attachmentView,
                  window.rootViewController?.presentedViewController == nil else {
                return false
            }
            let location = touch.location(in: host)
            guard host.bounds.contains(location) else { return false }

            if hasActiveVerticalScroll(in: host.superview ?? host) {
                return false
            }

            var current = touch.view
            while let candidate = current {
                if candidate is UITabBar { return false }
                if candidate is PhotoStackGestureHostView { return false }
                if candidate.isFirstResponder && (candidate is UITextField || candidate is UITextView) {
                    return false
                }
                if let scroll = candidate as? UIScrollView,
                   scroll.isScrollEnabled,
                   (scroll.isDragging || scroll.isDecelerating || scroll.contentSize.width > scroll.bounds.width + 2) {
                    return false
                }
                current = candidate.superview
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard owner.enabled,
                  let window,
                  let recognizer = gestureRecognizer as? UIPanGestureRecognizer,
                  window.rootViewController?.presentedViewController == nil else {
                return false
            }
            let velocity = recognizer.velocity(in: window)
            return velocity.x < -85 && abs(velocity.x) > abs(velocity.y) * 2.2
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        @objc private func handle(_ recognizer: UIPanGestureRecognizer) {
            switch recognizer.state {
            case .ended, .cancelled, .failed:
                resetOffset(animated: true)
            case .began:
                guard let window else { resetOffset(animated: false); return }
                if let container = attachmentView?.superview {
                    cancelVerticalScrollPans(in: container)
                }
                updateOffset(for: recognizer.translation(in: window).x)
            case .changed:
                guard let window else { resetOffset(animated: false); return }
                updateOffset(for: recognizer.translation(in: window).x)
            default:
                break
            }
        }

        private func updateOffset(for translationX: CGFloat) {
            // 10pt horizontal deadzone prevents micro-twitches from nudging the page left.
            let effective = min(0, translationX + 10)
            let clamped = max(-Motion.Timestamp.limit, effective * 0.68)
            owner.model.offset = clamped
        }

        private func resetOffset(animated: Bool) {
            guard owner.model.offset != 0 else { return }
            if animated {
                withAnimation(Motion.reduced ? Motion.fade : Motion.snappy) {
                    owner.model.offset = 0
                }
            } else {
                owner.model.offset = 0
            }
        }

        private func hasActiveVerticalScroll(in root: UIView) -> Bool {
            if let scroll = root as? UIScrollView, !(root is UITextView),
               (scroll.isDragging || scroll.isDecelerating) {
                return true
            }
            return root.subviews.contains { hasActiveVerticalScroll(in: $0) }
        }

        private func cancelVerticalScrollPans(in root: UIView) {
            if let scroll = root as? UIScrollView, !(root is UITextView) {
                let scrollPan = scroll.panGestureRecognizer
                if scrollPan.state == .began || scrollPan.state == .changed {
                    scrollPan.isEnabled = false
                    scrollPan.isEnabled = true
                }
            }
            for child in root.subviews {
                cancelVerticalScrollPans(in: child)
            }
        }
    }
}
