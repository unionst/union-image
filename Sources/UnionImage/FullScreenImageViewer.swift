import AVFoundation
import SwiftUI
import UIKit
import LinkPresentation

// MARK: - ImageViewerController

@MainActor @Observable
public final class ImageViewerController {
    public static let shared = ImageViewerController()

    private var overlayWindow: UIWindow?
    private var viewerViewController: ImageViewerViewController?
    private weak var displacedResponder: UIView?
    private var onClose: (@MainActor () -> Void)?

    public private(set) var activeImage: UIImage?

    private init() {}

    /// Opens an image that nothing on screen is showing -- a card rendered a
    /// moment ago, say. There is no frame to grow out of, and handing the
    /// expanding presentation an invented one reads as the image being blown
    /// up out of whatever button was tapped. This arrives at full size out of
    /// a blur instead, and dissolves back into one on the way out.
    /// Handed the image and the view controller to present from when the
    /// toolbar's Share button is tapped. Without one the viewer falls back to
    /// the system share sheet carrying the image.
    public typealias ShareHandler = @MainActor (UIImage, UIViewController) -> Void

    public func show(
        image: UIImage,
        expandedCornerRadius: CGFloat = 0,
        showsControls: Bool = true,
        onShare: ShareHandler? = nil
    ) {
        show(
            image: image,
            sourceFrame: nil,
            sourceCornerRadius: 0,
            expandedCornerRadius: expandedCornerRadius,
            showsControls: showsControls,
            onShare: onShare
        )
    }

    public func show(
        image: UIImage,
        sourceFrame: CGRect,
        sourceCornerRadius: CGFloat = 0,
        expandedCornerRadius: CGFloat = 0,
        showsControls: Bool = true,
        onShare: ShareHandler? = nil
    ) {
        show(
            image: image,
            sourceFrame: .some(sourceFrame),
            sourceCornerRadius: sourceCornerRadius,
            expandedCornerRadius: expandedCornerRadius,
            showsControls: showsControls,
            onShare: onShare
        )
    }

    /// One picture of a set the viewer pages between: the image, and the
    /// frame of the thumbnail showing it, which is where it goes home to when
    /// the viewer closes on it. A page given a `video` plays it, looping and
    /// with sound, over its image once the page has settled; the image is the
    /// video's still, and is what expands, pages and goes home.
    public struct Page {
        public let image: UIImage
        public let sourceFrame: CGRect
        public let sourceCornerRadius: CGFloat
        public let video: URL?

        public init(image: UIImage, sourceFrame: CGRect, sourceCornerRadius: CGFloat = 0, video: URL? = nil) {
            self.image = image
            self.sourceFrame = sourceFrame
            self.sourceCornerRadius = sourceCornerRadius
            self.video = video
        }
    }

    /// Opens a set of pictures at one of them. A sideways swipe moves to the
    /// picture beside it, `activeImage` follows the one on screen, and closing
    /// sends that one back to its own frame. With one page this is the same
    /// as showing that image from its frame. `onVideoWillPlay` is awaited
    /// before each video page starts, which is where an app takes the audio
    /// session; `onClose` is called once the viewer is gone.
    public func show(
        pages: [Page],
        startingAt index: Int = 0,
        expandedCornerRadius: CGFloat = 0,
        showsControls: Bool = true,
        onShare: ShareHandler? = nil,
        onVideoWillPlay: (@MainActor () async -> Void)? = nil,
        onClose: (@MainActor () -> Void)? = nil
    ) {
        guard !pages.isEmpty else { return }
        show(
            pages: pages.map {
                ImageViewerPage(image: $0.image, sourceFrame: $0.sourceFrame, sourceCornerRadius: $0.sourceCornerRadius, video: $0.video)
            },
            index: min(max(index, 0), pages.count - 1),
            expandedCornerRadius: expandedCornerRadius,
            showsControls: showsControls,
            onShare: onShare,
            onVideoWillPlay: onVideoWillPlay,
            onClose: onClose
        )
    }

    /// Closes the viewer the way its own Close button does, animation and all.
    public func close() {
        viewerViewController?.close()
    }

