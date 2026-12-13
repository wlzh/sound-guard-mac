import AppKit
import ApplicationServices
import GuardCore

enum PlaybackScreenLocator {
    static var trusted: Bool { AXIsProcessTrusted() }

    static func requestPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func screen(for processes: [PlaybackProcess]) -> NSScreen {
        screen(for: processes, accessibilityTrusted: trusted)
    }

    static func screen(for processes: [PlaybackProcess], accessibilityTrusted: Bool) -> NSScreen {
        if accessibilityTrusted {
            for process in processes {
                let pid = owningApplication(for: process.pid)?.processIdentifier ?? process.pid
                guard let bounds = windowBounds(pid: pid) else { continue }
                if let screen = NSScreen.screens.max(by: {
                    intersectionArea($0, bounds) < intersectionArea($1, bounds)
                }), intersectionArea(screen, bounds) > 0 { return screen }
            }
        }
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main ?? NSScreen.screens[0]
    }

    static func appName(for processes: [PlaybackProcess]) -> String {
        for process in processes {
            if let app = owningApplication(for: process.pid),
               let name = app.localizedName, !name.isEmpty { return name }
        }
        return "某个 App"
    }

    static func appDescriptor(for process: PlaybackProcess) -> IgnoredRecoveryApp? {
        if process.bundleIdentifier != nil || process.bundlePath != nil {
            return IgnoredRecoveryApp(bundleIdentifier: process.bundleIdentifier,
                                      bundlePath: process.bundlePath,
                                      name: process.name ?? "未命名 App")
        }
        guard process.pid > 0, let app = owningApplication(for: process.pid) else { return nil }
        let path = app.bundleURL?.standardizedFileURL.path
        guard app.bundleIdentifier != nil || path != nil else { return nil }
        return IgnoredRecoveryApp(bundleIdentifier: app.bundleIdentifier, bundlePath: path,
                                  name: app.localizedName ?? "未命名 App")
    }

    static func runningApplicationDescriptors() -> [IgnoredRecoveryApp] {
        var identities = Set<String>()
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard !app.isTerminated, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
            let path = app.bundleURL?.standardizedFileURL.path
            guard app.bundleIdentifier != nil || path?.hasSuffix(".app") == true else { return nil }
            let descriptor = IgnoredRecoveryApp(bundleIdentifier: app.bundleIdentifier, bundlePath: path,
                                                 name: app.localizedName ?? "未命名 App")
            guard let identity = descriptor.identity, identities.insert(identity).inserted else { return nil }
            return descriptor
        }.sorted { lhs, rhs in
            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return (lhs.identity ?? "") < (rhs.identity ?? "")
        }
    }

    private static func owningApplication(for pid: pid_t) -> NSRunningApplication? {
        guard pid > 0, let direct = NSRunningApplication(processIdentifier: pid) else { return nil }
        if direct.activationPolicy == .regular { return direct }
        guard let path = direct.bundleURL?.standardizedFileURL.path else { return direct }
        let parts = URL(fileURLWithPath: path).pathComponents
        guard let appIndex = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return direct }
        let outerPath = NSString.path(withComponents: Array(parts.prefix(through: appIndex)))
        return NSWorkspace.shared.runningApplications.first {
            $0.activationPolicy == .regular && $0.bundleURL?.standardizedFileURL.path == outerPath
        } ?? direct
    }

    private static func windowBounds(pid: pid_t) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, attribute as CFString, &raw) == .success,
                  let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { continue }
            let window = unsafeBitCast(raw, to: AXUIElement.self)
            var positionRaw: CFTypeRef?, sizeRaw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionRaw) == .success,
                  AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRaw) == .success,
                  let positionRaw, let sizeRaw,
                  CFGetTypeID(positionRaw) == AXValueGetTypeID(), CFGetTypeID(sizeRaw) == AXValueGetTypeID() else { continue }
            var position = CGPoint.zero, size = CGSize.zero
            guard AXValueGetValue(unsafeBitCast(positionRaw, to: AXValue.self), .cgPoint, &position),
                  AXValueGetValue(unsafeBitCast(sizeRaw, to: AXValue.self), .cgSize, &size) else { continue }
            return CGRect(origin: position, size: size)
        }
        return nil
    }

    private static func intersectionArea(_ screen: NSScreen, _ window: CGRect) -> CGFloat {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return 0 }
        let intersection = CGDisplayBounds(number).intersection(window)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }
}

