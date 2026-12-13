import AppKit
import ServiceManagement
import GuardCore
import GuardPlatform
import Darwin
import OSLog

let repository = "https://github.com/wlzh/sound-guard-mac"
let statusRequest = Notification.Name("uk.869hr.SoundGuard.requestStatus")
let statusDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("uk.869hr.SoundGuard")
let recoveryLogger = Logger(subsystem: "uk.869hr.SoundGuard", category: "recovery")

final class SettingsDocument: NSView { override var isFlipped: Bool { true } }

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    let audio = SystemAudio()
    let defaults: UserDefaults
    let upgradeToken: UUID?
    init(defaults: UserDefaults = .standard, upgradeToken: UUID? = nil) {
        self.defaults = defaults
        self.upgradeToken = upgradeToken
        super.init()
    }
    lazy var controller = GuardController(audio: audio, scheduler: DeadlineScheduler(),
        preferences: Preferences.decode(defaults.data(forKey: "preferences.v1")))
    var status: NSStatusItem!
    weak var openStatusMenu: NSMenu?
    var menuCountdownTimer: Timer?
    var menuCountdownDeadline: TimeInterval?
    var settings: NSWindow?
    var about: NSWindow?
    var minutesField: NSTextField?
    var deviceButtons: [NSButton: String] = [:]
    var deviceNames: [String: String] = [:]
    var observers: [NSObjectProtocol] = []
    var lockFD: Int32 = -1
    var statusObserver: NSObjectProtocol?
    var upgradeObserver: NSObjectProtocol?
    var upgradeResult = "notRequested"
    private var upgradeCommitted = false
    var selectedSettingsPage = 0
    var settingsFeedback: NSTextField?
    var recoveryDurationField: NSTextField?
    var recoveryUnitPopup: NSPopUpButton?
    var recoveryConfirmationField: NSTextField?
    var recoveryConfirmationUnitPopup: NSPopUpButton?
    let recoveryPresenter = RecoveryPromptPresenter()
    lazy var diagnosticJournal = DiagnosticJournal(file: statusDirectory.appendingPathComponent("diagnostics.json"))
    var previewDevices: [OutputDevice]?
    var previewCurrent: OutputDevice?
    var previewState: GuardState?
    var previewVolumeAction: AutomaticVolumeAction?
    var previewRestorePercent: String?
    var displayDevice: OutputDevice? { previewCurrent ?? controller.device }
    var displayState: GuardState { previewState ?? controller.state }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.applicationIconImage = BrandAssets.icon(size: 128)
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("uk.869hr.SoundGuard")
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { showError("无法建立单实例锁目录：" + error.localizedDescription); NSApp.terminate(nil); return }
        lockFD = open(directory.appendingPathComponent("instance.lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard lockFD >= 0, flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { NSApp.terminate(nil); return }
        NSApp.setActivationPolicy(.accessory)
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatus()
        let menu = NSMenu(); menu.delegate = self; status.menu = menu
        controller.onUpdate = { [weak self] in self?.updateStatus() }
        controller.isRecoveryPromptPresented = { [weak self] id in self?.recoveryPresenter.currentPromptID == id }
        recoveryPresenter.onShown = { [weak self] timeout in
            self?.diagnosticJournal.append(DiagnosticEvent(kind: "panelShown", phase: "recoveryUI",
                message: "timeoutSeconds=\(Int(timeout))", attempt: 0))
        }
        recoveryPresenter.onClose = { [weak self] reason, elapsed in
            let visibleMilliseconds = elapsed.map { Int(($0 * 1_000).rounded()) } ?? -1
            self?.diagnosticJournal.append(DiagnosticEvent(kind: "panelClosed", phase: "recoveryUI",
                message: "reason=\(reason.rawValue) shownMilliseconds=\(visibleMilliseconds)", attempt: 0))
        }
        recoveryPresenter.onRestore = { [weak self] prompt, targetPercent in
            do { try self?.controller.restoreVolume(for: prompt.id, targetPercent: targetPercent) }
            catch { self?.showError(error.localizedDescription) }
        }
        recoveryPresenter.onKeepSilent = { [weak self] prompt, scope in
            self?.controller.keepSilent(for: prompt.id, scope: scope)
        }
        controller.onRecoveryPrompt = { [weak self] prompt in
            guard let self else { return }
            self.recoveryPresenter.show(prompt)
            recoveryLogger.notice("Recovery panel ordered; visible=\(self.recoveryPresenter.isPanelVisible, privacy: .public) appActive=\(NSApp.isActive, privacy: .public) appHidden=\(NSApp.isHidden, privacy: .public)")
        }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.controller.setSleeping(true)
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.controller.setSleeping(false)
        })
        controller.onDiagnostic = { [weak self] event in self?.diagnosticJournal.append(event) }
        diagnosticJournal.append(DiagnosticEvent(kind: "launch", phase: "start",
            message: "声音守卫 \(AppVersion.current) build \(AppVersion.build)", attempt: 0))
        let receipt = readUpgradeReceipt()
        let accepted = controller.start(upgrade: receipt?.recovery)
        if let receipt {
            upgradeResult = receipt.recovery == nil ? "noExplicitRecord" : accepted ? "accepted" : "rejected"
        }
        if upgradeToken != nil {
            diagnosticJournal.append(DiagnosticEvent(kind: "upgrade", phase: "launch", message: upgradeResult, attempt: 0))
        }
        statusObserver = DistributedNotificationCenter.default().addObserver(forName: statusRequest, object: nil, queue: .main) { [weak self] _ in
            self?.exportStatus()
        }
        upgradeObserver = DistributedNotificationCenter.default().addObserver(forName: upgradeRequest, object: nil, queue: .main) { [weak self] note in
            guard let text = note.object as? String, let token = UUID(uuidString: text) else { return }
            self?.commitUpgrade(token)
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        openStatusMenu = nil
        stopMenuCountdown()
        controller.stop()
        recoveryPresenter.close(.terminated)
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        if lockFD >= 0 { close(lockFD); lockFD = -1 }
        if let statusObserver { DistributedNotificationCenter.default().removeObserver(statusObserver) }
        if let upgradeObserver { DistributedNotificationCenter.default().removeObserver(upgradeObserver) }
    }
    private func readUpgradeReceipt() -> UpgradeReceipt? {
        guard let upgradeToken else {
            if FileManager.default.fileExists(atPath: statusDirectory.appendingPathComponent("upgrade-v1").path) {
                (try? UpgradeFiles())?.removeExpired()
            }
            return nil
        }
        upgradeResult = "rejected"
        guard let files = try? UpgradeFiles() else { return nil }
        files.removeExpired()
        guard let receipt = try? files.receipt(upgradeToken, remove: true),
              (try? UpgradeFiles.validate(receipt.ticket, token: upgradeToken)) != nil,
              receipt.error == nil, receipt.ticket.targetBuild == Int(AppVersion.build),
              (32..<receipt.ticket.targetBuild).contains(receipt.sourceBuild),
              (receipt.recovery != nil) == (receipt.ticket.expectedRecoveryID != nil),
              receipt.ticket.sourcePID > 0,
              kill(receipt.ticket.sourcePID, 0) != 0, errno == ESRCH else { return nil }
        if receipt.recovery != nil,
           (try? witnessUpgrade(receipt.ticket, files: files)) == nil { return nil }
        return receipt
    }
    private func commitUpgrade(_ token: UUID) {
        guard !upgradeCommitted, let build = Int(AppVersion.build), let files = try? UpgradeFiles(),
              let ticket = try? files.takeRequest(token),
              (try? UpgradeFiles.validate(ticket, token: token)) != nil,
              ticket.sourcePID == ProcessInfo.processInfo.processIdentifier,
              ticket.targetBuild > build else { return }
        do {
            let record = try controller.makeUpgradeRecovery(expectedID: ticket.expectedRecoveryID)
            try UpgradeFiles.validate(ticket, token: token)
            guard UpgradeFiles.now - ticket.requestedAt <= UpgradeFiles.ticketLifetime - 4 else {
                throw GuardError("升级交接剩余时间不足，旧实例继续运行")
            }
            try files.publish(UpgradeReceipt(ticket: ticket, sourceBuild: build, recovery: record, error: nil))
        } catch {
            try? files.publish(UpgradeReceipt(ticket: ticket, sourceBuild: build, recovery: nil, error: error.localizedDescription))
            return
        }
        upgradeCommitted = true
        NSApp.terminate(nil)
    }
    func exportStatus() {
        var snapshot: [String: Any] = ["pid": ProcessInfo.processInfo.processIdentifier,
            "updatedAt": Date().timeIntervalSince1970, "version": AppVersion.current,
            "state": String(describing: controller.state), "volume": controller.device.map { Double($0.volume) } ?? -1,
            "enabled": controller.preferences.enabled, "minutes": controller.preferences.minutes,
            "monitorActive": controller.monitorActive, "listeners": audio.listenerCount,
            "playbackListeners": audio.playbackListenerCount, "signalActive": audio.signalActive,
            "fullChecks": controller.fullCheckCount, "signalChecks": controller.signalCheckCount,
            "sourceChecks": audio.sourceCheckCount,
            "signalHasFreshSamples": audio.signalHasFreshSamples,
            "signalRunID": audio.signalRunID,
            "recoveryEndReason": controller.recoveryEndReason ?? "",
            "recoveryContextRetained": controller.recoveryContextRetained,
            "recoveryImplicit": controller.recoveryImplicit,
            "recoveryMonitoringActive": controller.recoveryMonitoringActive,
            "recoveryConfirmationActive": controller.recoveryConfirmationActive,
            "recoveryPanelVisible": recoveryPresenter.isPanelVisible,
            "recoveryConfiguredSeconds": controller.preferences.recoveryPromptTimeout,
            "zeroWatchSuppressed": controller.zeroWatchSuppressed,
            "recoveryRoundSilenced": controller.recoveryRoundSilenced,
            "pendingRestorePercent": controller.pendingRestorePercent ?? "",
            "menuRecoveryStatus": controller.device.flatMap {
                MenuVolumePresentation(device: $0, action: controller.menuVolumeAction)?.recoveryStatus
            } ?? "",
            "upgradeProtocol": 1,
            "upgradeRecoveryID": controller.upgradeRecoveryID?.uuidString ?? "none",
            "upgradeResult": upgradeResult,
            "lastAction": controller.lastAction,
            "build": AppVersion.build,
            "automaticRetryCount": controller.automaticRetryCount,
            "automaticRetryPending": controller.automaticRetryPending,
            "automaticRecoveryArmed": controller.automaticRecoveryArmed,
            "sustainedFault": controller.sustainedFaultMessage ?? "",
            "retryRemainingSeconds": controller.retryDeadline.map { max(0, $0 - ProcessInfo.processInfo.systemUptime) } ?? 0]
        let ages = audio.signalSampleAges
        snapshot["signalBufferAgeMilliseconds"] = ages.buffer
        snapshot["signalSoundAgeMilliseconds"] = ages.sound
        if let fault = controller.lastFault ?? diagnosticJournal.events.last(where: { $0.kind == "fault" }),
           let data = try? JSONEncoder().encode(fault), let json = try? JSONSerialization.jsonObject(with: data) {
            snapshot["lastFault"] = json
        }
        do {
            let file = statusDirectory.appendingPathComponent("status.json")
            try JSONSerialization.data(withJSONObject: snapshot, options: [.sortedKeys, .prettyPrinted]).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch { /* On-demand diagnostics must never affect protection. */ }
    }
    func updateStatus() {
        updateOpenStatusMenu()
        if let button = status?.button {
            let volume = StatusVolume(device: displayDevice, state: displayState)
            if button.image !== volume.image {
                button.image = volume.image
                button.setAccessibilityLabel(volume.accessibilityLabel)
            }
            button.setAccessibilityHelp("声音守卫：" + stateText)
        }
        if let visible = recoveryPresenter.currentPromptID, controller.recoveryPromptID != visible {
            recoveryPresenter.close(.invalidated)
        }
    }
    var stateText: String {
        switch controller.state {
        case .paused: return "保护已暂停"
        case .sleeping: return "睡眠中"
        case .retrying: return "正在释放并重建系统音频检测"
        case .checkingSignal: return "正在等待有效音频样本，尚未开始计时"
        case .unavailable: return "没有可用输出设备"
        case .excluded: return "当前设备未启用保护"
        case .unsupported: return "当前设备不支持软件音量控制"
        case .zero:
            if controller.menuVolumeAction == .remindersPaused { return "已保持静音，恢复提醒已暂停" }
            if controller.recoveryConfirmationActive { return "音量为 0，正在确认新的播放活动" }
            if controller.recoveryMonitoringActive { return "音量为 0，等待新的播放活动" }
            return controller.zeroWatchSuppressed ? "音量为 0，不再提醒新的播放" : "音量为 0，检测已休眠"
        case .muted: return "系统已静音，检测已休眠"
        case .playing: return "有播放活动，保持当前音量"
        case .waiting(let deadline):
            return "播放空闲，约 \(max(1, Int(ceil((deadline - ProcessInfo.processInfo.systemUptime) / 60)))) 分钟后归零"
        case .fault(let message): return "保护异常：" + message + (controller.automaticRecoveryArmed ? "；将自动重试" : "")
        }
    }
    func save(_ p: Preferences) {
        defaults.set(try? JSONEncoder().encode(p), forKey: "preferences.v1"); controller.configure(p)
    }
    @objc func toggleEnabled() { var p = controller.preferences; p.enabled.toggle(); save(p) }
    @objc func zeroNow() { controller.zeroNow() }
    @objc func retry() { controller.retry() }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func openGuide() {
        if let resource = Bundle.main.resourceURL?.appendingPathComponent("docs/USER_GUIDE.md"),
           FileManager.default.fileExists(atPath: resource.path) { NSWorkspace.shared.open(resource) }
        else { NSWorkspace.shared.open(URL(string: repository + "/blob/main/docs/USER_GUIDE.md")!) }
    }
    func checkbox(_ title: String, on: Bool, action: Selector) -> NSButton {
        let button = NSButton(checkboxWithTitle: title, target: self, action: action)
        button.state = on ? .on : .off; return button
    }
    func window(_ title: String, width: CGFloat, height: CGFloat) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = title; window.isReleasedWhenClosed = false; window.delegate = self; window.center(); return window
    }
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === settings {
            settings = nil; minutesField = nil; recoveryDurationField = nil; recoveryUnitPopup = nil
            recoveryConfirmationField = nil; recoveryConfirmationUnitPopup = nil
            settingsFeedback = nil; deviceButtons.removeAll(); deviceNames.removeAll()
        }
        if window === about { about = nil }
    }
    func present(_ window: NSWindow) { NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil) }
    @objc func refreshSettings() { rebuildSettings() }
    @objc func changeEnabled(_ sender: NSSwitch) { var p = controller.preferences; p.enabled = sender.state == .on; save(p) }
    @objc func changeBuiltIn(_ sender: NSSwitch) { var p = controller.preferences; p.protectBuiltIn = sender.state == .on; save(p) }
    @objc func changeDevice(_ sender: NSButton) {
        guard let key = deviceButtons[sender] else { return }
        var p = controller.preferences
        p.selectedDevices[key] = sender.state == .on ? deviceNames[key] : nil
        save(p)
    }
    @objc func changeSignal(_ sender: NSSwitch) {
        if sender.state == .on {
            let alert = UI.alert(message: "开启静音流检测？", informative: "会读取受保护设备的系统音频信号，可能出现系统音频录制权限提示。若同时开启恢复提醒，自动归零后以及音量为 0 的守望期间都会检测真实有声信号；否则归零后停止。不保存音频；开启后 CPU 开销会增加。权限拒绝或检测异常时停止相应检测，可关闭此选项恢复默认模式。")
            alert.addButton(withTitle: "开启"); alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { sender.state = .off; return }
        }
        var p = controller.preferences; p.detectSilentStream = sender.state == .on; save(p)
    }
    @objc func applyMinutes() {
        guard let raw = minutesField?.stringValue, let value = Int(raw), (1...120).contains(value) else {
            showError("请输入 1–120 的整数分钟数"); return
        }
        var p = controller.preferences; p.minutes = value; save(p)
        settingsFeedback?.stringValue = "已保存，空闲计时已重新开始。"
    }
    @objc func changeLogin(_ sender: NSSwitch) {
        do {
            if sender.state == .on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch { showError("登录启动设置失败：" + error.localizedDescription) }
        rebuildSettings()
    }
    func showError(_ message: String) { UI.alert(message: message).runModal() }
    @objc func openAuthor() { NSWorkspace.shared.open(URL(string: "https://x.com/wlzh")!) }
    @objc func openWebsite() { NSWorkspace.shared.open(URL(string: "https://869hr.uk")!) }
    @objc func openRepository() { NSWorkspace.shared.open(URL(string: repository)!) }
}