    private func show(
        image: UIImage,
        sourceFrame: CGRect?,
        sourceCornerRadius: CGFloat,
        expandedCornerRadius: CGFloat,
        showsControls: Bool,
        onShare: ShareHandler?
    ) {
        show(
            pages: [ImageViewerPage(image: image, sourceFrame: sourceFrame, sourceCornerRadius: sourceCornerRadius)],
            index: 0,
            expandedCornerRadius: expandedCornerRadius,
            showsControls: showsControls,
            onShare: onShare
        )
    }

    private func show(
        pages: [ImageViewerPage],
        index: Int,
        expandedCornerRadius: CGFloat,
        showsControls: Bool,
        onShare: ShareHandler?,
        onVideoWillPlay: (@MainActor () async -> Void)? = nil,
        onClose: (@MainActor () -> Void)? = nil
    ) {
        guard let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first else { return }

        self.onClose = onClose

        displacedResponder = windowScene.windows.lazy.compactMap { $0.firstResponderView }.first
        windowScene.windows.forEach { $0.endEditing(true) }

        activeImage = pages[index].image

        let viewerVC = ImageViewerViewController(
            pages: pages,
            index: index,
            expandedCornerRadius: expandedCornerRadius,
            showsControls: showsControls,
            onShare: onShare,
            onVideoWillPlay: onVideoWillPlay,
            onPageChange: { [weak self] image in
                self?.activeImage = image
            },
            onWillDismiss: { [weak self] in
                self?.restoreDisplacedResponder()
            },
            onDismiss: { [weak self] in
                self?.dismiss()
            }
        )

        let navController = UINavigationController(rootViewController: viewerVC)
        navController.view.backgroundColor = .clear

        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        navController.navigationBar.standardAppearance = appearance
        navController.navigationBar.scrollEdgeAppearance = appearance
        navController.navigationBar.compactAppearance = appearance

        let window = UIWindow(windowScene: windowScene)
        // Above the keyboard, not just above alerts: the keyboard's own window
        // sits far higher than .alert, and a picture opened from a thread with
        // the composer up was drawn underneath it -- invisible, but still the
        // frontmost window, so every tap after that went to it and nothing
        // appeared to happen.
        window.windowLevel = UIWindow.Level(rawValue: 10_000_100)
        window.backgroundColor = .clear
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = navController
        window.isHidden = false

        self.overlayWindow = window
        self.viewerViewController = viewerVC

        window.layoutIfNeeded()

        DispatchQueue.main.async {
            viewerVC.expandImage()
        }
    }

    private func restoreDisplacedResponder() {
        guard let responder = displacedResponder else { return }
        displacedResponder = nil
        responder.window?.makeKey()
        responder.becomeFirstResponder()
    }

    private func dismiss() {
        let closed = onClose
        onClose = nil
        closed?()
        withAnimation(.easeOut(duration: 0.1)) {
            activeImage = nil
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            overlayWindow?.isHidden = true
            overlayWindow = nil
            viewerViewController = nil
        }
    }
}

// MARK: - ImageViewerPage

private struct ImageViewerPage {
    let image: UIImage
    // nil means there was nothing on screen to grow out of, so the viewer
    // dissolves in and out at full size instead of expanding.
    let sourceFrame: CGRect?
    let sourceCornerRadius: CGFloat
    var video: URL? = nil
}

// MARK: - ImageViewerVideoView

private final class ImageViewerVideoView: UIView {
    override class var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspectFill
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - ImageViewerViewController

private class ImageViewerViewController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let pages: [ImageViewerPage]
    private var index: Int
    private let expandedCornerRadius: CGFloat
    private let showsControls: Bool
    private let onShare: ImageViewerController.ShareHandler?
    private let onVideoWillPlay: (@MainActor () async -> Void)?
    private let onPageChange: @MainActor (UIImage) -> Void
    private let onWillDismiss: @MainActor () -> Void
    private let onDismiss: @MainActor () -> Void

    private var videoView: ImageViewerVideoView?
    private var videoPlayer: AVQueuePlayer?
    private var videoLooper: AVPlayerLooper?
    private var videoStart: Task<Void, Never>?
    private var videoPaused = false
    private var playButton: UIBarButtonItem?
    private var pictureToolbarItems: [UIBarButtonItem] = []

