import AppKit
import GuardCore

extension AppDelegate {
    private func menuStatus(now: TimeInterval) -> (headline: String, detail: String) {
        var detail = displayDevice?.name ?? "连接输出设备后自动核对"
        if case .fault(let message) = displayState {
            detail = message + (controller.automaticRecoveryArmed ? "；将自动重试" : "")
        }
        if case .retrying = displayState {
            detail = controller.automaticRetryPending
                ? "检测暂时中断，自动重试第 \(max(1, controller.automaticRetryCount)) 次"
                : "等待系统音频资源释放"
        }
        let headlineState: GuardState = displayState == .zero && displayDevice?.muted == true ? .muted : displayState
        return (GuardPresentation.headline(headlineState, now: now), detail)
    }
    func menuWillOpen(_ menu: NSMenu) {
        if previewState == nil { controller.refresh() }
        menu.removeAllItems(); menu.autoenablesItems = false
        let header = NSMenuItem(); header.isEnabled = false
        let (headline, detail) = menuStatus(now: ProcessInfo.processInfo.systemUptime)
        header.view = UI.menuHeader(headline: headline, detail: detail)
        let volume = NSMenuItem()
        let volumeView = MenuVolumeView(device: displayDevice, target: self, action: #selector(adjustMenuVolume(_:)))
        volume.view = volumeView
        menu.addItem(header); menu.addItem(volume); menu.addItem(.separator())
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
        (menu.items.dropFirst().first?.view as? MenuVolumeView)?.update(device: displayDevice, state: displayState,
            action: previewState == nil ? controller.menuVolumeAction : previewVolumeAction)
        menu.items.first { $0.action == #selector(zeroNow) }?.isEnabled =
            displayState != .retrying && displayState != .sleeping &&
            (displayDevice.map { controller.preferences.includes($0) && $0.controllable && $0.volume > 0 } ?? false)
    }
    func stopMenuCountdown() {
        menuCountdownTimer?.invalidate()
        menuCountdownTimer = nil
        menuCountdownDeadline = nil
    }
    private func updateMenuHeader(in menu: NSMenu) {
        let now = ProcessInfo.processInfo.systemUptime
        let (headline, detail) = menuStatus(now: now)
        (menu.items.first?.view as? MenuHeaderView)?.update(headline: headline, detail: detail)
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
        guard let view = sender.superview as? MenuVolumeView, sender.isEnabled,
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
    let slider: NSSlider
    let value = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    private let initialDevice: OutputDevice?
    private var blocked = false

    init(device: OutputDevice?, target: AnyObject?, action: Selector?) {
        initialDevice = device
        slider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: target, action: action)
        super.init(frame: NSRect(x: 0, y: 0, width: 316, height: 69))
        widthAnchor.constraint(equalToConstant: 316).isActive = true
        heightAnchor.constraint(equalToConstant: 69).isActive = true
        let label = UI.label("系统音量", size: 13, weight: .medium)
        value.alignment = .right
        value.textColor = .secondaryLabelColor
        value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        detail.textColor = .secondaryLabelColor
        detail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        slider.isContinuous = true
        slider.setAccessibilityLabel("系统音量")
        for view in [label, value, slider, detail] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            value.firstBaselineAnchor.constraint(equalTo: label.firstBaselineAnchor),
            value.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            value.widthAnchor.constraint(equalToConstant: 218),
            slider.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            slider.trailingAnchor.constraint(equalTo: value.trailingAnchor),
            slider.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 4),
            detail.topAnchor.constraint(equalTo: slider.bottomAnchor, constant: 2),
            detail.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: value.trailingAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func matches(_ device: OutputDevice) -> Bool {
        device.id == initialDevice?.id && device.selectionID == initialDevice?.selectionID
    }
    func update(device: OutputDevice?, state: GuardState, action: AutomaticVolumeAction? = nil) {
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
        guard let presentation = MenuVolumePresentation(device: device, action: action) else {
            showUnavailable(device.muted ? "系统静音 · 设定音量未知" : "此设备不支持调节"); return
        }
        guard matches(device) else { showUnavailable("请重新打开菜单"); return }
        slider.isEnabled = true
        slider.isHidden = false
        if Int(slider.doubleValue.rounded()) != presentation.percent { slider.doubleValue = Double(presentation.percent) }
        value.stringValue = presentation.value
        detail.stringValue = presentation.detail
        slider.setAccessibilityValueDescription(presentation.accessibilityValue)
        slider.toolTip = device.muted ? "调节音量不会解除系统静音" : nil
    }
    func showWriteFailure(_ message: String) {
        blocked = true
        showUnavailable("未能调节，请重新打开菜单")
        value.toolTip = message
    }
    private func showUnavailable(_ message: String) {
        slider.isEnabled = false
        slider.isHidden = true
        value.stringValue = message
        detail.stringValue = ""
        slider.setAccessibilityValueDescription(message)
        slider.toolTip = nil
    }
}