if CommandLine.arguments.dropFirst().first == "--prepare-upgrade" {
    do { try prepareUpgrade(arguments: CommandLine.arguments) }
    catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
} else if CommandLine.arguments.contains("--diagnostics") {
    let journal = DiagnosticJournal(file: statusDirectory.appendingPathComponent("diagnostics.json"))
    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(data: try encoder.encode(journal.events), encoding: .utf8)!)
} else if CommandLine.arguments.contains("--probe-signal-retry") {
    exit(runSignalRetryProbe())
} else if CommandLine.arguments.contains("--status") {
    let since = Date().timeIntervalSince1970
    DistributedNotificationCenter.default().postNotificationName(statusRequest, object: nil, userInfo: nil, deliverImmediately: true)
    var received = false
    for _ in 0..<20 {
        if let data = try? Data(contentsOf: statusDirectory.appendingPathComponent("status.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let updated = json["updatedAt"] as? Double, updated >= since {
            print(String(data: data, encoding: .utf8)!); received = true; break
        }
        Thread.sleep(forTimeInterval: 0.1)
    }
    if !received { fputs("No fresh response from the running app\n", stderr); exit(1) }
} else if CommandLine.arguments.contains("--verify-auto-zero"), CommandLine.arguments.contains("--confirm-zero") {
    let audio = SystemAudio()
    guard let device = try audio.currentDevice(), device.builtInSpeaker, device.controllable, device.volume > 0, !device.muted else {
        print("VERIFY_ABORTED: requires a manually enabled built-in speaker; no volume was changed")
        exit(1)
    }
    var preferences = Preferences(); preferences.minutes = 1
    let controller = GuardController(audio: audio, scheduler: DeadlineScheduler(), preferences: preferences)
    var previous: GuardState?
    controller.onUpdate = {
        if previous != controller.state {
            print("LIVE_STATE=\(controller.state) listeners=\(audio.listenerCount) playbackListeners=\(audio.playbackListenerCount)")
            fflush(stdout); previous = controller.state
        }
    }
    controller.start()
    RunLoop.main.run(until: Date().addingTimeInterval(75))
    let passed = controller.lastAction.hasPrefix("已自动归零") && controller.state == .zero && controller.device?.volume == 0 && audio.playbackListenerCount == 0 && !audio.signalActive
    controller.stop()
    print("AUTO_ZERO_HARDWARE=\(passed ? "PASS" : "NOT_PASSED")")
    exit(passed ? 0 : 1)
} else if let index = CommandLine.arguments.firstIndex(of: "--probe-zero"), CommandLine.arguments.count > index + 1,
   let seconds = Double(CommandLine.arguments[index + 1]), (1...3600).contains(seconds) {
    let audio = SystemAudio()
    let controller = GuardController(audio: audio, scheduler: DeadlineScheduler())
    var valid = true
    controller.onUpdate = {
        if controller.device?.volume != 0 || controller.state != .zero {
            print("PROBE_STATE=\(controller.state)")
            valid = false; controller.stop()
        }
    }
    var before = rusage(); getrusage(RUSAGE_SELF, &before)
    let start = ProcessInfo.processInfo.systemUptime
    controller.start()
    if valid { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    let elapsed = ProcessInfo.processInfo.systemUptime - start
    var after = rusage(); getrusage(RUSAGE_SELF, &after)
    func cpu(_ r: rusage) -> Double {
        Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1_000_000
    }
    print("ZERO_PROBE=\(valid ? "PASS" : "ABORTED_NONZERO_OR_FAULT") elapsed=\(elapsed) cpuPercent=\((cpu(after) - cpu(before)) / elapsed * 100) peakRSSMiB=\(Double(after.ru_maxrss) / 1048576) baselineListeners=\(audio.listenerCount) playbackListeners=\(audio.playbackListenerCount) signal=\(audio.signalActive)")
    controller.stop(); exit(valid ? 0 : 1)
} else if let index = CommandLine.arguments.firstIndex(of: "--probe-recovery-monitor"), CommandLine.arguments.count > index + 1,
          let seconds = Double(CommandLine.arguments[index + 1]), (1...3600).contains(seconds) {
    let audio = SystemAudio()
    guard let device = try audio.currentDevice(), device.controllable, device.volume == 0 else {
        print("RECOVERY_PROBE=ABORTED_REQUIRES_ZERO_VOLUME; no volume was changed"); exit(1)
    }
    var before = rusage(); getrusage(RUSAGE_SELF, &before)
    let start = ProcessInfo.processInfo.systemUptime
    do { try audio.start(); try audio.setMonitoring(device: device, signal: false) }
    catch { print("RECOVERY_PROBE=FAILED error=\(error.localizedDescription)"); audio.stop(); exit(1) }
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    let elapsed = ProcessInfo.processInfo.systemUptime - start
    var after = rusage(); getrusage(RUSAGE_SELF, &after)
    func cpu(_ r: rusage) -> Double {
        Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1_000_000
    }
    print("RECOVERY_PROBE=PASS elapsed=\(elapsed) cpuPercent=\((cpu(after) - cpu(before)) / elapsed * 100) peakRSSMiB=\(Double(after.ru_maxrss) / 1048576) listeners=\(audio.listenerCount) playbackListeners=\(audio.playbackListenerCount) signal=\(audio.signalActive)")
    try? audio.setMonitoring(device: nil, signal: false); audio.stop(); exit(0)
} else if CommandLine.arguments.contains("--diagnose") {
    let audio = SystemAudio()
    do {
        let current = try audio.currentDevice()
        let devices = try audio.devices()
        let data: [String: Any] = ["version": AppVersion.current, "build": AppVersion.build,
            "deviceCount": devices.count, "currentIsBuiltInSpeaker": current?.builtInSpeaker ?? false,
            "currentDeviceID": current?.id ?? 0, "currentRoute": current?.route ?? "",
            "volume": current.map { Double($0.volume) } ?? -1, "muted": current?.muted ?? false,
            "controllable": current?.controllable ?? false, "listeners": audio.listenerCount,
            "playback": try current.map { String(describing: try audio.playback(for: $0, signal: false)) } ?? "unavailable"]
        print(String(data: try JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
    } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
} else if CommandLine.arguments.contains("--self-test-ui") {
    let index = CommandLine.arguments.firstIndex(of: "--render-previews")
    let output = index.flatMap { CommandLine.arguments.count > $0 + 1 ? URL(fileURLWithPath: CommandLine.arguments[$0 + 1]) : nil }
    try runUIChecks(outputDirectory: output)
} else {
    var token: UUID?
    if let index = CommandLine.arguments.firstIndex(of: "--accept-upgrade") {
        guard CommandLine.arguments.indices.contains(index + 1),
              let parsed = UUID(uuidString: CommandLine.arguments[index + 1]) else {
            fputs("Invalid upgrade token\n", stderr); exit(1)
        }
        token = parsed
    }
    let app = NSApplication.shared
    let delegate = AppDelegate(upgradeToken: token); app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