    private var image: UIImage { pages[index].image }
    private var sourceFrame: CGRect? { pages[index].sourceFrame }
    private var sourceCornerRadius: CGFloat { pages[index].sourceCornerRadius }

    private let pageControl = UIPageControl()
    private var pansSideways = false
    private var picturesBeside: [UIImageView] = []
    private var pageTurn: UIViewPropertyAnimator?

    private let backgroundView = UIView()
    private let imageView = UIImageView()
    private let contentView = UIView()
    private let dissolve = ImageDissolve()
    private var dissolveHost: UIHostingController<DissolvingImage>?
    private var scrollView: UIScrollView?
    private var panGesture: UIPanGestureRecognizer!
    private var singleTapGesture: UITapGestureRecognizer!
    private var saveButton: UIBarButtonItem?
    private var controlsVisible = false
    private var isDismissing = false
    private var returnAnimators: [UIViewPropertyAnimator] = []

    private var expandedFrame: CGRect {
        Self.expandedFrame(of: image)
    }

    private static func expandedFrame(of image: UIImage) -> CGRect {
        let screenSize = UIScreen.main.bounds.size
        let imageSize = image.size
        let widthRatio = screenSize.width / imageSize.width
        let heightRatio = screenSize.height / imageSize.height
        let scale = min(widthRatio, heightRatio)
        let scaledWidth = imageSize.width * scale
        let scaledHeight = imageSize.height * scale
        return CGRect(
            x: (screenSize.width - scaledWidth) / 2,
            y: (screenSize.height - scaledHeight) / 2,
            width: scaledWidth,
            height: scaledHeight
        )
    }

