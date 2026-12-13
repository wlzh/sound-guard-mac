import Dispatch
import Foundation

public protocol AudioService: AnyObject {
    var onChange: (() -> Void)? { get set }
    var onSignalCheck: (() -> Void)? { get set }
    var signalRunID: UInt64 { get }
    var outputRouteGeneration: UInt64 { get }
    func start() throws
    func stop()
    func currentDevice() throws -> OutputDevice?
    func devices() throws -> [OutputDevice]
    func setMonitoring(device: OutputDevice?, signal: Bool) throws
    func playback(for device: OutputDevice, signal: Bool) throws -> Playback
    func playingProcesses(for device: OutputDevice) throws -> [PlaybackProcess]
    func watchSignalSources(_ enabled: Bool) -> Bool
    func signalSourcesMayHaveChanged(for device: OutputDevice) -> Bool
    func volumeSnapshot(for device: OutputDevice) throws -> VolumeSnapshot
    func upgradeOutput(for device: OutputDevice) throws -> UpgradeOutput
    func zero(_ expected: OutputDevice) throws -> VolumeSnapshot
    func setOutputVolume(_ expected: OutputDevice, percent: Int) throws -> OutputDevice
    func restore(_ expectedZero: OutputDevice, snapshot: VolumeSnapshot) throws
}

public protocol GuardScheduler: AnyObject {
    func schedule(at deadline: TimeInterval, action: @escaping () -> Void)
    func cancel()
}

/// Main-queue confined coordinator; the platform owns audio callbacks, never the policy.
public final class GuardController {
    public var onUpdate: (() -> Void)?
    public var onRecoveryPrompt: ((RecoveryPrompt) -> Void)?
    public var onDiagnostic: ((DiagnosticEvent) -> Void)?
    public private(set) var lastFault: DiagnosticEvent?
    public private(set) var automaticRetryCount = 0
    public private(set) var retryDeadline: TimeInterval?
    public private(set) var automaticRetryPending = false
    public private(set) var preferences: Preferences
    public private(set) var device: OutputDevice?
    public var menuVolumeAction: AutomaticVolumeAction? {
        guard let record = automaticZero, let device,
              record.matches(device, generation: audio.outputRouteGeneration) else { return nil }
        return .zero(previousVolume: record.previousVolume)
    }
    public private(set) var state: GuardState = .unavailable
    public private(set) var lastAction = "尚未自动归零"
    public private(set) var monitorActive = false
    public private(set) var recoveryMonitoringActive = false
    public private(set) var recoveryEndReason: String?
    public private(set) var sustainedFaultMessage: String?
    /// Detection faults self-heal automatically; only latched volume-write faults need a manual retry.
    public var automaticRecoveryArmed: Bool { running && writeFault == nil }
    public var recoveryPromptID: UUID? { retryPending || recovery?.promptInvalidated == true ? nil : recovery?.id }
    public var recoveryContextRetained: Bool { recovery != nil }
    public var recoveryConfirmationActive: Bool { recovery?.candidateSince != nil }
    /// True when the retained context was armed by zero-watch rather than by our own auto-zero write.
    public var recoveryImplicit: Bool { recovery?.implicit == true }
    public var upgradeRecoveryID: UUID? { recovery.flatMap { $0.implicit ? nil : $0.id } }
    /// True after an explicit keep-silent or manual zero decision, until that device leaves volume zero.
    public var zeroWatchSuppressed: Bool { silencedZeroKey != nil }
    public private(set) var policy = IdlePolicy()
    private let audio: AudioService
    private let scheduler: GuardScheduler
    private let now: () -> TimeInterval
    private var sleeping = false
    private var running = false
    private var retryPending = false
    private var generation = 0
    private var signalRunID: UInt64?
    private var sourceWatchAvailable = false
    public private(set) var fullCheckCount = 0
    public private(set) var signalCheckCount = 0
    private var writeFault: String?
    private var detectionFault: String?
    private var healthySince: TimeInterval?
    private var awaitingHealthy = false
    private var phase = "start"
    private var heartbeatTimer: DispatchSourceTimer?
    private var sustainedFaultCycles = 0
    private static let automaticDelays: [TimeInterval] = [3, 10, 30]
    private static let retryCooldown: TimeInterval = 3
    /// Periodic self-check cadence: re-verifies state without notifications and rebuilds latched detection faults.
    private static let heartbeatInterval: TimeInterval = 30
    /// Breadcrumb cadence for a fault that keeps coming back after every watchdog rebuild.
    private static let sustainedFaultLogEvery = 20
    private struct RecoveryContext {
        let id: UUID
        let zeroDevice: OutputDevice
        let originalVolume: VolumeSnapshot
        let implicit: Bool
        let volumeKnown: Bool
        var routeGeneration: UInt64? = nil
        var upgraded: UpgradeRecovery? = nil
        var playbackWasActive = false
        var playbackWasIgnoredOnly = false
        var promptInvalidated = false
        var candidateSince: TimeInterval?
    }
    private var recovery: RecoveryContext?
    // Display provenance is independent of recovery eligibility and is never persisted.
    private struct AutomaticZero {
        let id: UInt32
        let selectionID: String
        let generation: UInt64
        let previousVolume: Float