final class RecoveryVolumeSlider: NSSlider {
    var onTracking: ((Bool) -> Void)?
    override func mouseDown(with event: NSEvent) {
        onTracking?(true)
        defer { onTracking?(false) }
        super.mouseDown(with: event)
    }
}

final class RecoveryPanel: NSPanel {
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

final class RecoveryPromptPresenter: NSObject, NSWindowDelegate {
    var isPanelVisible: Bool { panel?.isVisible == true }
    private var panel: NSPanel?
    private var timer: Timer?
    private var deadline = 0.0
    private var trackingStarted: TimeInterval?
    private var selectedPercent: Int?
    private var slider: RecoveryVolumeSlider?
    private var volumeLabel: NSTextField?
    private var restoreButton: NSButton?
    private var resetButton: NSButton?
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private var originalVolumeText: String { RecoveryPrompt.percentText(prompt?.volume ?? 0) }
    private var prompt: RecoveryPrompt?
    private var countdown: NSTextField?
    var onRestore: ((RecoveryPrompt, Int?) -> Void)?
    var onKeepSilent: ((RecoveryPrompt, GuardController.SilenceScope) -> Void)?
    var currentPanel: NSPanel? { panel }
    var currentPromptID: UUID? { prompt?.id }

    func show(_ prompt: RecoveryPrompt) {
        close()
        self.prompt = prompt; deadline = now() + prompt.timeout
        let margin: CGFloat = 14, top: CGFloat = 23, bottom: CGFloat = 11
        let actionWidth: CGFloat = 164, actionGap: CGFloat = 8
        let contentWidth = 2 * actionWidth + actionGap
        let panelWidth = contentWidth + 2 * margin
        let panel = RecoveryPanel(contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: 360),
            styleMask: [.titled, .closable, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.title = "声音守卫"; panel.titleVisibility = .hidden; panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true; panel.becomesKeyOnlyIfNeeded = true; panel.level = .floating
        // Background reminders must survive NSPanel's default deactivation hiding and hidden login launch.
        panel.hidesOnDeactivate = false
        panel.canHide = false
        // 标题栏不可见，允许按住任意空白背景拖动弹窗（滑块、按钮等控件仍正常接收事件）。
        panel.isMovableByWindowBackground = true
        // accessory 应用未激活时，moveToActiveSpace 只会把面板留在 App 自己的不可见 Space 上下文（建窗在窗口服务器、但不上屏）；
        // 改为跨 Space 跟随 + 可伴随全屏显示，配合既有 orderFrontRegardless 让后台直接上屏
        // （.nonactivatingPanel/becomesKeyOnlyIfNeeded 保留，不抢用户焦点；floating 层级下 transient 本就是默认值）。
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false; panel.delegate = self
        if let closeButton = panel.standardWindowButton(.closeButton) {
            closeButton.toolTip = "仅关闭此窗口；不改变提醒设置"
            closeButton.setAccessibilityLabel("关闭恢复提示，不改变提醒设置")
        }

        var sourceNames: [String] = []
        for process in prompt.processes {
            let name = PlaybackScreenLocator.appDescriptor(for: process)?.name ??
                process.name ?? PlaybackScreenLocator.appName(for: [process])
            if !sourceNames.contains(name) { sourceNames.append(name) }
        }
        let source = prompt.manual ? "来自菜单栏手动打开" :
            "播放来源：\(sourceNames.isEmpty ? "某个 App" : sourceNames.joined(separator: "、"))"
        let eyebrow = UI.label("声音守卫 · 播放保护", size: 11, weight: .medium, color: .secondaryLabelColor)
        let sourceLine = summaryLabel(source, width: contentWidth - 50)
        let heading = UI.stack([
            UI.image(BrandAssets.icon(size: 42), size: 42),
            UI.stack([eyebrow, UI.label("要恢复声音吗？", size: 17, weight: .semibold),
                      sourceLine], spacing: 1)
        ], vertical: false, spacing: 8)
        heading.alignment = .top
        let originalPercent = Int((prompt.volume * 100).rounded())
        let volume = UI.label(originalVolumeText, size: 24, weight: .semibold)
        self.volumeLabel = volume
        volume.font = .monospacedDigitSystemFont(ofSize: 24, weight: .semibold)
        volume.alignment = .right
        let deviceLine = summaryLabel("输出：\(prompt.deviceName)", width: contentWidth - 21)
        let current = reading(title: "当前系统音量", control:
            UI.label(RecoveryPrompt.percentText(prompt.currentVolume), size: 17, weight: .semibold))
        let summary = reading(title: "恢复目标", control: volume)
        let slider = RecoveryVolumeSlider(value: Double(max(1, originalPercent)), minValue: 1, maxValue: 100,
                                          target: self, action: #selector(volumeChanged(_:)))
        slider.isContinuous = true
        slider.setAccessibilityLabel("待恢复音量，百分比；确认后生效")
        slider.onTracking = { [weak self] tracking in
            guard let self, self.prompt?.id == prompt.id else { return }
            self.setTracking(tracking)
        }
        self.slider = slider
        let reset = NSButton(title: "还原", target: self, action: #selector(resetVolume))
        reset.bezelStyle = .inline; reset.isEnabled = false
        reset.setAccessibilityLabel("还原为初始恢复目标，不立即出声")
        self.resetButton = reset
        let endpoints = UI.stack([UI.label("1%", size: 11, color: .secondaryLabelColor), NSView(),
                                  UI.label("100%", size: 11, color: .secondaryLabelColor)], vertical: false)
        let originalText = prompt.originalVolumeKnown ? "调零前 \(originalVolumeText)" : "未记录调零前音量，建议 \(originalVolumeText)"
        let original = UI.stack([UI.label(originalText, size: 11, color: .secondaryLabelColor),
                                 NSView(), reset], vertical: false)
        let controls = UI.stack([slider, endpoints, original], spacing: 1)
        for row in [endpoints, original] { row.widthAnchor.constraint(equalTo: controls.widthAnchor).isActive = true }
        slider.widthAnchor.constraint(equalTo: controls.widthAnchor).isActive = true
        let readings = UI.stack([deviceLine, current, summary], spacing: 2)
        for row in [current, summary] { row.widthAnchor.constraint(equalTo: readings.widthAnchor).isActive = true }
        let card = UI.group([readings, controls], width: contentWidth, padding: 10, spacing: 6)
        let countdown = UI.label("", size: 12, weight: .medium, color: .secondaryLabelColor)
        self.countdown = countdown
        let keep = UI.actionButton("仅本次静音", target: self, action: #selector(keepSilent), width: actionWidth)
        keep.setAccessibilityHelp("这段连续播放不再弹窗；持续停止后，新播放仍会提醒。")
        let round = UI.actionButton("保持静音，不再提醒", target: self, action: #selector(silenceRound), width: contentWidth)
        round.setAccessibilityHelp("音量保持为零时不再自动提醒。手动恢复音量后，提醒自动恢复。")
        let restore = UI.actionButton("恢复到 \(originalVolumeText)", target: self,
                                      action: #selector(restore), primary: true, width: actionWidth)
        restore.setAccessibilityLabel("确认恢复系统音量至 \(originalVolumeText)")
        self.restoreButton = restore
        let actions = UI.stack([keep, restore], vertical: false, spacing: actionGap)
        let playbackHint = UI.label("本次：连续播放不再弹；停稳后重播仍提醒。", size: 11, color: .secondaryLabelColor)
        let quietHint = UI.label("手动恢复音量后，提醒自动恢复。", size: 11, color: .secondaryLabelColor)
        let playbackActions = UI.stack([actions, playbackHint], spacing: 3)
        let quietActions = UI.stack([round, quietHint], spacing: 3)
        let body = UI.stack([heading, card, countdown, playbackActions, quietActions], spacing: 7)
        body.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        let contentHeight = ceil(body.fittingSize.height + top + bottom)
        panel.setContentSize(NSSize(width: panelWidth, height: contentHeight))
        body.translatesAutoresizingMaskIntoConstraints = false
        let root = NativeSurface(); panel.contentView = root; root.addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            body.topAnchor.constraint(equalTo: root.topAnchor, constant: top)
        ])
        panel.defaultButtonCell = nil
        panel.initialFirstResponder = keep
        slider.nextKeyView = reset
        reset.nextKeyView = keep
        keep.nextKeyView = restore
        restore.nextKeyView = round
        round.nextKeyView = slider
        self.panel = panel; updateCountdown()
        let screen = PlaybackScreenLocator.screen(for: prompt.processes)
        let visible = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: max(visible.minX, visible.maxX - panel.frame.width - 18),
                                     y: max(visible.minY, visible.maxY - panel.frame.height - 18)))
        panel.orderFrontRegardless()
        timer = Timer.scheduledTimer(timeInterval: 1, target: self, selector: #selector(updateCountdown),
                                     userInfo: nil, repeats: true)
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func reading(title: String, control: NSView) -> NSStackView {
        UI.stack([UI.label(title, size: 13, weight: .medium), NSView(), control], vertical: false, spacing: 8)
    }

    private func summaryLabel(_ text: String, width: CGFloat) -> NSTextField {
        let label = UI.label(text, size: 12, color: .secondaryLabelColor)
        label.maximumNumberOfLines = 6; label.lineBreakMode = .byWordWrapping
        label.cell?.truncatesLastVisibleLine = true
        label.preferredMaxLayoutWidth = width
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.widthAnchor.constraint(equalToConstant: width).isActive = true
        label.toolTip = text; label.setAccessibilityLabel(text)
        return label
    }

    @objc func updateCountdown() {
        let remaining = max(0, Int(ceil(deadline - (trackingStarted ?? now()))))
        countdown?.stringValue = "还剩 \(remaining) 秒 · 超时只关闭，不改变提醒设置"
        if remaining == 0 && trackingStarted == nil { close() }
    }
    func setTracking(_ tracking: Bool) {
        let now = now()
        if tracking { if trackingStarted == nil { trackingStarted = now } }
        else if let started = trackingStarted { deadline += now - started; trackingStarted = nil }
        updateCountdown()
    }
    @objc private func volumeChanged(_ sender: NSSlider) {
        guard prompt != nil, sender === slider else { return }
        selectedPercent = max(1, min(100, Int(sender.doubleValue.rounded())))
        sender.integerValue = selectedPercent!
        updateSelection()
    }
    @objc private func resetVolume() {
        selectedPercent = nil
        slider?.integerValue = max(1, Int(((prompt?.volume ?? 0) * 100).rounded()))
        updateSelection()
    }
    private func updateSelection() {
        let text = selectedPercent.map { "\($0)%" } ?? originalVolumeText
        volumeLabel?.stringValue = text
        restoreButton?.title = "恢复到 \(text)"
        restoreButton?.setAccessibilityLabel("确认恢复系统音量至 \(text)")
        resetButton?.isEnabled = selectedPercent != nil
    }
    func expireForTesting() { deadline = 0; updateCountdown() }
    @objc private func keepSilent() { chooseSilence(.playback) }
    @objc private func silenceRound() { chooseSilence(.zeroRound) }
    private func chooseSilence(_ scope: GuardController.SilenceScope) {
        guard let prompt else { return }
        close(); onKeepSilent?(prompt, scope)
    }
    @objc private func restore() {
        guard let prompt else { close(); return }
        let target = selectedPercent
        close(); onRestore?(prompt, target)
    }
    func close() {
        timer?.invalidate(); timer = nil; panel?.orderOut(nil); panel?.close(); panel = nil
        clearSelection()
    }
    func windowWillClose(_ notification: Notification) {
        timer?.invalidate(); timer = nil; panel = nil; clearSelection()
    }
    private func clearSelection() {
        prompt = nil; countdown = nil; trackingStarted = nil; selectedPercent = nil
        slider = nil; volumeLabel = nil; restoreButton = nil; resetButton = nil
    }
}
