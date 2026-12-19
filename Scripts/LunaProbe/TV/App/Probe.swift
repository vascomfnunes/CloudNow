import AVFoundation
import GameController
@preconcurrency import LiveKitWebRTC
import UIKit

@main
final class ProbeApp: UIResponder, UIApplicationDelegate {
    func application(_: UIApplication, configurationForConnecting session: UISceneSession,
                     options _: UIScene.ConnectionOptions) -> UISceneConfiguration
    {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = ProbeScene.self
        return configuration
    }

    func application(_: UIApplication, didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        LKRTCInitializeSSL()
        let audioConfig = LKRTCAudioSessionConfiguration.webRTC()
        audioConfig.category = AVAudioSession.Category.playback.rawValue
        audioConfig.mode = AVAudioSession.Mode.default.rawValue
        LKRTCAudioSessionConfiguration.setWebRTC(audioConfig)
        return true
    }
}

final class ProbeScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo _: UISceneSession, options _: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let screen = UIWindow(windowScene: scene)
        screen.rootViewController = ProbeController()
        screen.makeKeyAndVisible()
        window = screen
    }
}

final class ProbeController: GCEventViewController {
    private let titleLabel = UILabel()
    private let status = UILabel()
    private let hint = UILabel()
    private let backButton = UIButton(type: .system)
    private let reloadButton = UIButton(type: .system)
    private let overlayButton = UIButton(type: .system)
    private let quitButton = UIButton(type: .system)
    private let action = UIButton(type: .system)
    private let controls = UIStackView()
    private var surface: WebSurface?
    private var insetConstraints: [NSLayoutConstraint] = []
    private var fullScreenConstraints: [NSLayoutConstraint] = []
    private var timer: Task<Void, Never>?
    private var bridge: PageBridge?
    private let video = VideoOutput()
    private var remote = ProcessInfo.processInfo.arguments.contains("--luna-page")
    private weak var preferredTarget: UIFocusEnvironment?

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let preferredTarget {
            return [preferredTarget]
        }
        if remote, let surface {
            return [surface]
        }
        return [action]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.035, green: 0.07, blue: 0.14, alpha: 1)

        titleLabel.text = "CloudNow   /   Luna lab"
        titleLabel.textColor = .systemTeal
        titleLabel.font = .preferredFont(forTextStyle: .headline)

        status.numberOfLines = 1
        status.textColor = .white
        status.font = .preferredFont(forTextStyle: .callout)

        hint.numberOfLines = 1
        hint.textColor = UIColor(white: 0.72, alpha: 1)
        hint.font = .preferredFont(forTextStyle: .caption1)

        backButton.setTitle("Back", for: .normal)
        backButton.addTarget(self, action: #selector(goBack), for: .primaryActionTriggered)
        backButton.isEnabled = false

        reloadButton.setTitle("Reload", for: .normal)
        reloadButton.addTarget(self, action: #selector(reloadPage), for: .primaryActionTriggered)
        reloadButton.isEnabled = false

        overlayButton.setTitle("Luna Menu", for: .normal)
        overlayButton.addTarget(self, action: #selector(showLunaOverlay), for: .primaryActionTriggered)
        overlayButton.isHidden = true

        quitButton.setTitle("Disconnect", for: .normal)
        quitButton.addTarget(self, action: #selector(quitToLuna), for: .primaryActionTriggered)
        quitButton.isHidden = true

        action.setTitle("Open Luna", for: .normal)
        action.addTarget(self, action: #selector(togglePage), for: .primaryActionTriggered)

        controls.axis = .horizontal
        controls.spacing = 24
        controls.alignment = .center
        controls.addArrangedSubview(overlayButton)
        controls.addArrangedSubview(quitButton)
        controls.addArrangedSubview(backButton)
        controls.addArrangedSubview(reloadButton)
        controls.addArrangedSubview(action)

        for item in [titleLabel, status, hint, controls] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: guide.topAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            status.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            status.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            status.trailingAnchor.constraint(lessThanOrEqualTo: controls.leadingAnchor, constant: -32),
            hint.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 4),
            hint.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            hint.trailingAnchor.constraint(lessThanOrEqualTo: controls.leadingAnchor, constant: -32),
            controls.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            controls.topAnchor.constraint(equalTo: guide.topAnchor),
            overlayButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 210),
            quitButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 210),
            backButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
            reloadButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 170),
            action.widthAnchor.constraint(greaterThanOrEqualToConstant: 290),
        ])
        updateHint(pageFocused: false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if surface == nil {
            start()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let surface {
            let full = surface.isStreaming && controls.isHidden
            video.layer.frame = full ? view.bounds : surface.frame
        }
    }

    private func setStreamingUI(_ active: Bool, showControls: Bool = false) {
        let full = active && !showControls
        controllerUserInteractionEnabled = !full
        for item in [titleLabel, status, hint, controls] {
            item.isHidden = full
        }
        if !insetConstraints.isEmpty, !fullScreenConstraints.isEmpty {
            NSLayoutConstraint.deactivate(full ? insetConstraints : fullScreenConstraints)
            NSLayoutConstraint.activate(full ? fullScreenConstraints : insetConstraints)
        }
        video.layer.backgroundColor = full ? UIColor.black.cgColor : nil
        view.layoutIfNeeded()
        if let surface {
            video.layer.frame = full ? view.bounds : surface.frame
        }
    }

    private func report(_ text: String) {
        status.text = text
        NSLog("LunaProbe %@", text)
    }

    private func updateControls() {
        let streaming = remote && (surface?.isStreaming == true)
        overlayButton.isHidden = !streaming
        quitButton.isHidden = !streaming
        backButton.isHidden = !remote
        reloadButton.isHidden = !remote
        backButton.isEnabled = remote && (surface?.canGoBack ?? false)
        reloadButton.isEnabled = remote
    }

    private func updateHint(pageFocused: Bool) {
        guard remote else {
            hint.text = ""
            return
        }
        let host = surface?.currentHost ?? "luna.amazon.com"
        if pageFocused {
            if surface?.isStreaming == true {
                hint.text = "\(host)   ·   Live stream connected   ·   Gamepad input active   ·   Menu: controls"
            } else {
                hint.text = "\(host)   ·   Page focused   ·   Menu: Back or controls   ·   Up at top: controls"
            }
        } else {
            hint.text = "\(host)   ·   Controls focused   ·   Press Down to navigate the page"
        }
    }

    private func moveFocus(to target: UIFocusEnvironment?) {
        preferredTarget = target
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        preferredTarget = nil
    }

    @objc private func goBack() {
        video.layer.isHidden = false
        surface?.goBack()
        moveFocus(to: surface)
    }

    @objc private func reloadPage() {
        video.layer.isHidden = false
        surface?.reload()
        moveFocus(to: surface)
    }

    @objc private func showLunaOverlay() {
        // Hide the native video layer temporarily and enable DOM navigation so Luna's own
        // Exit Game overlay is visible and clickable (which cleanly ends the cloud session).
        video.layer.isHidden = true
        surface?.isStreaming = false
        setStreamingUI(false)
        updateControls()
        moveFocus(to: surface)
        surface?.holdEscapeForOverlay()
    }

    @objc private func quitToLuna() {
        video.layer.isHidden = false
        bridge?.reset()
        surface?.isStreaming = false
        setStreamingUI(false)
        updateControls()
        surface?.loadHome()
        moveFocus(to: surface)
    }

    @objc private func togglePage() {
        remote.toggle()
        start()
    }

    private func start() {
        timer?.cancel()
        surface?.removeFromSuperview()
        bridge?.reset()
        video.layer.removeFromSuperlayer()

        let page = WebSurface(frame: .zero)
        page.translatesAutoresizingMaskIntoConstraints = false
        page.alpha = remote ? 1 : 0.01
        page.isUserInteractionEnabled = remote
        view.addSubview(page)
        insetConstraints = [
            page.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 20),
            page.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 48),
            page.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -48),
            page.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -36),
        ]
        fullScreenConstraints = [
            page.topAnchor.constraint(equalTo: view.topAnchor),
            page.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ]
        NSLayoutConstraint.activate(insetConstraints)
        surface = page
        setStreamingUI(false)

        video.layer.isHidden = false
        video.layer.frame = page.frame
        video.layer.videoGravity = .resizeAspect
        view.layer.addSublayer(video.layer)

        let pageBridge = PageBridge(page, local: !remote, video: video)
        pageBridge.onStreamingChanged = { [weak self, weak page] active in
            guard let self, let page, surface === page else { return }
            page.isStreaming = active
            if active {
                video.layer.isHidden = false
                report("Live stream connected   ·   Peer active")
                setStreamingUI(true, showControls: false)
                if !page.isFocused {
                    moveFocus(to: page)
                }
            } else {
                setStreamingUI(false)
            }
            updateControls()
            updateHint(pageFocused: page.isFocused)
        }
        bridge = pageBridge
        action.setTitle(remote ? "Run local test" : "Open Luna", for: .normal)
        action.isEnabled = remote
        updateControls()
        updateHint(pageFocused: false)
        report(remote ? "Loading Luna…" : "Waiting for WebKit…")

        page.onEvent = { [weak self, weak page] event in
            guard let self, let page, surface === page else { return }
            handle(event)
        }
        page.onFocusChanged = { [weak self, weak page] focused in
            guard let self, let page, surface === page else { return }
            if focused, page.isStreaming {
                setStreamingUI(true, showControls: false)
            }
            updateHint(pageFocused: focused)
        }
        page.onExitFocus = { [weak self, weak page] in
            guard let self else { return }
            if page?.isStreaming == true {
                setStreamingUI(true, showControls: true)
                updateControls()
                moveFocus(to: overlayButton)
                return
            }
            moveFocus(to: backButton.isEnabled ? backButton : reloadButton)
        }
        page.onTextInput = { [weak self] type, label, placeholder in
            self?.presentTextInput(type: type, label: label, placeholder: placeholder)
        }

        guard remote ? page.startLuna() : page.startLocal() else {
            complete("WebKit unavailable on this runtime.")
            return
        }
        if remote {
            moveFocus(to: page)
        }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(50))
            guard !Task.isCancelled else { return }
            self?.complete("Timed out waiting for the page or bridge.")
        }
    }

    private func presentTextInput(type: String, label: String, placeholder: String) {
        guard presentedViewController == nil else { return }
        let title = !label.isEmpty ? label : (!placeholder.isEmpty ? placeholder : (type == "password" ? "Password" : "Enter text"))
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = placeholder
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.isSecureTextEntry = (type == "password")
            field.returnKeyType = .done
            switch type {
            case "email": field.keyboardType = .emailAddress
            case "number": field.keyboardType = .numberPad
            case "tel": field.keyboardType = .phonePad
            case "url": field.keyboardType = .URL
            default: field.keyboardType = .default
            }
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Done", style: .default) { [weak self] _ in
            guard let value = alert.textFields?.first?.text else { return }
            self?.surface?.setInputText(value)
        })
        present(alert, animated: true)
    }

    private func complete(_ text: String) {
        timer?.cancel()
        action.isEnabled = true
        updateControls()
        updateHint(pageFocused: surface?.isFocused ?? false)
        setNeedsFocusUpdate()
        report(text)
    }

    private func handle(_ event: String) {
        updateControls()
        switch event {
        case "reset":
            bridge?.reset()
            updateHint(pageFocused: surface?.isFocused ?? false)
        case "connected": report("JavaScript peers connected. Checking video and both channels…")
        case "passed": complete("Passed   ·   JavaScript peers   ·   1080p   ·   Two channel round trips")
        case "failed-test": complete("Local WebRTC test failed.")
        case "offer-ok": complete("Luna page   ·   Native offer verified   ·   Peer closed")
        case "offer-failed": complete("Luna page   ·   Offer check failed")
        case "rtc" where ProcessInfo.processInfo.arguments.contains("--check-offer"): break
        case "rtc": complete("Luna page loaded   ·   Native peer bridge available")
        case "loaded", "no-rtc": complete("Page loaded without the peer bridge.")
        case "terminated", "failed":
            bridge?.reset()
            complete("WebKit could not load or keep the page open.")
        default: break
        }
    }
}