        func matches(_ device: OutputDevice, generation: UInt64) -> Bool {
            self.generation == generation && id == device.id && selectionID == device.selectionID &&
                device.controllable && device.volume == 0
        }
    }
    private var automaticZero: AutomaticZero?
    /// Last observed non-zero channel snapshot per device UID, reused by zero-watch prompts.
    private var lastNonZeroSnapshots: [String: VolumeSnapshot] = [:]
    /// Device whose zero state the user explicitly silenced; zero-watch stays off for it at volume 0.
    private var silencedZeroKey: String?
    /// Deduplicates implicitWatch diagnostics while a persistent monitoring failure keeps re-arming.
    private var implicitWatchLogged = false
    public init(audio: AudioService, scheduler: GuardScheduler, preferences: Preferences = .init(),
                now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.audio = audio; self.scheduler = scheduler; self.preferences = preferences; self.now = now
    }
    public func start() { start(upgrade: nil) }

    public func makeUpgradeRecovery(expectedID: UUID?) throws -> UpgradeRecovery? {
        guard running, !sleeping, !retryPending, writeFault == nil, detectionFault == nil,
              expectedID == upgradeRecoveryID else { throw GuardError("升级前恢复记录或检测状态已变化") }
        guard let expectedID, let saved = recovery, saved.id == expectedID else { return nil }
        let routeGeneration = audio.outputRouteGeneration
        guard saved.routeGeneration == routeGeneration,
              let current = try audio.currentDevice(), current.id == saved.zeroDevice.id,
              current.uid == saved.zeroDevice.uid, current.route == saved.zeroDevice.route,
              current.muted == saved.zeroDevice.muted, current.volume == 0 else {
            throw GuardError("升级前输出、音量或静音状态已变化")
        }
        let output = try audio.upgradeOutput(for: current)
        let handoff = UpgradeRecovery(deviceID: current.id, uid: current.uid, route: current.route,
            muted: current.muted, layout: output.layout, originalBits: saved.originalVolume.values.map(\.bitPattern),
            preferencesDigest: try UpgradeRecovery.digest(preferences), playbackWasActive: saved.playbackWasActive,
            playbackWasIgnoredOnly: saved.playbackWasIgnoredOnly)
        guard saved.originalVolume.controlLayout == output.layout,
              handoff.matches(current, output, preferences: preferences),
              audio.outputRouteGeneration == routeGeneration, try audio.currentDevice() == current else {
            throw GuardError("升级前输出或音量通道无法验证")
        }
        return handoff
    }