    override var prefersStatusBarHidden: Bool {
        !controlsVisible && !isDismissing
    }

    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
        .fade
    }

    private var dissolves: Bool { sourceFrame == nil }

    init(
        pages: [ImageViewerPage],
        index: Int,
        expandedCornerRadius: CGFloat,
        showsControls: Bool,
        onShare: ImageViewerController.ShareHandler?,
        onVideoWillPlay: (@MainActor () async -> Void)?,
        onPageChange: @escaping @MainActor (UIImage) -> Void,
        onWillDismiss: @escaping @MainActor () -> Void,
        onDismiss: @escaping @MainActor () -> Void
    ) {
        self.pages = pages
        self.index = index
        self.expandedCornerRadius = expandedCornerRadius
        self.showsControls = showsControls
        self.onShare = onShare
        self.onVideoWillPlay = onVideoWillPlay
        self.onPageChange = onPageChange
        self.onWillDismiss = onWillDismiss
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        backgroundView.backgroundColor = .black
        backgroundView.alpha = 0
        backgroundView.frame = view.bounds
        backgroundView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(backgroundView)

        imageView.image = image
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true

        if let sourceFrame {
            imageView.bounds = CGRect(origin: .zero, size: sourceFrame.size)
            imageView.center = CGPoint(x: sourceFrame.midX, y: sourceFrame.midY)
            imageView.layer.cornerRadius = sourceCornerRadius
            view.addSubview(imageView)
        } else {
            contentView.frame = expandedFrame
            contentView.alpha = 0
            contentView.transform = Self.arrivalScale
            view.addSubview(contentView)

            imageView.frame = contentView.bounds
            imageView.layer.cornerRadius = expandedCornerRadius
            contentView.addSubview(imageView)
        }

        setupNavigationBar()
        if showsControls { setupToolbar() }
        if pages.count > 1 { setupPageControl() }

        panGesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        panGesture.delegate = self
        view.addGestureRecognizer(panGesture)

        singleTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        singleTapGesture.numberOfTapsRequired = 1
        view.addGestureRecognizer(singleTapGesture)
    }

    private var backdropAlpha: CGFloat {
        get { backgroundView.alpha }
        set {
            backgroundView.alpha = newValue
            pageControl.alpha = newValue
        }
    }

    private func setupPageControl() {
        pageControl.numberOfPages = pages.count
        pageControl.currentPage = index
        pageControl.isUserInteractionEnabled = false
        pageControl.alpha = 0
        pageControl.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pageControl)
        NSLayoutConstraint.activate([
            pageControl.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            pageControl.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8)
        ])
    }

    func expandImage() {
        guard !dissolves else {
            // Arrives sharp: scale and opacity spring in together. The blur is
            // for the way out only.
            UIView.animate(
                withDuration: 0.42,
                delay: 0,
                usingSpringWithDamping: 0.74,
                initialSpringVelocity: 0,
                options: [],
                animations: {
                    self.contentView.transform = .identity
                    self.contentView.alpha = 1
                    self.backdropAlpha = 1
                },
                completion: { _ in
                    guard !self.isDismissing else { return }
                    self.installScrollView()
                    self.contentView.isHidden = true
                    self.installDissolveHost()
                }
            )
            return
        }

        let expanded = expandedFrame
        UIView.animate(
            withDuration: 0.5,
            delay: 0,
            usingSpringWithDamping: 0.85,
            initialSpringVelocity: 0,
            options: [],
            animations: {
                self.imageView.bounds.size = expanded.size
                self.imageView.center = CGPoint(x: expanded.midX, y: expanded.midY)
                self.imageView.layer.cornerRadius = self.expandedCornerRadius
                self.backdropAlpha = 1
            },
            completion: { _ in
                guard !self.isDismissing else { return }
                self.installScrollView()
            }
        )
    }

    private func installDissolveHost() {
        guard dissolveHost == nil else { return }
        let size = expandedFrame.size
        let host = UIHostingController(
            rootView: DissolvingImage(
                image: image,
                size: size,
                cornerRadius: expandedCornerRadius,
                dissolve: dissolve
            )
        )
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.view.frame = CGRect(origin: .zero, size: size)
            .insetBy(dx: -Self.dissolveBleed, dy: -Self.dissolveBleed)
        contentView.addSubview(host.view)
        host.view.layoutIfNeeded()
        dissolveHost = host
    }

    private func installScrollView() {
        let sv = UIScrollView(frame: view.bounds)
        sv.delegate = self
        sv.minimumZoomScale = 1.0
        sv.maximumZoomScale = 5.0
        sv.showsHorizontalScrollIndicator = false
        sv.showsVerticalScrollIndicator = false
        sv.contentInsetAdjustmentBehavior = .never
        sv.bouncesZoom = true

        let expanded = expandedFrame
        imageView.removeFromSuperview()
        imageView.transform = .identity
        imageView.frame = CGRect(origin: .zero, size: expanded.size)
        sv.addSubview(imageView)
        sv.contentSize = expanded.size

        view.insertSubview(sv, aboveSubview: backgroundView)
        self.scrollView = sv

        scrollViewDidZoom(sv)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        sv.addGestureRecognizer(doubleTap)
        singleTapGesture.require(toFail: doubleTap)

        startVideo()
    }

    private func startVideo() {
        guard let url = pages[index].video, videoPlayer == nil, !isDismissing else { return }
        let player = AVQueuePlayer()
        videoLooper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        videoPlayer = player
        videoPaused = false

        let surface = ImageViewerVideoView(frame: imageView.bounds)
        surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        surface.playerLayer.player = player
        imageView.addSubview(surface)
        videoView = surface

        videoStart = Task { [weak self] in
            await self?.onVideoWillPlay?()
            guard let self, videoPlayer === player, !isDismissing, !videoPaused else { return }
            player.play()
        }
    }

    private func stopVideo() {
        videoStart?.cancel()
        videoStart = nil
        videoPlayer?.pause()
        videoLooper?.disableLooping()
        videoView?.removeFromSuperview()
        videoView = nil
        videoPlayer = nil
        videoLooper = nil
    }

    private func togglePlayback() {
        guard let player = videoPlayer else { return }
        videoPaused.toggle()
        if videoPaused {
            player.pause()
        } else {
            player.play()
        }
        playButton?.image = UIImage(systemName: videoPaused ? "play.fill" : "pause.fill")
    }

    private func refreshToolbar() {
        guard showsControls else { return }
        guard pages[index].video != nil else {
            playButton = nil
            toolbarItems = pictureToolbarItems
            return
        }
        let button = UIBarButtonItem(image: UIImage(systemName: "pause.fill"), primaryAction: UIAction { [weak self] _ in
            self?.togglePlayback()
        })
        playButton = button
        toolbarItems = [button, UIBarButtonItem(systemItem: .flexibleSpace)]
    }

    private func uninstallScrollView() {
        guard let sv = scrollView else { return }
        sv.setZoomScale(1.0, animated: false)
        let expanded = expandedFrame
        imageView.removeFromSuperview()
        imageView.transform = .identity
        imageView.bounds.size = expanded.size
        imageView.center = CGPoint(x: expanded.midX, y: expanded.midY)
        view.addSubview(imageView)
        if pageControl.superview != nil {
            view.bringSubviewToFront(pageControl)
        }
        sv.removeFromSuperview()
        self.scrollView = nil
    }

    private var pageStride: CGFloat {
        view.bounds.width + Self.pageGap
    }

    private func placePicturesBeside() {
        for step in [-1, 1] {
            let beside = index + step
            guard pages.indices.contains(beside) else { continue }
            let picture = UIImageView(image: pages[beside].image)
            picture.contentMode = .scaleAspectFill
            picture.clipsToBounds = true
            picture.layer.cornerRadius = expandedCornerRadius
            picture.frame = Self.expandedFrame(of: pages[beside].image)
                .offsetBy(dx: CGFloat(step) * pageStride, dy: 0)
            view.insertSubview(picture, aboveSubview: backgroundView)
            picturesBeside.append(picture)
        }
    }

    private func hasPage(towards translation: CGFloat) -> Bool {
        translation < 0 ? index < pages.count - 1 : index > 0
    }

    private func slidePages(to offset: CGFloat) {
        let slid = CGAffineTransform(translationX: offset, y: 0)
        imageView.transform = slid
        for picture in picturesBeside {
            picture.transform = slid
        }
    }

    private func releasePages(translation: CGFloat, velocity: CGFloat, cancelled: Bool) {
        let open = hasPage(towards: translation)
        let thrown = abs(translation) > view.bounds.width * Self.pageTurnDistance
            || (abs(velocity) > Self.pageTurnSpeed && velocity * translation > 0)
        let step = !cancelled && open && thrown ? (translation < 0 ? 1 : -1) : 0

        let origin = imageView.transform.tx
        let destination = -CGFloat(step) * pageStride
        let carried = open ? velocity : velocity * Self.resistanceSlope(at: translation)
        let timing = UISpringTimingParameters(
            dampingRatio: 1,
            initialVelocity: CGVector(dx: Self.relativeVelocity(carried, over: destination - origin), dy: 0)
        )
        let turn = UIViewPropertyAnimator(duration: 0.35, timingParameters: timing)
        turn.addAnimations {
            self.slidePages(to: destination)
        }
        turn.addCompletion { position in
            guard position == .end else { return }
            self.pageTurn = nil
            self.settle(onPageBy: step)
        }
        pageTurn = turn
        turn.startAnimation()
    }

    private func settle(onPageBy step: Int) {
        if step != 0 {
            stopVideo()
            index += step
            refreshToolbar()
            imageView.image = image
            pageControl.currentPage = index
            saveButton?.image = UIImage(systemName: "square.and.arrow.down")
            saveButton?.isEnabled = true
            onPageChange(image)
        }
        for picture in picturesBeside {
            picture.removeFromSuperview()
        }
        picturesBeside = []
        pansSideways = false
        imageView.transform = .identity
        installScrollView()
    }

    private func finishPageTurn() {
        if let turn = pageTurn, turn.state == .active {
            turn.stopAnimation(false)
            turn.finishAnimation(at: .end)
        } else if pansSideways {
            settle(onPageBy: 0)
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let imageSize = imageView.frame.size
        let scrollSize = scrollView.bounds.size
        let verticalInset = max(0, (scrollSize.height - imageSize.height) / 2)
        let horizontalInset = max(0, (scrollSize.width - imageSize.width) / 2)
        scrollView.contentInset = UIEdgeInsets(
            top: verticalInset, left: horizontalInset,
            bottom: verticalInset, right: horizontalInset
        )
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if isDismissing { return false }
        if gestureRecognizer === panGesture {
            return scrollView?.zoomScale ?? 1.0 <= 1.01
        }
        return true
    }

    // The overlay window outlives the collapse animation, so a finger that lands
    // on the way out would otherwise start a second dismiss pan: its downward
    // translation is zero, which repaints the background to full black over a
    // viewer that is already halfway gone. Standing the whole window down hands
    // that touch to the content underneath, which is where it was aimed.
    private func collapseImage(velocity: CGPoint = .zero, completion gone: @escaping @MainActor () -> Void) {
        guard !isDismissing else { return }
        videoPlayer?.isMuted = true
        let completion: @MainActor () -> Void = {
            self.stopVideo()
            gone()
        }
        finishReturn()
        finishPageTurn()
        uninstallScrollView()
        isDismissing = true
        view.window?.isUserInteractionEnabled = false
        onWillDismiss()
        setNeedsStatusBarAppearanceUpdate()

        if dissolves {
            // Wherever a drag left it, the picture goes home: back to the
            // middle and down to well short of full size, blurring and fading
            // as it travels, all on one spring.
            let dragged = imageView.transform
            let draggedScale = sqrt(dragged.a * dragged.a + dragged.c * dragged.c)
            let expanded = expandedFrame
            let home = CGPoint(x: expanded.midX, y: expanded.midY)
            let origin = CGPoint(x: home.x + dragged.tx, y: home.y + dragged.ty)
            contentView.transform = .identity
            contentView.bounds = CGRect(origin: .zero, size: expanded.size)
            contentView.center = origin
            contentView.transform = CGAffineTransform(scaleX: draggedScale, y: draggedScale)
            contentView.alpha = 1
            contentView.isHidden = false
            view.addSubview(contentView)
            installDissolveHost()
            imageView.removeFromSuperview()

            let duration = 0.4
            let travel = Self.travelAnimator(duration: duration, velocity: velocity, from: origin, to: home)
            travel.addAnimations {
                self.contentView.center = home
            }
            let settle = UIViewPropertyAnimator(duration: duration, dampingRatio: Self.springDamping) {
                self.contentView.transform = Self.departureScale
                self.backdropAlpha = 0
            }
            settle.addCompletion { _ in
                completion()
            }
            travel.startAnimation()
            settle.startAnimation()
            dissolve.begin(duration: duration, radius: expanded.width * Self.dissolveBlur)
            return
        }

        if imageView.transform != .identity {
            let t = imageView.transform
            let scale = sqrt(t.a * t.a + t.c * t.c)
            let visualWidth = imageView.bounds.width * scale
            let visualHeight = imageView.bounds.height * scale
            let visualCenter = CGPoint(
                x: imageView.center.x + t.tx,
                y: imageView.center.y + t.ty
            )
            UIView.performWithoutAnimation {
                self.imageView.transform = .identity
                self.imageView.bounds.size = CGSize(width: visualWidth, height: visualHeight)
                self.imageView.center = visualCenter
            }
        }

        guard let source = sourceFrame else {
            completion()
            return
        }

        let duration = 0.35
        let destination = CGPoint(x: source.midX, y: source.midY)
        let travel = Self.travelAnimator(duration: duration, velocity: velocity, from: imageView.center, to: destination)
        travel.addAnimations {
            self.imageView.center = destination
        }
        let settle = UIViewPropertyAnimator(duration: duration, dampingRatio: Self.springDamping) {
            self.imageView.bounds.size = source.size
            self.imageView.layer.cornerRadius = self.sourceCornerRadius
            self.backdropAlpha = 0
        }
        settle.addCompletion { _ in
            completion()
        }
        travel.startAnimation()
        settle.startAnimation()
    }

    private func returnHome(velocity: CGPoint) {
        let home = imageView.center
        let dragged = imageView.transform
        let draggedScale = sqrt(dragged.a * dragged.a + dragged.c * dragged.c)
        let origin = CGPoint(x: home.x + dragged.tx, y: home.y + dragged.ty)
        imageView.center = origin
        imageView.transform = CGAffineTransform(scaleX: draggedScale, y: draggedScale)

        let duration = 0.4
        let travel = Self.travelAnimator(duration: duration, velocity: velocity, from: origin, to: home)
        travel.addAnimations {
            self.imageView.center = home
        }
        let settle = UIViewPropertyAnimator(duration: duration, dampingRatio: Self.springDamping) {
            self.imageView.transform = .identity
            self.backdropAlpha = 1
        }
        settle.addCompletion { position in
            guard position == .end else { return }
            self.returnAnimators = []
            self.installScrollView()
        }
        returnAnimators = [travel, settle]
        travel.startAnimation()
        settle.startAnimation()
    }

    private func finishReturn() {
        let animators = returnAnimators
        returnAnimators = []
        for animator in animators where animator.state == .active {
            animator.stopAnimation(false)
            animator.finishAnimation(at: .end)
        }
    }

    private func releaseVelocity(of gesture: UIPanGestureRecognizer) -> CGPoint {
        let translation = gesture.translation(in: view)
        let velocity = gesture.velocity(in: view)
        return CGPoint(
            x: velocity.x * Self.resistanceSlope(at: translation.x),
            y: translation.y > 0 ? velocity.y : velocity.y * Self.resistanceSlope(at: translation.y)
        )
    }

    func close() {
        collapseImage(completion: onDismiss)
    }

    private func setupNavigationBar() {
        let closeButton = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.close()
        })
        navigationItem.rightBarButtonItem = closeButton
        navigationController?.setNavigationBarHidden(!controlsVisible, animated: false)
    }

    private func setupToolbar() {
        let saveButton = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.down"), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            UIImageWriteToSavedPhotosAlbum(image, self, #selector(imageSaveCompleted(_:didFinishSavingWithError:contextInfo:)), nil)
        })
        self.saveButton = saveButton
        let shareButton = UIBarButtonItem(systemItem: .action, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            if let onShare {
                onShare(image, self)
                return
            }
            let itemSource = ImageActivityItemSource(image: image)
            let activityVC = UIActivityViewController(activityItems: [itemSource], applicationActivities: nil)
            activityVC.popoverPresentationController?.barButtonItem = self.toolbarItems?.last
            present(activityVC, animated: true)
        })
        let spacer = UIBarButtonItem(systemItem: .flexibleSpace)
        pictureToolbarItems = [spacer, saveButton, shareButton]
        refreshToolbar()
        navigationController?.setToolbarHidden(!controlsVisible, animated: false)
        navigationController?.toolbar.backgroundColor = .clear
    }

    @objc private func imageSaveCompleted(_ image: UIImage, didFinishSavingWithError error: Error?, contextInfo: UnsafeRawPointer) {
        if error == nil {
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.success)
            saveButton?.image = UIImage(systemName: "square.and.arrow.down.fill")
            saveButton?.isEnabled = false
        }
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard let sv = scrollView else { return }
        if sv.zoomScale > sv.minimumZoomScale {
            sv.setZoomScale(sv.minimumZoomScale, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let targetScale: CGFloat = 3.0
            let width = sv.bounds.width / targetScale
            let height = sv.bounds.height / targetScale
            let rect = CGRect(
                x: point.x - width / 2,
                y: point.y - height / 2,
                width: width,
                height: height
            )
            sv.zoom(to: rect, animated: true)
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: view)

        switch gesture.state {
        case .began:
            finishReturn()
            finishPageTurn()
            uninstallScrollView()
            let velocity = gesture.velocity(in: view)
            pansSideways = pages.count > 1 && abs(velocity.x) > abs(velocity.y)
            if pansSideways {
                placePicturesBeside()
            }

        case .changed where pansSideways:
            slidePages(to: hasPage(towards: translation.x) ? translation.x : Self.resisted(translation.x))

        case .ended where pansSideways, .cancelled where pansSideways:
            releasePages(
                translation: translation.x,
                velocity: gesture.velocity(in: view).x,
                cancelled: gesture.state == .cancelled
            )

        case .changed:
            let progress = min(max(translation.y, 0) / 300, 1)
            let offsetX = Self.resisted(translation.x)
            let offsetY = translation.y > 0 ? translation.y : Self.resisted(translation.y)
            let scale = 1 - progress * 0.1

            imageView.transform = CGAffineTransform(translationX: offsetX, y: offsetY)
                .scaledBy(x: scale, y: scale)
            backdropAlpha = 1 - progress

        case .ended, .cancelled:
            let velocity = releaseVelocity(of: gesture)
            let shouldDismiss = translation.y > 100 || gesture.velocity(in: view).y > 300

            if shouldDismiss {
                collapseImage(velocity: velocity, completion: onDismiss)
            } else {
                returnHome(velocity: velocity)
            }

        default:
            break
        }
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard showsControls else { return }
        controlsVisible.toggle()
        UIView.animate(withDuration: 0.2) {
            self.navigationController?.setNavigationBarHidden(!self.controlsVisible, animated: true)
            self.navigationController?.setToolbarHidden(!self.controlsVisible, animated: true)
            self.setNeedsStatusBarAppearanceUpdate()
        }
    }
}

