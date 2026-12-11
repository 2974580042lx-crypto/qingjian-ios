import SwiftUI
import UIKit

/// UIKit owns the keyboard attachment; SwiftUI owns the content. This avoids
/// safe-area height lag when an input accessory grows and shrinks in one focus,
/// while letting the transcript scroll cleanly behind both the Liquid Glass
/// composer and the Home Indicator on iPhone Air (420×912pt) and all iPhones.
@MainActor
struct KeyboardChatLayout<Transcript: View, Composer: View>: UIViewControllerRepresentable {
    let threadID: UUID?
    let switchDirection: (UUID, UUID) -> CGFloat?
    let layoutSignature: Int
    let onScrollLayout: (UIScrollView) -> Void
    let onBottomObstructionChange: (CGFloat, CGFloat) -> Void
    let transcript: Transcript
    let composer: Composer

    init(
        threadID: UUID? = nil,
        switchDirection: @escaping (UUID, UUID) -> CGFloat? = { _, _ in nil },
        layoutSignature: Int = 0,
        onScrollLayout: @escaping (UIScrollView) -> Void = { _ in },
        onBottomObstructionChange: @escaping (CGFloat, CGFloat) -> Void = { _, _ in },
        @ViewBuilder transcript: () -> Transcript,
        @ViewBuilder composer: () -> Composer
    ) {
        self.onScrollLayout = onScrollLayout
        self.threadID = threadID
        self.switchDirection = switchDirection
        self.layoutSignature = layoutSignature
        self.onBottomObstructionChange = onBottomObstructionChange
        self.transcript = transcript()
        self.composer = composer()
    }

    func makeUIViewController(context: Context) -> Controller {
        Controller(
            layoutSignature: layoutSignature,
            onBottomObstructionChange: onBottomObstructionChange,
            transcript: transcript,
            composer: composer
        )
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onScrollLayout = onScrollLayout
        controller.onBottomObstructionChange = onBottomObstructionChange
        if controller.renderedThread != threadID {
            let direction = controller.renderedThread.flatMap { old in threadID.flatMap { switchDirection(old, $0) } }
            controller.renderedThread = threadID
            controller.prepareSwap(direction: direction)
        }
        controller.transcriptHost.rootView = transcript
        controller.composerHost.rootView = composer
        let width = controller.view.bounds.width
        if width > 0 {
            // Only measure composer intrinsic height when composer layout inputs or width changed (PERF-7).
            if controller.lastLayoutSignature != layoutSignature || abs(width - controller.lastMeasuredWidth) > 0.5 {
                controller.lastLayoutSignature = layoutSignature
                controller.lastMeasuredWidth = width
                let fitHeight = controller.composerHost.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
                if abs(fitHeight - controller.lastComposerFitHeight) > 0.5 {
                    controller.lastComposerFitHeight = fitHeight
                    controller.composerHost.view.invalidateIntrinsicContentSize()
                    controller.view.setNeedsLayout()
                }
            }
        } else {
            controller.composerHost.view.invalidateIntrinsicContentSize()
            controller.view.setNeedsLayout()
        }
    }

    final class Controller: UIViewController {
        let transcriptHost: UIHostingController<Transcript>
        let composerHost: UIHostingController<Composer>
        var onScrollLayout: (UIScrollView) -> Void = { _ in }
        var onBottomObstructionChange: (CGFloat, CGFloat) -> Void
        fileprivate var lastLayoutSignature: Int
        fileprivate var lastMeasuredWidth: CGFloat = -1
        fileprivate var lastComposerFitHeight: CGFloat = -1
        fileprivate var renderedThread: UUID?
        private var outgoing: UIView?
        private var swapAnimator: UIViewPropertyAnimator?
        private var lastReportedObstruction: CGFloat = -1
        private var lastCoveredHeight: CGFloat = -1
        private var composerBottom: NSLayoutConstraint!

        init(
            layoutSignature: Int,
            onBottomObstructionChange: @escaping (CGFloat, CGFloat) -> Void,
            transcript: Transcript,
            composer: Composer
        ) {
            self.lastLayoutSignature = layoutSignature
            self.onBottomObstructionChange = onBottomObstructionChange
            transcriptHost = UIHostingController(rootView: transcript)
            composerHost = UIHostingController(rootView: composer)
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.keyboardLayoutGuide.usesBottomSafeArea = true
            NotificationCenter.default.addObserver(self, selector: #selector(clearSwap), name: UIApplication.willResignActiveNotification, object: nil)
            // Do not let either hosting controller apply keyboard/safe-area avoidance a
            // second time: explicit constraints + reported obstruction own vertical geometry.
            transcriptHost.safeAreaRegions = []
            composerHost.safeAreaRegions = []
            composerHost.sizingOptions = [.intrinsicContentSize]
            for host in [transcriptHost as UIViewController, composerHost as UIViewController] {
                addChild(host)
                host.view.backgroundColor = .clear
                host.view.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(host.view)
                host.didMove(toParent: self)
            }
            composerHost.view.setContentHuggingPriority(.required, for: .vertical)
            composerHost.view.setContentCompressionResistancePriority(.required, for: .vertical)
            // Transcript extends to the true bottom of the screen so scrolled prose gently
            // passes behind the Liquid Glass composer and Home Indicator; composer sits on
            // `keyboardLayoutGuide.topAnchor` (= safeAreaLayoutGuide.bottomAnchor when idle).
            composerBottom = composerHost.view.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged), name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
            NSLayoutConstraint.activate([
                transcriptHost.view.topAnchor.constraint(equalTo: view.topAnchor),
                transcriptHost.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                transcriptHost.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                transcriptHost.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                composerHost.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                composerHost.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                composerBottom
            ])
        }