    @discardableResult
    public func start(upgrade: UpgradeRecovery?) -> Bool {
        guard !running else { return false }
        detectionFault = nil; automaticRetryCount = 0; healthySince = nil; awaitingHealthy = false
        sustainedFaultMessage = nil; sustainedFaultCycles = 0
        running = true
        audio.onChange = { [weak self] in self?.refresh() }
        audio.onSignalCheck = { [weak self] in self?.refresh(signalOnly: true) }
        startHeartbeat()
        var accepted = false
        do {
            try audio.start()
            if let upgrade {
                do {
                    let routeGeneration = audio.outputRouteGeneration
                    if let current = try audio.currentDevice(),
                       upgrade.matches(current, try audio.upgradeOutput(for: current), preferences: preferences),
                       audio.outputRouteGeneration == routeGeneration, try audio.currentDevice() == current {
                        recovery = RecoveryContext(id: UUID(), zeroDevice: current, originalVolume: upgrade.snapshot,
                            implicit: false, volumeKnown: true, routeGeneration: routeGeneration, upgraded: upgrade,
                            playbackWasActive: upgrade.playbackWasActive, playbackWasIgnoredOnly: upgrade.playbackWasIgnoredOnly)
                        automaticZero = AutomaticZero(id: current.id, selectionID: current.selectionID,
                            generation: routeGeneration, previousVolume: upgrade.snapshot.displayVolume)
                        recoveryEndReason = nil
                        lastAction = "已接续升级前的自动归零记录"
                        accepted = true
                    }
                } catch { record("upgradeReadFailed", "升级恢复检查未通过") }
            }
            refresh()
        } catch { fail(error) }
        return accepted && recovery?.upgraded != nil
    }
    public func stop() {
        record("stop", "应用退出")
        running = false; retryPending = false; invalidate(); audio.onChange = nil; audio.stop(); monitorActive = false
        audio.onSignalCheck = nil; signalRunID = nil
        recoveryMonitoringActive = false; recovery = nil; automaticZero = nil
        retryDeadline = nil; automaticRetryPending = false
        stopHeartbeat(); sustainedFaultMessage = nil; sustainedFaultCycles = 0
        silencedZeroKey = nil; lastNonZeroSnapshots.removeAll(); implicitWatchLogged = false
    }
    deinit { stopHeartbeat() }
    public func configure(_ value: Preferences) {
        let detectionModeChanged = value.detectSilentStream != preferences.detectSilentStream
        let confirmationChanged = value.recoveryPlaybackConfirmationMilliseconds != preferences.recoveryPlaybackConfirmationMilliseconds
        let ignoredAppsChanged = value.ignoredRecoveryApps != preferences.ignoredRecoveryApps
        let changed = value != preferences
        let needsRestart = retryPending || detectionFault != nil
        preferences = value; policy.reset()
        if !value.enabled || !value.recoveryPromptEnabled || detectionModeChanged ||
           recovery.map({ !value.includes($0.zeroDevice) }) == true {
            if recovery != nil { recoveryEndReason = "保护或恢复设置已变更" }
            recovery = nil
        }
        else if confirmationChanged || ignoredAppsChanged {
            recovery?.candidateSince = nil; recovery?.playbackWasActive = false; recovery?.playbackWasIgnoredOnly = false
            recovery?.promptInvalidated = ignoredAppsChanged
        }
        if changed {
            record("settings", "设置变更，取消旧重试任务")
            automaticRetryCount = 0; healthySince = nil; detectionFault = nil
            if retryPending { retryPending = false; automaticRetryPending = false; retryDeadline = nil; invalidate() }
            if needsRestart && running && !sleeping {
                restartAudio(after: value.enabled ? Self.retryCooldown : 0, preservingRecovery: true); return
            }
        }
        refresh()
    }
    public func setSleeping(_ value: Bool) {
        sleeping = value; policy.reset()
        if value {
            record("sleep", "系统进入睡眠")
            automaticZero = nil
            recovery = nil; recoveryEndReason = "系统进入睡眠"
            retryPending = false; automaticRetryPending = false; retryDeadline = nil
            invalidate(); audio.stop(); monitorActive = false; recoveryMonitoringActive = false
            healthySince = nil; state = .sleeping; onUpdate?()
        } else {
            record("wake", "系统唤醒，重新建立监听")
            automaticRetryCount = 0; detectionFault = nil
            restartAudio(after: 0)
        }
    }
    public func retry() {
        guard running, !sleeping, !retryPending else { return }
        record("manualRetry", "用户重新核对；此前状态：\(String(describing: state))")
        automaticRetryCount = 0; writeFault = nil; detectionFault = nil; healthySince = nil
        restartAudio(after: Self.retryCooldown, preservingRecovery: true)
    }
    public func refresh() { refresh(signalOnly: false) }

