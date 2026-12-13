import AppKit
import GuardCore

func runUIChecks(outputDirectory: URL?) throws {
    let upgradeSandbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: upgradeSandbox) }
    let exchange = try UpgradeFiles(directory: upgradeSandbox)
    let token = UUID()
    let ticket = UpgradeTicket(token: token, sourcePID: 1, targetBuild: 33, expectedRecoveryID: nil,
        boot: try UpgradeFiles.bootID(), requestedAt: UpgradeFiles.now)
    try UpgradeFiles.validate(ticket, token: token)
    precondition((try? UpgradeFiles.validate(ticket, token: UUID())) == nil)
    let expired = UpgradeTicket(token: token, sourcePID: 1, targetBuild: 33, expectedRecoveryID: nil,
        boot: ticket.boot, requestedAt: ticket.requestedAt - 60)
    precondition((try? UpgradeFiles.validate(expired, token: token)) == nil)
    let otherBoot = UpgradeTicket(token: token, sourcePID: 1, targetBuild: 33, expectedRecoveryID: nil,
        boot: UUID().uuidString, requestedAt: ticket.requestedAt)
    precondition((try? UpgradeFiles.validate(otherBoot, token: token)) == nil)
    try exchange.prepare(ticket)
    precondition((try? exchange.prepare(ticket)) == nil)
    let request = try exchange.takeRequest(token)
    precondition(request.token == token && (try? exchange.takeRequest(token)) == nil)
    let receipt = UpgradeReceipt(ticket: request, sourceBuild: 32, recovery: nil, error: nil)
    try exchange.publish(receipt)
    precondition((try? exchange.publish(receipt)) == nil)
    let receiptPath = upgradeSandbox.appendingPathComponent(token.uuidString + ".receipt")
    let attributes = try FileManager.default.attributesOfItem(atPath: receiptPath.path)
    precondition((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    let claimed = try exchange.receipt(token, remove: true)
    precondition(claimed.recovery == nil && (try? exchange.receipt(token, remove: true)) == nil)
    let malformed = Data("bad receipt".utf8)
    try malformed.write(to: receiptPath)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: receiptPath.path)
    precondition((try? exchange.receipt(token, remove: true)) == nil)
    precondition(!FileManager.default.fileExists(atPath: receiptPath.path))
    try exchange.mark(token, "receiver")
    precondition(exchange.takeMark(token, "receiver") == true)
    precondition(exchange.takeMark(token, "receiver") == nil)
    try exchange.mark(token, "witness", false)
    precondition(exchange.takeMark(token, "witness") == false)
    precondition(exchange.takeMark(token, "witness") == nil)

    _ = NSApplication.shared; NSApp.appearance = NSAppearance(named: .aqua)
    let originalPreferences = UserDefaults.standard.data(forKey: "preferences.v1")
    let suite = "uk.869hr.SoundGuard.UIChecks.\(UUID().uuidString)"
    let testDefaults = UserDefaults(suiteName: suite)!
    defer { testDefaults.removePersistentDomain(forName: suite) }
    let delegate = AppDelegate(defaults: testDefaults)
    let builtIn = OutputDevice(id: 1, uid: "demo-speaker", name: "内建扬声器", builtInSpeaker: true, volume: 0)
    let headphones = OutputDevice(id: 2, uid: "demo-headphones", name: "Studio Headphones", builtInSpeaker: false, volume: 0.3)
    delegate.previewDevices = [builtIn, headphones,
        OutputDevice(id: 3, uid: "demo-usb", name: "USB Audio", builtInSpeaker: false, volume: 0.4),
        OutputDevice(id: 4, uid: "demo-display", name: "Display Audio", builtInSpeaker: false, volume: 0, controllable: false)]
    delegate.previewCurrent = builtIn; delegate.previewState = .zero
    var p = Preferences(); p.selectedDevices[headphones.selectionID] = headphones.name
    delegate.controller.configure(p)
    precondition(BrandAssets.mark()?.isTemplate == true && BrandAssets.icon() != nil)
    let volumeImages = StatusVolume.allCases.compactMap { $0.image?.tiffRepresentation }
    precondition(volumeImages.count == 3 && Set(volumeImages).count == 3)
    precondition(StatusVolume.allCases.allSatisfy { $0.image?.isTemplate == true })
    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    delegate.status = status
    func checkStatusVolume(_ device: OutputDevice?, _ state: GuardState, _ expected: StatusVolume) {
        delegate.previewCurrent = device; delegate.previewState = state
        delegate.updateStatus()
        precondition(status.button?.image === expected.image)
        precondition(status.button?.accessibilityLabel() == expected.accessibilityLabel)
        precondition(status.button?.accessibilityHelp() == "声音守卫：" + delegate.stateText)
        precondition(status.button?.toolTip == nil)
    }
    checkStatusVolume(builtIn, .zero, .silent)
    checkStatusVolume(headphones, .playing, .audible)
    checkStatusVolume(headphones, .paused, .audible)
    checkStatusVolume(builtIn, .paused, .silent)
    checkStatusVolume(builtIn, .excluded, .silent)
    let muted = OutputDevice(id: 1, uid: builtIn.uid, name: builtIn.name, builtInSpeaker: true, volume: 0.3, muted: true)
    checkStatusVolume(muted, .muted, .silent)
    checkStatusVolume(delegate.previewDevices?.last, .unsupported, .unknown)
    checkStatusVolume(nil, .unavailable, .unknown)
    checkStatusVolume(headphones, .retrying, .unknown)
    checkStatusVolume(headphones, .waiting(60), .audible)
    checkStatusVolume(builtIn, .zero, .silent)
    NSStatusBar.system.removeStatusItem(status); delegate.status = nil
    precondition(UI.alert(message: "品牌检查").icon != nil)
    delegate.settings = delegate.window("声音守卫设置", width: 580, height: 650)
    delegate.rebuildSettings()
    precondition(delegate.minutesField?.stringValue == "5")
    delegate.showAbout(); precondition(delegate.about?.contentView?.subviews.isEmpty == false)
    let menu = NSMenu(); delegate.menuWillOpen(menu)
    precondition(menu.items.contains { $0.title == "自动保护" && $0.state == .on })
    precondition(menu.items.contains { $0.title == "静音流也计时" && $0.state == .off })
    precondition(menu.items.contains { $0.title == "播放时提示恢复" && $0.state == .off })
    precondition(menu.items.contains { $0.title == "立即归零" && !$0.isEnabled })
    precondition(menu.items.contains { $0.title == "保护设备…" && $0.action == #selector(AppDelegate.showDeviceSettings) })
    precondition(menu.items.first?.view != nil)
    let volume = menu.items[0].view as! MenuVolumeView
    precondition(menu.items[1].isSeparatorItem && volume.title.stringValue == "系统音量")
    precondition(volume.slider.isEnabled && volume.slider.isContinuous && volume.slider.doubleValue == 0)
    precondition(volume.slider.minValue == 0 && volume.slider.maxValue == 100 && volume.value.stringValue == "0%")
    let nonZero = OutputDevice(id: builtIn.id, uid: builtIn.uid, name: builtIn.name, builtInSpeaker: true, volume: 0.29)
    delegate.previewCurrent = nonZero; delegate.previewState = .playing; delegate.updateStatus()
    precondition(volume.slider.doubleValue == 29 && volume.value.stringValue == "29%")
    precondition(menu.items.contains { $0.title == "立即归零" && $0.isEnabled })
    delegate.previewCurrent = muted; delegate.previewState = .muted; delegate.updateStatus()
    precondition(volume.slider.doubleValue == 30 && volume.value.stringValue == "30%")
    precondition(volume.title.stringValue == "系统静音" && volume.valueQualifier.stringValue == "设定音量")
    let mutedZero = OutputDevice(id: builtIn.id, uid: builtIn.uid, name: builtIn.name,
        builtInSpeaker: true, volume: 0, muted: true)
    delegate.previewCurrent = mutedZero; delegate.updateStatus()
    precondition(volume.slider.doubleValue == 0 && volume.value.stringValue == "0%")
    precondition(volume.detail.stringValue.isEmpty)
    delegate.previewVolumeAction = .zero(previousVolume: 1); delegate.updateStatus()
    precondition(volume.title.stringValue == "超时自动调零" && volume.detail.stringValue == "调零前 100%，等待恢复")
    precondition(volume.valueQualifier.stringValue == "静音 · 设定音量")
    precondition(volume.slider.accessibilityValueDescription() ==
        "系统静音 · 设定音量 0%，调零前 100%，等待恢复")
    delegate.previewCurrent = builtIn; delegate.previewState = .zero; delegate.updateStatus()
    precondition(volume.value.stringValue == "0%" && volume.valueQualifier.isHidden && !volume.detail.stringValue.isEmpty)
    delegate.previewRestorePercent = "41%"
    let manualRestore = menu.items.first { $0.title == "恢复音量…" }!
    delegate.previewVolumeAction = .playbackSilenced(restoreVolume: 0.41); delegate.updateStatus()
    precondition(volume.value.stringValue == "0%" && volume.detail.stringValue == "本次保持静音，可恢复至 41%")
    precondition(manualRestore.title == "恢复音量（41%）…" && manualRestore.isEnabled && !manualRestore.isHidden)
    delegate.previewVolumeAction = .remindersPaused; delegate.updateStatus()
    precondition(volume.title.stringValue == "系统音量" && volume.value.stringValue == "0%")
    precondition(volume.detail.stringValue == "已保持静音，恢复提醒已暂停")
    precondition(manualRestore.title == "恢复音量（41%）…" && !manualRestore.isHidden)
    delegate.previewRestorePercent = nil
    delegate.previewCurrent = nonZero; delegate.previewState = .playing
    delegate.previewVolumeAction = nil; delegate.updateStatus()
    precondition(volume.value.stringValue == "29%" && volume.detail.isHidden && manualRestore.isHidden)
    delegate.previewState = .fault("read failed"); delegate.updateStatus()
    precondition(volume.slider.isHidden && volume.value.stringValue.isEmpty && volume.note.stringValue == "read failed")
    delegate.previewVolumeAction = nil
    delegate.previewCurrent = headphones; delegate.previewState = .excluded; delegate.updateStatus()
    precondition(!volume.slider.isEnabled && volume.detail.stringValue == "设备已切换，请重新打开菜单")
    delegate.previewCurrent = builtIn; delegate.previewState = .zero
    delegate.menuWillOpen(menu)
    precondition(menu.items.first { $0.title == "帮助与开源" }?.submenu?.items.contains {
        $0.title == "显示诊断文件…" && $0.action == #selector(AppDelegate.revealDiagnostics)
    } == true)
    delegate.previewState = .retrying
    let retryingMenu = NSMenu(); delegate.menuWillOpen(retryingMenu)
    precondition(retryingMenu.items.contains { $0.title == "重新核对" && !$0.isEnabled })
    precondition(retryingMenu.items.contains { $0.title == "立即归零" && !$0.isEnabled })
    delegate.menuDidClose(retryingMenu); delegate.previewState = .zero
    let unsupportedMenu = NSMenu()
    delegate.previewCurrent = delegate.previewDevices?.last; delegate.previewState = .unsupported
    delegate.menuWillOpen(unsupportedMenu)
    let unsupportedVolume = unsupportedMenu.items[0].view as! MenuVolumeView
    precondition(unsupportedVolume.slider.isHidden && unsupportedVolume.detail.stringValue == "此设备不支持调节")
    delegate.menuDidClose(unsupportedMenu)
    let countdownMenu = NSMenu()
    delegate.previewState = .waiting(ProcessInfo.processInfo.systemUptime + 60.25)
    delegate.menuWillOpen(countdownMenu)
    let countdownHeader = countdownMenu.items.first!.view as! MenuVolumeView
    let countdownTitle = countdownHeader.context
    precondition(countdownTitle.stringValue.contains("分钟"))
    let thresholdTimer = delegate.menuCountdownTimer!
    func trackMenu(until condition: () -> Bool) {
        let timeout = Date(timeIntervalSinceNow: 3)
        while !condition() && Date() < timeout {
            _ = RunLoop.main.run(mode: .eventTracking, before: min(timeout, Date(timeIntervalSinceNow: 0.05)))
        }
        precondition(condition())
    }
    trackMenu { countdownTitle.stringValue.contains("秒后归零") }
    precondition(!thresholdTimer.isValid)
    let firstSecond = countdownTitle.stringValue
    trackMenu { countdownTitle.stringValue != firstSecond }
    precondition(countdownTitle.stringValue.contains("秒后归零"))
    delegate.previewState = .waiting(ProcessInfo.processInfo.systemUptime + 0.2); delegate.updateStatus()
    precondition(countdownTitle.stringValue.contains("1 秒后归零"))
    trackMenu { delegate.menuCountdownTimer == nil }
    precondition(countdownTitle.stringValue == "空闲计时已到，等待归零")
    delegate.previewState = .waiting(ProcessInfo.processInfo.systemUptime + 45); delegate.updateStatus()
    let playbackTimer = delegate.menuCountdownTimer!
    delegate.previewState = .playing; delegate.updateStatus()
    precondition(!playbackTimer.isValid && delegate.menuCountdownTimer == nil)
    delegate.previewState = .waiting(ProcessInfo.processInfo.systemUptime + 45); delegate.updateStatus()
    let closeTimer = delegate.menuCountdownTimer!
    delegate.menuDidClose(countdownMenu); delegate.updateStatus()
    precondition(!closeTimer.isValid && delegate.menuCountdownTimer == nil)
    delegate.previewCurrent = builtIn; delegate.previewState = .zero
    func render(_ view: NSView?, name: String) throws {
        guard let directory = outputDirectory, let view else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw GuardError("Cannot render \(name)") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name + ".png"))
    }
    try render(delegate.settings?.contentView, name: "settings-general")
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    let generalViews = descendants(delegate.settings!.contentView!)
    precondition(generalViews.compactMap { $0 as? NSSwitch }.contains { $0.accessibilityLabel() == "播放时提示恢复" })
    precondition(delegate.recoveryDurationField?.stringValue == "1" && delegate.recoveryUnitPopup?.titleOfSelectedItem == "分钟")
    precondition(delegate.recoveryConfirmationField?.stringValue == "2" && delegate.recoveryConfirmationUnitPopup?.titleOfSelectedItem == "秒")
    precondition(generalViews.compactMap { $0 as? NSButton }.contains { $0.title == "权限设置…" && !$0.isEnabled })
    if let scroll = generalViews.compactMap({ $0 as? NSScrollView }).first,
       let document = scroll.documentView {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, document.frame.height - scroll.contentView.bounds.height)))
        scroll.reflectScrolledClipView(scroll.contentView)
        try render(delegate.settings?.contentView, name: "settings-recovery")
    }
    delegate.recoveryConfirmationField?.stringValue = "0.5"
    delegate.recoveryConfirmationUnitPopup?.selectItem(at: 1)
    delegate.applyRecoveryConfirmationDuration()
    precondition(delegate.controller.preferences.recoveryPlaybackConfirmationMilliseconds == 500)
    delegate.recoveryConfirmationField?.stringValue = "750"
    delegate.recoveryConfirmationUnitPopup?.selectItem(at: 0)
    delegate.applyRecoveryConfirmationDuration()
    precondition(delegate.controller.preferences.recoveryPlaybackConfirmationMilliseconds == 750)
    try render(delegate.about?.contentView, name: "about")
    let preview = NativeSurface(frame: NSRect(x: 0, y: 0, width: 316, height: 450))
    let rows = NSStackView(); rows.orientation = .vertical; rows.alignment = .leading; rows.spacing = 2
    for entry in menu.items {
        let customView: NSView?
        if entry.view is MenuVolumeView {
            let row = MenuVolumeView(device: builtIn, target: nil, action: nil)
            row.update(device: builtIn, state: .zero)
            customView = row
        } else {
            customView = nil
        }
        if let view = customView {
            view.translatesAutoresizingMaskIntoConstraints = false
            rows.addArrangedSubview(view)
        }
        else if entry.isSeparatorItem {
            let line = NSBox(); line.boxType = .separator; line.widthAnchor.constraint(equalToConstant: 288).isActive = true; rows.addArrangedSubview(line)
        } else {
            let label = UI.label(entry.title, size: 13, color: entry.isEnabled ? .labelColor : .disabledControlTextColor)
            let row = NSView(); row.addSubview(label); label.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([row.widthAnchor.constraint(equalToConstant: 316), row.heightAnchor.constraint(equalToConstant: 23),
                label.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 26), label.centerYAnchor.constraint(equalTo: row.centerYAnchor)])
            rows.addArrangedSubview(row)
        }
    }
    rows.translatesAutoresizingMaskIntoConstraints = false; preview.addSubview(rows)
    NSLayoutConstraint.activate([rows.topAnchor.constraint(equalTo: preview.topAnchor, constant: 4), rows.leadingAnchor.constraint(equalTo: preview.leadingAnchor)])
    try render(preview, name: "menu-structure")
    let longName = String(repeating: "很长的输出设备名称", count: 12)
    let longDevice = OutputDevice(id: 1, uid: builtIn.uid, name: longName, builtInSpeaker: true, volume: 1)
    let unreadable = OutputDevice(id: 1, uid: builtIn.uid, name: builtIn.name,
        builtInSpeaker: true, volume: .nan, muted: true)
    let cases: [(String, OutputDevice, GuardState, AutomaticVolumeAction?)] = [
        ("normal", nonZero, .playing, nil), ("zero", builtIn, .zero, nil),
        ("muted", muted, .muted, nil), ("auto-zero", builtIn, .zero, .zero(previousVolume: 0.47)),
        ("overlay", mutedZero, .paused, .zero(previousVolume: 1)),
        ("only-this-playback", builtIn, .zero, .playbackSilenced(restoreVolume: 0.41)),
        ("reminders-paused", builtIn, .zero, .remindersPaused),
        ("auto-mute", muted, .muted, .mute(previousVolume: 0.3)),
        ("unreadable", unreadable, .unsupported, nil),
        ("long-device", longDevice, .waiting(50), nil)
    ]
    for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        for (name, device, state, action) in cases {
            let host = NativeSurface(frame: NSRect(origin: .zero, size: MenuVolumeView.size))
            host.appearance = NSAppearance(named: appearance)
            let row = MenuVolumeView(device: device, target: nil, action: nil)
            UI.pin(row, in: host, padding: 0)
            row.update(device: device, state: state, action: action, now: 0)
            host.layoutSubtreeIfNeeded()
            for field in [row.title, row.value, row.valueQualifier, row.detail, row.context, row.note, row.inlineDevice] where !field.isHidden {
                let rect = field.convert(field.alignmentRect(forFrame: field.frame), from: field.superview)
                let inRow = field.convert(rect, to: row)
                precondition(row.bounds.insetBy(dx: -1, dy: -1).contains(inRow), "\(name): \(field.stringValue) \(inRow)")
                if field !== row.note && field !== row.inlineDevice {
                    precondition(field.frame.width >= field.intrinsicContentSize.width, "\(name): \(field.stringValue)")
                }
            }
            let titleRect = row.title.convert(row.title.bounds, to: row)
            let valueRect = row.value.convert(row.value.bounds, to: row)
            precondition(titleRect.maxX < valueRect.minX)
            if !row.slider.isHidden { precondition(row.slider.frame.width > 270) }
            if name == "long-device" {
                precondition(row.inlineDevice.toolTip == longName && row.inlineDevice.accessibilityLabel() == longName)
            }
            try render(host, name: "menu-\(name)-\(suffix)")
        }
    }
    precondition(NSScreen.screens.contains(PlaybackScreenLocator.screen(for: [PlaybackProcess(pid: 0)], accessibilityTrusted: false)))
    let recoveryPrompt = RecoveryPrompt(id: UUID(), deviceName: "内建扬声器", volume: 0.25,
        processes: [PlaybackProcess(pid: 0)], timeout: 60)
    delegate.recoveryPresenter.isOnScreen = { _ in true }
    var restored = false; var silenceScope: GuardController.SilenceScope?
    var selectedTarget: Int?
    delegate.recoveryPresenter.onRestore = { _, target in restored = true; selectedTarget = target }
    delegate.recoveryPresenter.onKeepSilent = { _, scope in silenceScope = scope }
    delegate.recoveryPresenter.show(recoveryPrompt)
    let recoveryPanel = delegate.recoveryPresenter.currentPanel!
    recoveryPanel.appearance = NSAppearance(named: .aqua); recoveryPanel.contentView?.layoutSubtreeIfNeeded()
    precondition(recoveryPanel.styleMask.contains(.nonactivatingPanel) && recoveryPanel.level == .floating)
    precondition(!recoveryPanel.hidesOnDeactivate && !recoveryPanel.canHide)
    // 回归锁：后台未激活也必须上屏（canJoinAllSpaces 跨 Space 跟随 + fullScreenAuxiliary 伴随全屏），
    // 不得回到仅激活态才上屏的 moveToActiveSpace。
    precondition(recoveryPanel.collectionBehavior == [.canJoinAllSpaces, .fullScreenAuxiliary])
    precondition(recoveryPanel.isMovableByWindowBackground && recoveryPanel.isMovable)
    precondition((recoveryPanel.contentView as? NativeSurface)?.mouseDownCanMoveWindow == true)
    precondition(recoveryPanel.frame.width == 364 && (310...420).contains(recoveryPanel.frame.height),
                 "recovery panel size: \(recoveryPanel.frame.size)")
    print("RECOVERY_PANEL_PT=\(Int(recoveryPanel.frame.width))x\(Int(recoveryPanel.frame.height))")
    let closeButton = recoveryPanel.standardWindowButton(.closeButton)!
    precondition(closeButton.toolTip == "仅关闭此窗口；不改变提醒设置")
    let recoveryViews = descendants(recoveryPanel.contentView!)
    precondition(recoveryViews.compactMap { $0 as? NSImageView }.contains { $0.image != nil })
    let recoveryLabels = recoveryViews.compactMap { $0 as? NSTextField }.map(\.stringValue)
    precondition(recoveryLabels.contains("声音守卫 · 播放保护") && recoveryLabels.contains("要恢复声音吗？") && recoveryLabels.contains("播放来源：某个 App"))
    precondition(recoveryLabels.contains("当前系统音量") && recoveryLabels.contains("0%"))
    precondition(recoveryLabels.contains("恢复目标") && recoveryLabels.contains("调零前 25%"))
    precondition(recoveryLabels.contains("手动恢复音量后，提醒自动恢复。"))
    precondition(!recoveryLabels.contains { $0.contains("本轮") })
    precondition(!recoveryViews.compactMap { $0 as? NSButton }.contains { $0.title == "不再提醒" })
    let recoveryButtons = recoveryViews.compactMap { $0 as? NSButton }.filter {
        ["仅本次静音", "恢复到 25%", "保持静音，不再提醒"].contains($0.title)
    }
    precondition(recoveryButtons.count == 3)
    let buttonRects = recoveryButtons.map { $0.alignmentRect(forFrame: $0.frame) }
    precondition(buttonRects.allSatisfy { (abs($0.width - 164) < 0.5 || abs($0.width - 336) < 0.5) && abs($0.height - 34) < 0.5 })
    let surface = recoveryPanel.contentView!
    let actionFrames = recoveryButtons.map { surface.convert($0.alignmentRect(forFrame: $0.frame), from: $0.superview) }
    for (index, rect) in actionFrames.enumerated() {
        precondition(surface.bounds.contains(rect) && !actionFrames.dropFirst(index + 1).contains { $0.intersects(rect) },
                     "panel: \(recoveryPanel.frame.size), content: \(surface.bounds), actions: \(actionFrames)")
    }
    let restoreButton = recoveryButtons.first { $0.title == "恢复到 25%" }!
    precondition(restoreButton.isBordered == false)
    precondition(recoveryButtons.allSatisfy { $0.keyEquivalent.isEmpty })
    precondition(recoveryPanel.defaultButtonCell == nil && recoveryPanel.initialFirstResponder !== restoreButton)
    precondition(recoveryLabels.contains { $0.contains("还剩 60 秒") })
    try render(recoveryPanel.contentView, name: "recovery-prompt-light")
    recoveryPanel.appearance = NSAppearance(named: .darkAqua); recoveryPanel.contentView?.layoutSubtreeIfNeeded()
    try render(recoveryPanel.contentView, name: "recovery-prompt-dark")
    let slider = recoveryViews.compactMap { $0 as? RecoveryVolumeSlider }.first!
    let reset = recoveryViews.compactMap { $0 as? NSButton }.first { $0.title == "还原" }!
    precondition(slider.minValue == 1 && slider.maxValue == 100 && slider.integerValue == 25 && !reset.isEnabled)
    for percent in [1, 12, 100] {
        slider.integerValue = percent; slider.sendAction(slider.action, to: slider.target)
        precondition(restoreButton.title == "恢复到 \(percent)%" && !restored && reset.isEnabled)
    }
    recoveryPanel.contentView?.layoutSubtreeIfNeeded()
    precondition(abs(restoreButton.alignmentRect(forFrame: restoreButton.frame).width - 164) < 0.5)
    precondition(restoreButton.intrinsicContentSize.width < restoreButton.bounds.width)
    try render(recoveryPanel.contentView, name: "recovery-prompt-selected-100")
    reset.performClick(nil)
    precondition(slider.integerValue == 25 && !reset.isEnabled && restoreButton.title == "恢复到 25%")
    restoreButton.performClick(nil)
    precondition(selectedTarget == nil)
    precondition(restored && silenceScope == nil && delegate.recoveryPresenter.currentPanel == nil)
    restored = false; delegate.recoveryPresenter.show(recoveryPrompt)
    let selectedViews = descendants(delegate.recoveryPresenter.currentPanel!.contentView!)
    let selectedSlider = selectedViews.compactMap { $0 as? RecoveryVolumeSlider }.first!
    precondition(selectedSlider.integerValue == 25)
    slider.integerValue = 90; slider.sendAction(slider.action, to: slider.target)
    precondition(selectedViews.compactMap { $0 as? NSButton }.contains { $0.title == "恢复到 25%" })
    slider.onTracking?(true)
    precondition(selectedSlider.integerValue == 25)
    selectedSlider.doubleValue = 12.4; selectedSlider.sendAction(selectedSlider.action, to: selectedSlider.target)
    precondition(selectedSlider.integerValue == 12 && !restored)
    selectedViews.compactMap { $0 as? NSButton }.first { $0.title == "恢复到 12%" }!.performClick(nil)
    precondition(restored && selectedTarget == 12)
    restored = false; delegate.recoveryPresenter.show(recoveryPrompt)
    let keepViews = descendants(delegate.recoveryPresenter.currentPanel!.contentView!)
    keepViews.compactMap { $0 as? NSButton }.first { $0.title == "仅本次静音" }!.performClick(nil)
    precondition(!restored && silenceScope == .playback && delegate.recoveryPresenter.currentPanel == nil)
    delegate.recoveryPresenter.show(recoveryPrompt)
    descendants(delegate.recoveryPresenter.currentPanel!.contentView!).compactMap { $0 as? NSButton }
        .first { $0.title == "保持静音，不再提醒" }!.performClick(nil)
    precondition(!restored && silenceScope == .zeroRound && delegate.recoveryPresenter.currentPanel == nil)
    silenceScope = nil
    var clock = 100.0
    delegate.recoveryPresenter.now = { clock }
    delegate.recoveryPresenter.show(recoveryPrompt)
    clock = 110; delegate.recoveryPresenter.setTracking(true)
    clock = 210; delegate.recoveryPresenter.updateCountdown()
    let pausedLabels = descendants(delegate.recoveryPresenter.currentPanel!.contentView!).compactMap { $0 as? NSTextField }
    precondition(pausedLabels.contains { $0.stringValue.contains("还剩 50 秒") })
    delegate.recoveryPresenter.setTracking(false)
    clock = 259; delegate.recoveryPresenter.updateCountdown()
    precondition(delegate.recoveryPresenter.currentPanel != nil)
    clock = 260; delegate.recoveryPresenter.updateCountdown()
    precondition(delegate.recoveryPresenter.currentPanel == nil && !restored && silenceScope == nil)
    var closed: [(RecoveryPromptPresenter.CloseReason, TimeInterval?)] = []
    delegate.recoveryPresenter.onClose = { closed.append(($0, $1)) }
    let presenter = delegate.recoveryPresenter
    var visible = false
    presenter.isOnScreen = { _ in visible }
    for duration in [5.0, 60.0, 600.0] {
        clock += 1
        visible = false
        let prompt = RecoveryPrompt(id: UUID(), deviceName: "内建扬声器", volume: 0.25, processes: [], timeout: duration)
        presenter.show(prompt)
        clock += 2; visible = true; presenter.updateCountdown()
        let start = clock
        let shown = presenter.currentPanel
        clock = start + 0.5; presenter.show(prompt)  // Duplicate events cannot replace or extend a window.
        precondition(presenter.currentPanel === shown)
        visible = false  // Losing visibility after start does not restart the deadline.
        clock = start + duration - 0.01; presenter.updateCountdown()
        precondition(presenter.currentPanel === shown)
        clock = start + duration; presenter.updateCountdown()
        precondition(presenter.currentPanel == nil && closed.last?.0 == .timedOut && closed.last?.1 == duration)
    }
    presenter.show(recoveryPrompt)
    clock += 3; presenter.updateCountdown()
    precondition(presenter.currentPanel == nil && closed.last?.0 == .notShown && closed.last?.1 == nil)
    presenter.isOnScreen = { _ in true }
    presenter.show(recoveryPrompt)
    let previousPanel = presenter.currentPanel!
    presenter.show(RecoveryPrompt(id: UUID(), deviceName: "内建扬声器", volume: 0.25, processes: [], timeout: 5))
    presenter.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: previousPanel))
    precondition(presenter.currentPanel != nil && presenter.currentPanel !== previousPanel && closed.last?.0 == .replaced)
    presenter.close()
    delegate.recoveryPresenter.show(RecoveryPrompt(id: UUID(), deviceName: "内建扬声器", volume: 0.001,
                                                  processes: [], timeout: 60))
    let quietViews = descendants(delegate.recoveryPresenter.currentPanel!.contentView!)
    precondition(quietViews.compactMap { $0 as? NSButton }.contains { $0.title == "恢复到 <1%" })
    delegate.recoveryPresenter.close()
    delegate.recoveryPresenter.show(RecoveryPrompt(id: UUID(), deviceName: "内建扬声器", volume: 0.25,
                                                  processes: [PlaybackProcess(pid: 0)], timeout: 60,
                                                  originalVolumeKnown: false))
    let unknownViews = descendants(delegate.recoveryPresenter.currentPanel!.contentView!)
    precondition(unknownViews.compactMap { $0 as? NSTextField }.contains {
        $0.stringValue == "未记录调零前音量，建议 25%"
    })
    precondition(unknownViews.compactMap { $0 as? RecoveryVolumeSlider }.contains { $0.integerValue == 25 })
    precondition(unknownViews.compactMap { $0 as? NSButton }.contains { $0.title == "恢复到 25%" })
    delegate.recoveryPresenter.close()
    let sources = [PlaybackProcess(pid: 42, bundleIdentifier: "com.example.Player", name: longName),
                   PlaybackProcess(pid: 4242, bundlePath: "/usr/bin/afplay", name: "afplay")]
    delegate.recoveryPresenter.show(RecoveryPrompt(id: UUID(), deviceName: longName, volume: 0.25,
        processes: sources, timeout: 60))
    let rawPathViews = descendants(delegate.recoveryPresenter.currentPanel!.contentView!)
    let source = rawPathViews.compactMap { $0 as? NSTextField }.first {
        $0.toolTip == "播放来源：\(longName)、afplay" && $0.accessibilityLabel() == $0.toolTip
    }!
    let longPanel = delegate.recoveryPresenter.currentPanel!
    let longSurface = longPanel.contentView!
    let longSlider = rawPathViews.compactMap { $0 as? RecoveryVolumeSlider }.first!
    longSlider.integerValue = 100; longSlider.sendAction(longSlider.action, to: longSlider.target)
    longSurface.layoutSubtreeIfNeeded()
    precondition(longPanel.frame.width == recoveryPanel.frame.width && longPanel.frame.height > recoveryPanel.frame.height)
    for field in [source, rawPathViews.compactMap({ $0 as? NSTextField }).first { $0.toolTip == "输出：\(longName)" }!] {
        let needed = field.attributedStringValue.boundingRect(with: NSSize(width: field.bounds.width - 4, height: 999),
            options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        precondition(field.bounds.height >= ceil(needed) - 2)
        precondition(longSurface.bounds.contains(field.convert(field.bounds, to: longSurface)))
    }
    let longRestore = rawPathViews.compactMap { $0 as? NSButton }.first { $0.title == "恢复到 100%" }!
    precondition(longRestore.intrinsicContentSize.width < longRestore.bounds.width)
    precondition(longSurface.bounds.contains(longRestore.convert(longRestore.bounds, to: longSurface)))
    precondition(!rawPathViews.compactMap { $0 as? NSButton }.contains { $0.title == "不再提醒" })
    try render(delegate.recoveryPresenter.currentPanel?.contentView, name: "recovery-prompt-multiple-sources")
    delegate.recoveryPresenter.close()
    delegate.recoveryPresenter.show(recoveryPrompt)
    delegate.recoveryPresenter.setTracking(true); delegate.recoveryPresenter.expireForTesting()
    precondition(delegate.recoveryPresenter.currentPanel != nil)
    delegate.recoveryPresenter.setTracking(false)
    precondition(delegate.recoveryPresenter.currentPanel == nil && !restored && silenceScope == nil)
    delegate.recoveryPresenter.show(recoveryPrompt); delegate.recoveryPresenter.expireForTesting()
    precondition(!restored && silenceScope == nil && delegate.recoveryPresenter.currentPanel == nil)
    delegate.recoveryPresenter.show(recoveryPrompt)
    delegate.recoveryPresenter.currentPanel!.performClose(nil)
    precondition(!restored && silenceScope == nil && delegate.recoveryPresenter.currentPanel == nil && closed.last?.0 == .dismissed)
    delegate.recoveryPresenter.show(recoveryPrompt); delegate.updateStatus()
    precondition(delegate.recoveryPresenter.currentPanel == nil && closed.last?.0 == .invalidated)
    delegate.selectedSettingsPage = 1; delegate.rebuildSettings()
    precondition(delegate.minutesField == nil && delegate.deviceButtons.count == 3)
    precondition(delegate.deviceButtons.keys.filter { !$0.isEnabled }.count == 1)
    try render(delegate.settings?.contentView, name: "settings-devices")
    delegate.selectedSettingsPage = 2; delegate.rebuildSettings()
    let appViews = descendants(delegate.settings!.contentView!)
    precondition(appViews.compactMap { $0 as? NSButton }.contains { $0.title == "从当前播放进程添加…" })
    precondition(appViews.compactMap { $0 as? NSButton }.contains { $0.title == "从正在运行的应用添加…" })
    precondition(appViews.compactMap { $0 as? NSButton }.contains { $0.title == "从 Applications 选择…" })
    var appPreferences = delegate.controller.preferences
    appPreferences.ignoredRecoveryApps = [IgnoredRecoveryApp(bundleIdentifier: "com.example.Player", name: "Player")]
    delegate.controller.configure(appPreferences); delegate.rebuildSettings()
    precondition(descendants(delegate.settings!.contentView!).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Player" })
    delegate.menuDidClose(menu); precondition(menu.items.first?.view == nil)
    delegate.about?.close(); delegate.settings?.close()
    precondition(delegate.about == nil && delegate.settings == nil && delegate.settingsFeedback == nil)
    precondition(UserDefaults.standard.data(forKey: "preferences.v1") == originalPreferences)
    print("UI_CHECKS=PASS; PREFERENCES_ISOLATED=PASS; PREVIEWS=SYNTHETIC; MENU_PREVIEW=STRUCTURE_NOT_OS_SCREENSHOT")
}
