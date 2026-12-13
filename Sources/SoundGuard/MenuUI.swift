import AppKit
import GuardCore

extension AppDelegate {
    private func menuStatusDetail() -> String? {
        if case .fault(let message) = displayState {
            return message + (controller.automaticRecoveryArmed ? "；将自动重试" : "")
        }
        if case .retrying = displayState {
            return controller.automaticRetryPending
                ? "检测暂时中断，自动重试第 \(max(1, controller.automaticRetryCount)) 次"
                : "等待系统音频资源释放"
        }
        return displayDevice == nil ? "连接输出设备后自动核对" : nil
    }
    func menuWillOpen(_ menu: NSMenu) {
        if previewState == nil { controller.refresh() }
        menu.removeAllItems(); menu.autoenablesItems = false
        let volume = NSMenuItem()
        let volumeView = MenuVolumeView(device: displayDevice, target: self, action: #selector(adjustMenuVolume(_:)))
        volume.view = volumeView
        menu.addItem(volume); menu.addItem(.separator())
        let manual = item("恢复音量…", #selector(openManualRecovery), in: menu)
        manual.isHidden = true
        item("自动保护", #selector(toggleEnabled), in: menu).state = controller.preferences.enabled ? .on : .off
        item("立即归零", #selector(zeroNow), in: menu)
        let delay = NSMenuItem(title: "空闲时长：\(controller.preferences.minutes) 分钟", action: nil, keyEquivalent: "")
        let options = NSMenu(); options.autoenablesItems = false
        for minutes in [1, 3, 5, 10, 15, 30, 60, 120] {
            let choice = item("\(minutes) 分钟", #selector(selectDelay(_:)), in: options)
            choice.tag = minutes; choice.state = controller.preferences.minutes == minutes ? .on : .off
        }
        options.addItem(.separator()); item("自定义…", #selector(showGeneralSettings), in: options)
        delay.submenu = options; menu.addItem(delay)
        item("静音流也计时", #selector(toggleSignalFromMenu), in: menu).state = controller.preferences.detectSilentStream ? .on : .off
        item("播放时提示恢复", #selector(toggleRecoveryFromMenu), in: menu).state = controller.preferences.recoveryPromptEnabled ? .on : .off
        item("保护设备…", #selector(showDeviceSettings), in: menu)
        item("恢复提示应用…", #selector(showApplicationSettings), in: menu)
        let retry = item("重新核对", #selector(retry), in: menu)
        retry.isEnabled = displayState != .retrying
        menu.addItem(.separator())
        item("设置…", #selector(showSettings), in: menu, key: ",")
        item("关于声音守卫…", #selector(showAbout), in: menu)
        let help = NSMenuItem(title: "帮助与开源", action: nil, keyEquivalent: "")
        let links = NSMenu()
        item("使用文档", #selector(openGuide), in: links)
        item("显示诊断文件…", #selector(revealDiagnostics), in: links)
        item("版本记录", #selector(openReleases), in: links)
        item("GitHub 源代码", #selector(openRepository), in: links)
        help.submenu = links; menu.addItem(help)
        menu.addItem(.separator()); item("退出声音守卫", #selector(quit), in: menu, key: "q")
        openStatusMenu = menu
        updateOpenStatusMenu()
    }
    func menuDidClose(_ menu: NSMenu) {
        if openStatusMenu === menu {
            openStatusMenu = nil
            stopMenuCountdown()
        }
        for item in menu.items { item.view = nil }
    }
    func updateOpenStatusMenu() {
        guard let menu = openStatusMenu else { return }
        updateMenuHeader(in: menu)
        if let manual = menu.items.first(where: { $0.action == #selector(openManualRecovery) }) {
            let target = previewState == nil ? controller.pendingRestorePercent : previewRestorePercent
            manual.isHidden = target == nil
            manual.isEnabled = target != nil
            if let target { manual.title = "恢复音量（\(target)）…" }
        }
        menu.items.first { $0.action == #selector(zeroNow) }?.isEnabled =
            displayState != .retrying && displayState != .sleeping &&
            (displayDevice.map { controller.preferences.includes($0) && $0.controllable && $0.volume > 0 } ?? false)
    }
    @objc private func openManualRecovery() { controller.requestManualRecovery() }
    func stopMenuCountdown() {
        menuCountdownTimer?.invalidate()
        menuCountdownTimer = nil
        menuCountdownDeadline = nil
    }
    private func updateMenuHeader(in menu: NSMenu) {
        let now = ProcessInfo.processInfo.systemUptime
        let view = menu.items.first?.view as? MenuVolumeView
        view?.update(device: displayDevice, state: displayState,
            action: previewState == nil ? controller.menuVolumeAction : previewVolumeAction,
            statusDetail: menuStatusDetail(), now: now)
        guard case .waiting(let deadline) = displayState, deadline > now else {
            stopMenuCountdown()
            return
        }
        guard menuCountdownDeadline != deadline || menuCountdownTimer == nil else { return }
        stopMenuCountdown()
        menuCountdownDeadline = deadline
        let remaining = deadline - now
        // Above one minute, wake just once to cross the strict threshold.
        let delay = remaining >= 60 ? remaining - 60 + 0.01 : min(1, remaining)
        let timer = Timer(fire: Date(timeIntervalSinceNow: delay), interval: 0, repeats: false) { [weak self] fired in
            guard let self, self.menuCountdownTimer === fired else { return }
            self.stopMenuCountdown()
            if let menu = self.openStatusMenu { self.updateMenuHeader(in: menu) }
        }
        menuCountdownTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
    }
    @objc private func adjustMenuVolume(_ sender: NSSlider) {
        guard let view = openStatusMenu?.items.first?.view as? MenuVolumeView, view.slider === sender, sender.isEnabled,
              let device = displayDevice, view.matches(device) else { return }
        let percent = Int(sender.doubleValue.rounded())
        guard percent != MenuVolumePresentation.percent(device.volume) else { return }
        do { try controller.adjustOutputVolume(for: device, percent: percent) }
        catch { view.showWriteFailure(error.localizedDescription) }
    }
    @discardableResult func item(_ title: String, _ action: Selector, in menu: NSMenu, key: String = "") -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
        entry.target = self; menu.addItem(entry); return entry
    }
    @objc func selectDelay(_ sender: NSMenuItem) {
        guard (1...120).contains(sender.tag) else { return }
        var p = controller.preferences; p.minutes = sender.tag; save(p)
        minutesField?.stringValue = String(p.minutes)
    }
    @objc func toggleSignalFromMenu() {
        let control = NSSwitch(); control.state = controller.preferences.detectSilentStream ? .off : .on
        changeSignal(control)
    }
    @objc func toggleRecoveryFromMenu() {
        let control = NSSwitch(); control.state = controller.preferences.recoveryPromptEnabled ? .off : .on
        changeRecoveryPrompt(control)
    }
    @objc func openReleases() { NSWorkspace.shared.open(URL(string: repository + "/releases")!) }
    @objc func revealDiagnostics() {
        NSWorkspace.shared.activateFileViewerSelecting([statusDirectory.appendingPathComponent("diagnostics.json")])
    }
}

final class MenuVolumeView: NSView {
    static let size = NSSize(width: 316, height: 90)
    let slider: NSSlider
    let title = UI.label("", size: 14, weight: .semibold)
    let value = UI.label("", size: 16, weight: .semibold)
    let valueQualifier = UI.label("", size: 12, weight: .medium)
    let detail = UI.label("", size: 13, weight: .medium)
    let context = UI.label("", size: 12, color: .secondaryLabelColor)
    let note = UI.label("", size: 12, color: .secondaryLabelColor)
    let inlineDevice = UI.label("", size: 12, color: .secondaryLabelColor)
    private let footer = NSStackView()
    private let initialDevice: OutputDevice?
    private var blocked = false

    init(device: OutputDevice?, target: AnyObject?, action: Selector?) {
        initialDevice = device
        slider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: target, action: action)
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        widthAnchor.constraint(equalToConstant: Self.size.width).isActive = true
        heightAnchor.constraint(equalToConstant: Self.size.height).isActive = true
        value.alignment = .right
        value.font = .monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
        detail.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        value.setContentCompressionResistancePriority(.required, for: .horizontal)
        valueQualifier.setContentCompressionResistancePriority(.required, for: .horizontal)
        slider.isContinuous = true
        slider.setAccessibilityLabel("系统音量")
        for field in [title, value, valueQualifier, detail, context, note, inlineDevice] {
            field.maximumNumberOfLines = 1
            field.lineBreakMode = .byTruncatingTail
        }
        for field in [note, inlineDevice] {
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        context.setContentCompressionResistancePriority(.required, for: .horizontal)
        context.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        footer.distribution = .fill
        footer.alignment = .firstBaseline
        footer.spacing = 10
        footer.addArrangedSubview(context)
        footer.addArrangedSubview(inlineDevice)
        let reading = NSStackView(views: [valueQualifier, value])
        reading.alignment = .firstBaseline
        reading.spacing = 5
        let firstLine = NSView()
        for view in [title as NSView, reading] {
            view.translatesAutoresizingMaskIntoConstraints = false
            firstLine.addSubview(view)
        }
        let rows = NSStackView(views: [firstLine, detail, slider, footer, note])
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 2
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        for view in [firstLine, detail, slider, footer, note] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalToConstant: Self.size.width - 28).isActive = true
        }
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            rows.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            title.leadingAnchor.constraint(equalTo: firstLine.leadingAnchor),
            title.firstBaselineAnchor.constraint(equalTo: value.firstBaselineAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: reading.leadingAnchor, constant: -8),
            reading.topAnchor.constraint(equalTo: firstLine.topAnchor),
            reading.bottomAnchor.constraint(equalTo: firstLine.bottomAnchor),
            reading.trailingAnchor.constraint(equalTo: firstLine.trailingAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func matches(_ device: OutputDevice) -> Bool {
        device.id == initialDevice?.id && device.selectionID == initialDevice?.selectionID
    }
    func update(device: OutputDevice?, state: GuardState, action: AutomaticVolumeAction? = nil,
                statusDetail: String? = nil, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let stateTitle = GuardPresentation.headline(state, now: now)
        let presentation = device.flatMap { MenuVolumePresentation(device: $0, action: action) }
        let directVolumeState = state == .zero || (state == .muted && device?.muted == true)
        let duplicateUnavailable = (state == .unsupported && presentation == nil) || (state == .unavailable && device == nil)
        let contextTitle = directVolumeState || duplicateUnavailable ? nil : stateTitle
        let sharesFooter = contextTitle != nil && statusDetail == nil && device != nil
        set(context, contextTitle)
        set(inlineDevice, sharesFooter ? device?.name : nil)
        set(note, sharesFooter ? nil : statusDetail ?? device?.name)
        footer.isHidden = contextTitle == nil
        guard !blocked else { return }
        if let device, !matches(device), initialDevice != nil {
            showUnavailable("设备已切换，请重新打开菜单")
            blocked = true
            return
        }
        if state == .retrying || state == .sleeping {
            showUnavailable("暂不可调节"); return
        }
        if case .fault = state { showUnavailable("暂不可调节"); return }
        guard let device else { showUnavailable("无可用输出"); return }
        guard let presentation else {
            let reason = device.controllable
                ? (device.muted ? "设定音量未知" : "当前音量不可读")
                : (device.muted ? "设定音量未知，此设备不支持调节" : "此设备不支持调节")
            showUnavailable(reason, title: device.muted ? "系统静音" : "系统音量")
            return
        }
        guard matches(device) else { showUnavailable("请重新打开菜单"); return }
        slider.isEnabled = true
        slider.isHidden = false
        if Int(slider.doubleValue.rounded()) != presentation.percent { slider.doubleValue = Double(presentation.percent) }
        set(title, presentation.automaticTitle ?? (presentation.muted ? "系统静音" : "系统音量"))
        set(value, presentation.number)
        let zeroAndMute: Bool
        if case .zero? = action { zeroAndMute = presentation.automaticTitle != nil } else { zeroAndMute = false }
        set(valueQualifier, presentation.muted ? (zeroAndMute ? "静音 · 设定音量" : "设定音量") : nil)
        set(detail, presentation.recoveryStatus)
        slider.setAccessibilityValueDescription(presentation.accessibilityValue)
        slider.toolTip = device.muted ? "调节音量不会解除系统静音" : nil
    }
    func showWriteFailure(_ message: String) {
        blocked = true
        showUnavailable("未能调节，请重新打开菜单")
        value.toolTip = message
    }
    private func showUnavailable(_ message: String, title heading: String = "系统音量") {
        slider.isEnabled = false
        slider.isHidden = true
        set(title, heading)
        // Retain the baseline anchor even when there is no reading.
        set(value, "")
        set(valueQualifier, nil)
        set(detail, message)
        slider.setAccessibilityValueDescription(message)
        slider.toolTip = nil
    }
    private func set(_ field: NSTextField, _ text: String?) {
        let string = text ?? ""
        if field.stringValue != string {
            field.stringValue = string
            field.toolTip = text
            field.setAccessibilityLabel(text)
        }
        field.isHidden = text == nil
    }
}