        deinit { NotificationCenter.default.removeObserver(self) }

        fileprivate func prepareSwap(direction: CGFloat?) {
            clearSwap()
            guard !Motion.reduced, let direction, viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
                  let layer = transcriptHost.view.snapshotView(afterScreenUpdates: false) else { return }
            layer.frame = transcriptHost.view.frame
            layer.isUserInteractionEnabled = false
            layer.accessibilityElementsHidden = true
            view.insertSubview(layer, belowSubview: composerHost.view)
            outgoing = layer
            let shift = Motion.reduced ? 0 : direction * Motion.ThreadSwap.distance
            transcriptHost.view.alpha = 0
            transcriptHost.view.transform = CGAffineTransform(translationX: shift, y: 0)
            let animator = UIViewPropertyAnimator(
                duration: Motion.reduced ? Motion.Appearance.duration : Motion.ThreadSwap.duration,
                dampingRatio: Motion.reduced ? 1 : Motion.ThreadSwap.damping
            ) { [weak self, weak layer] in
                layer?.alpha = 0
                layer?.transform = CGAffineTransform(translationX: -shift, y: 0)
                self?.transcriptHost.view.alpha = 1
                self?.transcriptHost.view.transform = .identity
            }
            animator.isUserInteractionEnabled = true
            animator.addCompletion { [weak self, weak layer] _ in
                layer?.removeFromSuperview()
                if self?.outgoing === layer { self?.outgoing = nil; self?.swapAnimator = nil }
            }
            swapAnimator = animator
            animator.startAnimation()
        }

        @objc private func clearSwap() {
            swapAnimator?.stopAnimation(true)
            swapAnimator = nil
            outgoing?.removeFromSuperview()
            outgoing = nil
            transcriptHost.view.alpha = 1
            transcriptHost.view.transform = .identity
        }

        @objc private func keyboardChanged() {
            view.setNeedsLayout()
        }

        private weak var transcriptScroll: UIScrollView?
        private var sizeObservation: NSKeyValueObservation?
        private func configureTranscriptScroll() {
            if transcriptScroll == nil || transcriptScroll?.window == nil {
                let candidate = firstScrollView(in: transcriptHost.view)
                guard candidate !== transcriptScroll else { return }
                transcriptScroll = candidate
                if let scroll = candidate {
                    scroll.contentInsetAdjustmentBehavior = .never
                    scroll.topEdgeEffect.isHidden = false
                    scroll.topEdgeEffect.style = .soft
                    scroll.bottomEdgeEffect.isHidden = false
                    scroll.bottomEdgeEffect.style = .soft
                    scroll.alwaysBounceHorizontal = false
                    scroll.showsHorizontalScrollIndicator = false
                }
                sizeObservation = transcriptScroll?.observe(\.contentSize, options: [.old, .new]) { [weak self] _, change in
                    guard change.oldValue != change.newValue else { return }
                    Task { @MainActor [weak self] in self?.viewIfLoaded?.setNeedsLayout() }
                }
            }
            guard let scroll = transcriptScroll else { return }
            if outgoing != nil && (scroll.isTracking || scroll.isDragging) {
                clearSwap()
            }
            if abs(scroll.contentOffset.x) > 0.5,
               !scroll.isTracking,
               !scroll.isDragging,
               scroll.contentSize.width <= scroll.bounds.width + 2 {
                scroll.contentOffset.x = 0
            }
        }
        private func firstScrollView(in root: UIView) -> UIScrollView? {
            if let scroll = root as? UIScrollView, !(root is UITextView) { return scroll }
            for child in root.subviews {
                if let found = firstScrollView(in: child) { return found }
            }
            return nil
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            configureTranscriptScroll()
            var correction: CGFloat = 0
            if let field = firstResponder(in: composerHost.view),
               let accessory = field.inputAccessoryView,
               accessory.window != nil, !accessory.isHidden {
                let frame = accessory.convert(accessory.bounds, to: view)
                if frame.height > 0, frame.intersects(view.bounds), frame.width > view.bounds.width / 2 {
                    correction = max(0, view.keyboardLayoutGuide.layoutFrame.minY - frame.minY)
                }
            }
            if abs(composerBottom.constant + correction) > 0.5 {
                composerBottom.constant = -correction
                view.setNeedsLayout()
            }

            if view.bounds.height > 0 {
                let guideTop = view.keyboardLayoutGuide.layoutFrame.minY - correction
                let obstructed = max(0, view.bounds.height - guideTop)
                // SwiftUI may restore contentInset after an Auto Layout pass. Reserve the
                // measured height in the document itself so its last row is always reachable.
                let covered = max(obstructed + composerHost.view.bounds.height,
                                  view.bounds.maxY - composerHost.view.frame.minY)
                if let scroll = transcriptScroll {
                    let clearance = covered + Space.m
                    if abs(scroll.verticalScrollIndicatorInsets.bottom - clearance) > 0.5 {
                        scroll.verticalScrollIndicatorInsets.bottom = clearance
                    }
                    onScrollLayout(scroll)
                }
                if abs(obstructed - lastReportedObstruction) > 0.5 || abs(covered - lastCoveredHeight) > 0.5 {
                    lastReportedObstruction = obstructed
                    lastCoveredHeight = covered
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.lastReportedObstruction == obstructed, self.lastCoveredHeight == covered else { return }
                        self.onBottomObstructionChange(obstructed, covered)
                    }
                }
            }
        }

        private func firstResponder(in root: UIView) -> UIView? {
            if root.isFirstResponder { return root }
            for child in root.subviews {
                if let found = firstResponder(in: child) { return found }
            }
            return nil
        }
    }
}