    private func refresh(signalOnly: Bool, observedPlayingOn: UInt64? = nil) {
        guard running, !sleeping, !retryPending else { return }
        if signalOnly {
            guard preferences.detectSilentStream, monitorActive || recoveryMonitoringActive,
                  signalRunID == audio.signalRunID, writeFault == nil, detectionFault == nil else { return }
            signalCheckCount += 1
        } else {
            fullCheckCount += 1
        }
        if let message = writeFault ?? detectionFault {
            state = .fault(message); onUpdate?(); return
        }
        let previousState = state
        if !signalOnly { invalidate() }
        do {
            if !signalOnly { try reconcileOutput() }
            let active = monitorActive
            let recovering = recoveryMonitoringActive
            phase = "playback"
            let playback: Playback = active ? try audio.playback(for: device!, signal: preferences.detectSilentStream) : .unknown
            let due = policy.evaluate(device: device, playback: playback, preferences: preferences, sleeping: sleeping, now: now())
            state = policy.state
            if case .fault(let message) = state { throw GuardError(message, retryable: playback == .unknown) }
            if due, let device {
                // The adapter revalidates identity, route, volume and playback immediately before writing.
                let previousVolume: VolumeSnapshot
                phase = "zero"
                do { previousVolume = try audio.zero(device) }
                catch let AudioOperationFailure.cancelled(message) {
                    record("zeroCancelled", message)
                    policy.reset(); refresh(); return
                }
                catch let AudioOperationFailure.preflight(error) { throw error }
                catch { writeFault = error.localizedDescription; throw error }
                automaticZero = AutomaticZero(id: device.id, selectionID: device.selectionID,
                    generation: audio.outputRouteGeneration, previousVolume: previousVolume.displayVolume)
                lastAction = "已自动归零 · " + DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
                record("autoZero", "自动归零成功")
                policy.reset()
                // zero() has already verified its write. Keep the snapshot across a transient follow-up read failure.
                if preferences.recoveryPromptEnabled {
                    let expectedZero = OutputDevice(id: device.id, uid: device.uid, name: device.name,
                        route: device.route, builtInSpeaker: device.builtInSpeaker, volume: 0,
                        muted: device.muted, controllable: device.controllable)
                    recovery = RecoveryContext(id: UUID(), zeroDevice: expectedZero, originalVolume: previousVolume,
                                               implicit: false, volumeKnown: true, routeGeneration: audio.outputRouteGeneration)
                }
                phase = "postZeroRead"
                self.device = try readOutput()
                if preferences.recoveryPromptEnabled, let zeroDevice = self.device,
                   zeroDevice.id == device.id, zeroDevice.selectionID == device.selectionID,
                   zeroDevice.volume == 0, !zeroDevice.muted {
                    recoveryEndReason = nil
                    do {
                        // The platform rebinds PCM at the zero boundary. Do not reuse audible
                        // samples or callbacks from the protection run as recovery evidence.
                        try audio.setMonitoring(device: zeroDevice, signal: preferences.detectSilentStream)
                        recoveryMonitoringActive = true
                        synchronizeSignalRun()
                    } catch {
                        phase = "recoveryMonitor"
                        if (error as? GuardError)?.retryable == true { fail(error); return }
                        recordFault(error)
                        recoveryEndReason = "恢复检测启动失败：" + error.localizedDescription
                        recovery = nil; recoveryMonitoringActive = false
                        try? audio.setMonitoring(device: nil, signal: false)
                    }
                } else {
                    recovery = nil; try audio.setMonitoring(device: nil, signal: false)
                    recoveryMonitoringActive = false
                }
                monitorActive = false; state = .zero
            } else if recovering, var saved = recovery, let current = self.device {
                phase = "recoveryPlayback"
                var promptProcesses: [PlaybackProcess]?
                let playing: Bool
                if preferences.detectSilentStream {
                    do {
                        let signal: Playback
                        if observedPlayingOn == audio.signalRunID {
                            // A fast-path edge belongs to this synchronous check only. Do not
                            // consume it twice; a rebuilt tap or a deadline requires a fresh read.
                            signal = .playing
                        } else {
                            signal = try audio.playback(for: current, signal: true)
                        }
                        if signal == .playing, !signalOnly {
                            sourceWatchAvailable = audio.watchSignalSources(true)
                            do {
                                promptProcesses = preferences.recoveryPromptProcesses(
                                    from: try audio.playingProcesses(for: current))
                            } catch {
                                // A failed source read is not proof that there are no ignored apps.
                                sourceWatchAvailable = false
                                if saved.candidateSince != nil { invalidate(); recovery?.candidateSince = nil }
                                onUpdate?()
                                return
                            }
                        }
                        if signal == .starting {
                            if saved.candidateSince != nil { invalidate(); recovery?.candidateSince = nil }
                            _ = audio.watchSignalSources(false)
                            if !signalOnly { onUpdate?() }
                            return
                        }
                        guard signal != .unknown else { throw GuardError("恢复播放状态未知") }
                        playing = signal == .playing
                    } catch {
                        if (error as? GuardError)?.retryable == true { fail(error); return }
                        recordFault(error)
                        recoveryEndReason = "恢复信号检测失败：" + error.localizedDescription
                        recovery = nil; recoveryMonitoringActive = false
                        try? audio.setMonitoring(device: nil, signal: false)
                        onUpdate?(); return
                    }
                    if playing, signalOnly {
                        if (!saved.playbackWasActive && saved.candidateSince == nil) || !sourceWatchAvailable ||
                           (saved.playbackWasIgnoredOnly && audio.signalSourcesMayHaveChanged(for: current)) {
                            refresh(signalOnly: false, observedPlayingOn: audio.signalRunID)
                        }
                        return
                    }
                    if !playing { sourceWatchAvailable = audio.watchSignalSources(false) }
                } else {
                    let processes = try audio.playingProcesses(for: current)
                    promptProcesses = preferences.recoveryPromptProcesses(from: processes)
                    playing = !processes.isEmpty
                }
                var prompt: RecoveryPrompt?
                if playing {
                    if promptProcesses == nil {
                        saved.candidateSince = nil; saved.playbackWasActive = true; saved.playbackWasIgnoredOnly = true
                        recovery = saved
                        markHealthy()
                        onUpdate?()
                        return
                    }
                    if saved.playbackWasIgnoredOnly { saved.playbackWasActive = false; saved.playbackWasIgnoredOnly = false }
                    if !saved.playbackWasActive {
                        let instant = now()
                        if saved.candidateSince == nil { saved.candidateSince = instant }
                        let deadline = saved.candidateSince! + preferences.recoveryPlaybackConfirmation
                        if instant >= deadline {
                            saved.candidateSince = nil; saved.playbackWasActive = true; saved.promptInvalidated = false
                            prompt = RecoveryPrompt(id: saved.id, deviceName: current.name,
                                volume: saved.originalVolume.displayVolume, processes: promptProcesses ?? [],
                                timeout: preferences.recoveryPromptTimeout,
                                originalVolumeKnown: saved.volumeKnown)
                        } else {
                            let token = generation
                            scheduler.schedule(at: deadline) { [weak self] in
                                guard let self, self.running, self.generation == token else { return }
                                self.refresh()
                            }
                        }
                    }
                } else {
                    if saved.candidateSince != nil { invalidate() }
                    saved.candidateSince = nil; saved.playbackWasActive = false; saved.playbackWasIgnoredOnly = false
                }
                recovery = saved
                if let prompt {
                    record("recoveryPrompt", "已确认零音量期间出现新的播放")
                    onRecoveryPrompt?(prompt)
                }
            } else if !signalOnly || previousState != state {
                if signalOnly { invalidate() }
                if let deadline = policy.deadline {
                    let token = generation
                    scheduler.schedule(at: deadline) { [weak self] in
                        guard let self, self.running, self.generation == token else { return }
                        self.refresh()
                    }
                }
            }
            if state != .checkingSignal { markHealthy() }
            if !signalOnly || previousState != state { onUpdate?() }
        } catch { fail(error) }
    }
    public func zeroNow() {
        guard running, !sleeping, !retryPending else { return }
        do {
            phase = "manualZeroRead"
            guard let current = try readOutput(), preferences.includes(current), current.controllable else {
                record("zeroCancelled", "当前设备不在保护名单或不支持音量控制")
                refresh(); return
            }
            // Manual action may run during playback; temporarily stop detection, not audio output.
            phase = "manualZeroMonitor"
            try audio.setMonitoring(device: nil, signal: false)
            recovery = nil; recoveryMonitoringActive = false
            phase = "manualZero"
            do { _ = try audio.zero(current) }
            catch let AudioOperationFailure.preflight(error) { throw error }
            catch let AudioOperationFailure.cancelled(message) {
                record("zeroCancelled", message); policy.reset(); refresh(); return
            }
            catch { automaticZero = nil; writeFault = error.localizedDescription; throw error }
            automaticZero = nil
            lastAction = "已手动归零"; policy.reset(); writeFault = nil
            silencedZeroKey = current.selectionID
            refresh()
        } catch { fail(error) }
    }
    public func adjustOutputVolume(for expected: OutputDevice, percent: Int) throws {
        guard running, !sleeping, !retryPending, writeFault == nil, detectionFault == nil,
              expected.controllable, (0...100).contains(percent) else {
            throw GuardError("当前无法调节系统音量")
        }
        defer { refresh() }
        // A manual adjustment can replace the zero even if its final readback is still zero.
        automaticZero = nil
        let updated = try audio.setOutputVolume(expected, percent: percent)
        if updated.volume != expected.volume {
            if updated.volume == 0 {
                silencedZeroKey = updated.selectionID
                recovery = nil; recoveryMonitoringActive = false
                recoveryEndReason = "已手动调为零音量"
            }
            lastAction = "已手动调节系统音量"
            policy.reset()
        }
    }
    public func restoreVolume(for promptID: UUID, targetPercent: Int? = nil) throws {
        guard running, !sleeping, !retryPending, preferences.enabled, preferences.recoveryPromptEnabled,
              let saved = recovery, !saved.promptInvalidated, saved.id == promptID else { throw GuardError("恢复请求已失效") }
        let snapshot = try saved.originalVolume.restoring(toPercent: targetPercent)
        let current: OutputDevice?
        do { current = try readOutput() }
        catch { phase = "restoreRead"; fail(error); throw error }
        guard let current, current.id == saved.zeroDevice.id,
              current.selectionID == saved.zeroDevice.selectionID, current.volume == 0,
              current.muted == saved.zeroDevice.muted, current.controllable,
              preferences.includes(current) else {
            recovery = nil; recoveryEndReason = "设备或音量已变化，未恢复音量"
            refresh(); throw GuardError("设备或音量已变化，未恢复音量")
        }
        if let upgraded = saved.upgraded {
            guard saved.routeGeneration == audio.outputRouteGeneration,
                  let output = try? audio.upgradeOutput(for: current),
                  upgraded.matches(current, output, preferences: preferences) else {
                automaticZero = nil; recovery = nil; recoveryEndReason = "升级后的输出或音量通道已变化"
                refresh(); throw GuardError("升级后的输出或音量通道已变化")
            }
        }
        do { try audio.restore(current, snapshot: snapshot) }
        catch let AudioOperationFailure.cancelled(message) {
            automaticZero = nil; recovery = nil; recoveryEndReason = message; refresh(); throw GuardError(message)
        }
        catch let AudioOperationFailure.preflight(error) {
            automaticZero = nil; phase = "restoreRead"; fail(error); throw error
        }
        catch { automaticZero = nil; phase = "restoreWrite"; writeFault = error.localizedDescription; fail(error); throw error }
        automaticZero = nil
        recovery = nil; recoveryMonitoringActive = false
        recoveryEndReason = "已确认恢复音量"
        lastAction = "已确认恢复音量"
        policy.reset(); refresh()
    }
    public func keepSilent(for promptID: UUID) {
        guard running, let saved = recovery, saved.id == promptID else { return }
        silencedZeroKey = saved.zeroDevice.selectionID
        recovery = nil; recoveryMonitoringActive = false
        recoveryEndReason = "已确认保持静音"
        try? audio.setMonitoring(device: nil, signal: false)
        lastAction = "已确认保持静音"
        policy.reset(); refresh()
    }
    private func readOutput() throws -> OutputDevice? {
        do {
            let current = try audio.currentDevice()
            if let record = automaticZero,
               current.map({ record.matches($0, generation: audio.outputRouteGeneration) }) != true {
                automaticZero = nil
            }
            return current
        } catch {
            automaticZero = nil
            throw error
        }
    }
    private func reconcileOutput() throws {
        phase = "readDevice"
        device = try readOutput()
        let active = preferences.enabled && !sleeping && device.map {
            preferences.includes($0) && $0.controllable && $0.volume > 0 && !$0.muted
        } == true
        if let saved = recovery {
            if !preferences.enabled || !preferences.recoveryPromptEnabled || sleeping {
                recoveryEndReason = "保护已关闭或系统进入睡眠"
                recovery = nil
            } else if let current = device {
                if current.id != saved.zeroDevice.id || current.selectionID != saved.zeroDevice.selectionID ||
                   current.volume != 0 || current.muted != saved.zeroDevice.muted ||
                   !current.controllable || !preferences.includes(current) ||
                   (saved.upgraded != nil && saved.routeGeneration != audio.outputRouteGeneration) {
                    recoveryEndReason = "输出设备、路由、音量或静音状态已变化"
                    recovery = nil
                }
            } else {
                recoveryEndReason = "输出设备已断开"
                recovery = nil
            }
            if recovery == nil { record("recoveryInvalidated", recoveryEndReason ?? "恢复记录已失效") }
        }
        maintainZeroWatch()
        armImplicitRecovery()
        let recovering = !active && recovery != nil && device?.volume == 0
        phase = "monitor"
        do {
            try audio.setMonitoring(device: active || recovering ? device : nil,
                                    signal: (active || recovering) && preferences.detectSilentStream)
        } catch where recovering {
            if (error as? GuardError)?.retryable == true { throw error }
            recordFault(error)
            recoveryEndReason = "恢复检测启动失败：" + error.localizedDescription
            recovery = nil
            try? audio.setMonitoring(device: nil, signal: false)
        }
        monitorActive = active
        recoveryMonitoringActive = recovering && recovery != nil
        synchronizeSignalRun()
    }
    private func invalidate() { generation += 1; scheduler.cancel() }
    private func synchronizeSignalRun() {
        let newRun = preferences.detectSilentStream && (monitorActive || recoveryMonitoringActive) ? audio.signalRunID : nil
        if let previous = signalRunID, let newRun, previous != newRun {
            recovery?.candidateSince = nil
            recovery?.playbackWasActive = false
            recovery?.playbackWasIgnoredOnly = false
            recovery?.promptInvalidated = true
            policy.reset()
        }
        signalRunID = newRun
    }
    // MARK: - Zero watch
    /// A protected device sitting at volume zero is watched even without our own auto-zero
    /// credential, so a lost recovery context (route flip, restart, wake, fault) can never leave
    /// protection silently dormant. Explicit keep-silent and manual-zero decisions suppress the
    /// watch for that device until it leaves zero; remembered non-zero snapshots keep restore
    /// amounts honest across implicit re-arms.
    private func maintainZeroWatch() {
        if let key = silencedZeroKey, let current = device,
           current.selectionID != key || current.volume > 0 || current.muted { silencedZeroKey = nil }
        if device?.volume != 0 { implicitWatchLogged = false }
        guard let current = device, current.volume > 0, current.controllable,
              let snapshot = try? audio.volumeSnapshot(for: current), snapshot.displayVolume > 0 else { return }
        lastNonZeroSnapshots[current.uid] = snapshot
    }
    private func armImplicitRecovery() {
        guard recovery == nil, preferences.enabled, preferences.recoveryPromptEnabled,
              let current = device, preferences.includes(current), current.controllable,
              !current.muted, current.volume == 0, silencedZeroKey != current.selectionID else { return }
        let expectedZero = OutputDevice(id: current.id, uid: current.uid, name: current.name,
            route: current.route, builtInSpeaker: current.builtInSpeaker, volume: 0,
            muted: current.muted, controllable: current.controllable)
        let remembered = lastNonZeroSnapshots[current.uid]
        let snapshot = remembered ?? VolumeSnapshot(values: Array(
            repeating: Preferences.implicitWatchRestoreVolume,
            count: max(1, (try? audio.volumeSnapshot(for: current))?.values.count ?? 1)))
        recovery = RecoveryContext(id: UUID(), zeroDevice: expectedZero, originalVolume: snapshot,
                                   implicit: true, volumeKnown: remembered != nil)
        if !implicitWatchLogged {
            record("implicitWatch", "音量为 0，自动恢复播放监测")
            implicitWatchLogged = true
        }
    }
    // MARK: - Heartbeat
    /// Periodic self-check, driven by the controller's own timer so it never competes with the
    /// deadline scheduler. It re-verifies state even when no system notification arrives, and it
    /// rebuilds a latched detection fault automatically instead of waiting for a manual retry.
    public func heartbeat() {
        guard running, !sleeping, preferences.enabled, writeFault == nil else { return }
        if detectionFault != nil { rebuildFromLatchedFault(); return }
        if !retryPending { refresh() }
    }
    private func rebuildFromLatchedFault() {
        let message = detectionFault ?? ""
        if sustainedFaultMessage != message {
            sustainedFaultMessage = message; sustainedFaultCycles = 0
            record("watchdogRetry", "检测故障未恢复，自动重建：\(message)")
        } else {
            sustainedFaultCycles += 1
            if sustainedFaultCycles % Self.sustainedFaultLogEvery == 0 {
                record("watchdogRetry", "检测故障已持续，第 \(sustainedFaultCycles) 次自动重建：\(message)")
            }
        }
        detectionFault = nil; automaticRetryCount = 0
        restartAudio(after: 0)
    }
    private func startHeartbeat() {
        stopHeartbeat()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.heartbeatInterval, repeating: Self.heartbeatInterval,
                       leeway: .seconds(1))
        timer.setEventHandler { [weak self] in self?.heartbeat() }
        heartbeatTimer = timer; timer.resume()
    }
    private func stopHeartbeat() {
        heartbeatTimer?.setEventHandler {}; heartbeatTimer?.cancel(); heartbeatTimer = nil
    }
    private func restartAudio(after delay: TimeInterval, preservingRecovery: Bool = false) {
        guard running else { return }
        retryPending = delay > 0
        retryDeadline = delay > 0 ? now() + delay : nil
        automaticZero = nil
        policy.reset(); invalidate(); audio.stop(); monitorActive = false
        recoveryMonitoringActive = false
        if preservingRecovery { recovery?.candidateSince = nil }
        else { recovery = nil }
        guard delay > 0 else {
            phase = "start"
            do { try audio.start(); refresh() } catch { fail(error) }
            return
        }
        state = .retrying; onUpdate?()
        let token = generation
        scheduler.schedule(at: now() + delay) { [weak self] in
            guard let self, self.running, self.retryPending, self.generation == token else { return }
            self.retryPending = false
            self.retryDeadline = nil; self.automaticRetryPending = false; self.phase = "start"
            do { try self.audio.start(); self.refresh() } catch { self.fail(error) }
        }
    }
    private func fail(_ error: Error) {
        // A fault the watchdog keeps rebuilding repeats identically; keep lastFault fresh but log sparsely.
        let sustained = sustainedFaultMessage == error.localizedDescription
        if sustained {
            lastFault = DiagnosticEvent(kind: "fault", phase: phase, message: error.localizedDescription,
                                        attempt: automaticRetryCount)
        } else {
            recordFault(error)
        }
        if let healthySince, now() - healthySince >= 60 { automaticRetryCount = 0 }
        healthySince = nil
        if writeFault == nil, (error as? GuardError)?.retryable == true,
           running, !sleeping, preferences.enabled, automaticRetryCount < Self.automaticDelays.count {
            let delay = Self.automaticDelays[automaticRetryCount]
            automaticRetryCount += 1; automaticRetryPending = true; awaitingHealthy = true
            if !sustained { record("automaticRetry", "\(Int(delay)) 秒后自动重建检测") }
            restartAudio(after: delay, preservingRecovery: true)
            return
        }
        if recovery != nil { recoveryEndReason = "检测重建或读取失败：" + error.localizedDescription }
        retryPending = false
        detectionFault = error.localizedDescription
        automaticRetryPending = false; retryDeadline = nil
        invalidate(); policy.reset(); state = .fault(error.localizedDescription)
        try? audio.setMonitoring(device: nil, signal: false); monitorActive = false
        recoveryMonitoringActive = false; recovery = nil; onUpdate?()
    }
    private func markHealthy() {
        if awaitingHealthy { record("recovered", "状态核验已完成；未自动恢复音量"); awaitingHealthy = false }
        if healthySince == nil { healthySince = now() }
        if now() - healthySince! >= 60 { automaticRetryCount = 0 }
        sustainedFaultMessage = nil; sustainedFaultCycles = 0
    }
    private func recordFault(_ error: Error) {
        let event = DiagnosticEvent(kind: "fault", phase: phase, message: error.localizedDescription,
                                    attempt: automaticRetryCount)
        lastFault = event; onDiagnostic?(event)
    }
    private func record(_ kind: String, _ message: String) {
        onDiagnostic?(DiagnosticEvent(kind: kind, phase: phase, message: message, attempt: automaticRetryCount))
    }
}

public struct GuardError: LocalizedError {
    public let message: String
    public let retryable: Bool
    public init(_ message: String, retryable: Bool = false) { self.message = message; self.retryable = retryable }
    public var errorDescription: String? { message }
}

/// Only failures before the first volume write may bypass the write-fault latch.
public enum AudioOperationFailure: LocalizedError {
    case cancelled(String)
    case preflight(Error)
    public var errorDescription: String? {
        switch self {
        case .cancelled(let message): return message
        case .preflight(let error): return error.localizedDescription
        }
    }
}