private extension ImageViewerViewController {
    // Small enough to read as the picture coming towards you, not so much that
    // it looks like it is being thrown from somewhere.
    static var arrivalScale: CGAffineTransform { CGAffineTransform(scaleX: 0.86, y: 0.86) }

    // Where the picture goes on the way out: the middle, at well under full
    // size, so the trip home reads as a trip.
    static var departureScale: CGAffineTransform { CGAffineTransform(scaleX: 0.7, y: 0.7) }

    static var dissolveBleed: CGFloat { 80 }

    static var dissolveBlur: CGFloat { 0.06 }

    static var springDamping: CGFloat { 0.85 }

    static var pageGap: CGFloat { 20 }

    static var pageTurnDistance: CGFloat { 0.3 }

    static var pageTurnSpeed: CGFloat { 400 }

    static func resisted(_ offset: CGFloat) -> CGFloat {
        offset / (1 + abs(offset) / 100)
    }

    static func resistanceSlope(at offset: CGFloat) -> CGFloat {
        let resistance = 1 + abs(offset) / 100
        return 1 / (resistance * resistance)
    }

    static func travelAnimator(
        duration: TimeInterval,
        velocity: CGPoint,
        from origin: CGPoint,
        to destination: CGPoint
    ) -> UIViewPropertyAnimator {
        let timing = UISpringTimingParameters(
            dampingRatio: springDamping,
            initialVelocity: CGVector(
                dx: relativeVelocity(velocity.x, over: destination.x - origin.x),
                dy: relativeVelocity(velocity.y, over: destination.y - origin.y)
            )
        )
        return UIViewPropertyAnimator(duration: duration, timingParameters: timing)
    }

    static func relativeVelocity(_ velocity: CGFloat, over distance: CGFloat) -> CGFloat {
        abs(distance) > 0.5 ? velocity / distance : 0
    }
}

// MARK: - ImageActivityItemSource

private final class ImageActivityItemSource: NSObject, UIActivityItemSource {
    private let image: UIImage

    init(image: UIImage) {
        self.image = image
        super.init()
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        image
    }

    func activityViewController(_ activityViewController: UIActivityViewController, itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        image
    }

    func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.title = "Image"
        metadata.imageProvider = NSItemProvider(object: image)
        return metadata
    }
}

// MARK: - ZoomableImage

public struct ZoomableImage: View {
    private let uiImage: UIImage
    private let sourceCornerRadius: CGFloat
    private let expandedCornerRadius: CGFloat
    private let showsControls: Bool

    private var isActive: Bool {
        ImageViewerController.shared.activeImage === uiImage
    }

    public init(uiImage: UIImage, sourceCornerRadius: CGFloat = 0, expandedCornerRadius: CGFloat = 0, showsControls: Bool = true) {
        self.uiImage = uiImage
        self.sourceCornerRadius = sourceCornerRadius
        self.expandedCornerRadius = expandedCornerRadius
        self.showsControls = showsControls
    }

    public var body: some View {
        GeometryReader { geo in
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: geo.size.width, height: geo.size.height)
                .opacity(isActive ? 0 : 1)
                .contentShape(Rectangle())
                .onTapGesture {
                    let frame = geo.frame(in: .global)
                    ImageViewerController.shared.show(
                        image: uiImage,
                        sourceFrame: frame,
                        sourceCornerRadius: sourceCornerRadius,
                        expandedCornerRadius: expandedCornerRadius,
                        showsControls: showsControls
                    )
                }
        }
    }
}

private extension UIView {
    var firstResponderView: UIView? {
        if isFirstResponder { return self }
        for subview in subviews {
            if let responder = subview.firstResponderView { return responder }
        }
        return nil
    }
}
