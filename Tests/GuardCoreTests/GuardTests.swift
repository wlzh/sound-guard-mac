import Foundation
import CoreAudio
import GuardCore
import GuardPlatform
import SignalMeter

private var failures = 0
private var assertions = 0
class XCTestCase {
    func setUp() {}
    func tearDown() {}
}
func XCTAssertTrue(_ value: @autoclosure () -> Bool, file: StaticString = #file, line: UInt = #line) {
    assertions += 1
    if !value() { failures += 1; print("FAIL \(file):\(line)") }
}
func XCTAssertFalse(_ value: @autoclosure () -> Bool, file: StaticString = #file, line: UInt = #line) {
    XCTAssertTrue(!value(), file: file, line: line)
}
func XCTAssertEqual<T: Equatable>(_ lhs: T, _ rhs: T, file: StaticString = #file, line: UInt = #line) {
    assertions += 1
    if lhs != rhs { failures += 1; print("FAIL \(file):\(line) \(lhs) != \(rhs)") }
}
func XCTAssertNotEqual<T: Equatable>(_ lhs: T, _ rhs: T, file: StaticString = #file, line: UInt = #line) {
    assertions += 1
    if lhs == rhs { failures += 1; print("FAIL \(file):\(line) \(lhs) == \(rhs)") }
}
func XCTAssertNil<T>(_ value: @autoclosure () -> T?, file: StaticString = #file, line: UInt = #line) {
    XCTAssertTrue(value() == nil, file: file, line: line)
}
func XCTAssertNotNil<T>(_ value: @autoclosure () -> T?, file: StaticString = #file, line: UInt = #line) {
    XCTAssertTrue(value() != nil, file: file, line: line)
}

private func speaker(_ volume: Float = 0.4, id: UInt32 = 1, uid: String = "speaker", route: String = "speaker",
                     builtIn: Bool = true, muted: Bool = false, controllable: Bool = true) -> OutputDevice {
    OutputDevice(id: id, uid: uid, name: "Synthetic output", route: route, builtInSpeaker: builtIn,
                 volume: volume, muted: muted, controllable: controllable)
}

final class PolicyTests: XCTestCase {
    func testStatusPresentation() {
        XCTAssertEqual(GuardPresentation.headline(.zero, now: 0), "当前音量为 0%")
        XCTAssertEqual(GuardPresentation.headline(.playing, now: 0), "正在播放，保持音量")
        XCTAssertEqual(GuardPresentation.headline(.waiting(301), now: 0), "空闲中，约 6 分钟后归零")
        XCTAssertEqual(GuardPresentation.headline(.retrying, now: 0), "正在重新核对")
        XCTAssertEqual(GuardPresentation.headline(.checkingSignal, now: 0), "正在等待音频样本")
        XCTAssertEqual(GuardPresentation.headline(.fault("internal details"), now: 0), "保护需要检查")
    }
    func testMenuCountdownBoundaries() {
        let waiting = GuardState.waiting(100)
        XCTAssertEqual(GuardPresentation.headline(waiting, now: 40), "空闲中，约 1 分钟后归零")
        XCTAssertEqual(GuardPresentation.headline(waiting, now: 40.01), "空闲中，59 秒后归零")
        XCTAssertEqual(GuardPresentation.headline(waiting, now: 41), "空闲中，59 秒后归零")
        XCTAssertEqual(GuardPresentation.headline(waiting, now: 55), "空闲中，45 秒后归零")
        XCTAssertEqual(GuardPresentation.headline(waiting, now: 56), "空闲中，44 秒后归零")
        XCTAssertEqual(GuardPresentation.headline(waiting, now: 99), "空闲中，1 秒后归零")
        XCTAssertEqual(GuardPresentation.headline(waiting, now: 99.9), "空闲中，1 秒后归零")
        XCTAssertEqual(GuardPresentation.headline(waiting, now: 100), "空闲计时已到，等待归零")
        XCTAssertEqual(GuardPresentation.headline(waiting, now: 101), "空闲计时已到，等待归零")
    }
    func testDefaultSettings() {
        let p = Preferences(); XCTAssertEqual(p.timeout, 300); XCTAssertTrue(p.enabled)
        XCTAssertTrue(p.protectBuiltIn); XCTAssertFalse(p.detectSilentStream); XCTAssertTrue(p.selectedDevices.isEmpty)
        XCTAssertFalse(p.recoveryPromptEnabled); XCTAssertEqual(p.recoveryPromptSeconds, 60)
        XCTAssertEqual(p.recoveryPlaybackConfirmationMilliseconds, 2_000)
        XCTAssertEqual(p.recoveryPlaybackConfirmation, 2)
        XCTAssertTrue(p.ignoredRecoveryApps.isEmpty)
        XCTAssertEqual(Preferences.implicitWatchRestoreVolume, 0.25)
    }
    func testIgnoredRecoveryAppIdentityAndMigration() throws {
        let app = IgnoredRecoveryApp(bundleIdentifier: "com.example.Player", bundlePath: "/Applications/Player.app", name: "Player")
        let duplicateIdentity = IgnoredRecoveryApp(bundleIdentifier: "com.example.Player", bundlePath: "/Other/Player.app", name: "Renamed Player")
        var p = Preferences(); p.ignoredRecoveryApps = [app, duplicateIdentity, app]
        let decoded = Preferences.decode(try JSONEncoder().encode(p))
        XCTAssertEqual(decoded.ignoredRecoveryApps.count, 1)
        XCTAssertEqual(decoded.ignoredRecoveryApps.first?.name, "Player")
        let malformed = Data(#"{"ignoredRecoveryApps":[{"bundleIdentifier":null,"bundlePath":"/Applications/Player.app/../Player.app","name":"Path Player"}]}"#.utf8)
        XCTAssertEqual(Preferences.decode(malformed).ignoredRecoveryApps.first?.bundlePath, "/Applications/Player.app")
        let process = PlaybackProcess(pid: 9, bundleIdentifier: "com.example.Player", bundlePath: "/other/Player.app", name: "Player")
        XCTAssertNil(decoded.recoveryPromptProcesses(from: [process]))
        let legacy = Preferences.decode(Data(#"{"enabled":true,"minutes":5}"#.utf8))
        XCTAssertTrue(legacy.ignoredRecoveryApps.isEmpty)
        XCTAssertNotNil(decoded.recoveryPromptProcesses(from: [PlaybackProcess(pid: 0)]))
    }
    func testIgnoredRecoveryAppMixedPlaybackStillPrompts() {
        var p = Preferences(); p.ignoredRecoveryApps = [IgnoredRecoveryApp(bundleIdentifier: "com.example.Player", name: "Player")]
        let ignored = PlaybackProcess(pid: 1, bundleIdentifier: "com.example.Player", name: "Player")
        let other = PlaybackProcess(pid: 2, bundleIdentifier: "com.example.Other", name: "Other")
        XCTAssertEqual(p.recoveryPromptProcesses(from: [ignored, other]), [other])
        XCTAssertNil(p.recoveryPromptProcesses(from: [ignored]))
    }
    func testIgnoredRecoveryAppMatchesNestedApplicationBundle() {
        let outer = IgnoredRecoveryApp(bundleIdentifier: "com.netease.mumu.nemux",
                                       bundlePath: "/Applications/MuMuPlayer.app", name: "MuMu模拟器")
        let nested = PlaybackProcess(pid: 2, bundleIdentifier: "com.netease.mumu.nemux.emulator",
                                     bundlePath: "/Applications/MuMuPlayer.app/Contents/MacOS/MuMuEmulator.app",
                                     name: "MuMu安卓设备")
        let sibling = PlaybackProcess(pid: 3, bundleIdentifier: "com.example.Other",
                                      bundlePath: "/Applications/MuMuPlayer.app.backup/Contents/Other.app",
                                      name: "Other")
        let helper = PlaybackProcess(pid: 4, bundleIdentifier: "com.example.Helper",
                                     bundlePath: "/Applications/MuMuPlayer.app/Contents/MacOS/helper",
                                     name: "Helper")
        XCTAssertTrue(outer.matches(nested))
        XCTAssertFalse(outer.matches(sibling))
        XCTAssertFalse(outer.matches(helper))
        let folder = IgnoredRecoveryApp(bundlePath: "/Applications", name: "Not an app")
        XCTAssertFalse(folder.matches(PlaybackProcess(pid: 5, bundlePath: "/Applications/Contents/Other.app")))
    }
    func testTimeoutValidation() {
        for (minutes, seconds) in [(1, 60), (120, 7200), (0, 300), (-1, 300), (121, 300)] {
            var p = Preferences(); p.minutes = minutes; XCTAssertEqual(p.timeout, Double(seconds))
        }
    }
    func testPreferencesRoundTrip() throws {
        var p = Preferences(); p.minutes = 17; p.detectSilentStream = true; p.selectedDevices["uid|route"] = "Speaker"
        p.recoveryPromptEnabled = true; p.recoveryPromptSeconds = 125
        p.recoveryPlaybackConfirmationMilliseconds = 750
        XCTAssertEqual(Preferences.decode(try JSONEncoder().encode(p)), p)
    }
    func testLegacyPreferencesMigration() {
        let old = Data(#"{"enabled":false,"minutes":17,"detectSilentStream":true,"protectBuiltIn":false,"selectedDevices":{"u|r":"USB"}}"#.utf8)
        let p = Preferences.decode(old)
        XCTAssertFalse(p.enabled); XCTAssertEqual(p.minutes, 17); XCTAssertTrue(p.detectSilentStream)
        XCTAssertFalse(p.protectBuiltIn); XCTAssertEqual(p.selectedDevices["u|r"], "USB")
        XCTAssertFalse(p.recoveryPromptEnabled); XCTAssertEqual(p.recoveryPromptSeconds, 60)
        XCTAssertEqual(p.recoveryPlaybackConfirmationMilliseconds, 2_000)
    }
    func testRecoveryTimeoutValidation() {
        for (seconds, expected) in [(5, 5), (600, 600), (4, 60), (601, 60)] {
            var p = Preferences(); p.recoveryPromptSeconds = seconds
            XCTAssertEqual(p.recoveryPromptTimeout, Double(expected))
        }
    }
    func testRecoveryConfirmationValidation() {
        for (milliseconds, expected) in [(500, 0.5), (2_000, 2), (30_000, 30), (499, 2), (30_001, 2)] {
            var p = Preferences(); p.recoveryPlaybackConfirmationMilliseconds = milliseconds
            XCTAssertEqual(p.recoveryPlaybackConfirmation, expected)
        }
        for invalid in [499, 30_001] {
            var p = Preferences(); p.recoveryPlaybackConfirmationMilliseconds = invalid
            XCTAssertEqual(Preferences.decode(try! JSONEncoder().encode(p)).recoveryPlaybackConfirmationMilliseconds, 2_000)
        }
    }
    func testVolumeSnapshotUsesVisibleMaximum() {
        XCTAssertEqual(VolumeSnapshot(values: [0, 0.4]).displayVolume, 0.4)
        XCTAssertEqual(VolumeSnapshot(values: []).displayVolume, 0)
    }
    func testDiagnosticJournalBoundedPersistentAndPrivate() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("events.json")
        let journal = DiagnosticJournal(file: file)
        for i in 0..<70 { journal.append(DiagnosticEvent(kind: "fault", phase: "test", message: String(repeating: "x", count: 600), attempt: i)) }
        XCTAssertEqual(journal.events.count, 64); XCTAssertEqual(journal.events.first?.attempt, 6)
        XCTAssertEqual(journal.events.last?.message.count, 512)
        XCTAssertEqual(DiagnosticJournal(file: file).events, journal.events)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        try Data("corrupt".utf8).write(to: file)
        XCTAssertEqual(DiagnosticJournal(file: file).events.count, 0)
        let unwritable = DiagnosticJournal(file: file.appendingPathComponent("child"))
        unwritable.append(DiagnosticEvent(kind: "fault", phase: "test", message: "test", attempt: 0))
        XCTAssertEqual(unwritable.events.count, 1)
    }
    func testAudioErrorRetryClassification() {
        for status in [kAudioHardwareBadObjectError, kAudioHardwareBadDeviceError,
                       kAudioHardwareNotRunningError, kAudioHardwareNotReadyError,
                       AudioErrorClassification.staleObjectError] {
            XCTAssertTrue(AudioErrorClassification.isTransient(status))
        }
        for status in [noErr, kAudioDevicePermissionsError, kAudioHardwareUnsupportedOperationError,
                       kAudioDeviceUnsupportedFormatError, kAudioHardwareIllegalOperationError] {
            XCTAssertFalse(AudioErrorClassification.isTransient(status))
        }
    }
    func testSelectedVolumePreservesBalanceAndExactOriginal() throws {
        let original = VolumeSnapshot(values: [0, 0.12345, 0.2469])
        XCTAssertEqual(try original.restoring(toPercent: nil), original)
        for percent in [1, 12, 19, 100] {
            let adjusted = try original.restoring(toPercent: percent)
            XCTAssertEqual(adjusted.values, [0, Float(percent) / 200, Float(percent) / 100])
        }
        XCTAssertEqual(try VolumeSnapshot(values: [0.0001]).restoring(toPercent: 100).values, [1])
    }
    func testSelectedVolumeRejectsInvalidTargetsAndSnapshots() {
        for percent in [-1, 0, 101, Int.max] {
            do { _ = try VolumeSnapshot(values: [0.4]).restoring(toPercent: percent); XCTAssertTrue(false) }
            catch { XCTAssertTrue(true) }
        }
        for values: [Float] in [[], [0], [-0.1], [1.1], [.nan], [.infinity]] {
            do { _ = try VolumeSnapshot(values: values).restoring(toPercent: 20); XCTAssertTrue(false) }
            catch { XCTAssertTrue(true) }
        }
    }
    func testCorruptPreferencesUseDefaults() { XCTAssertEqual(Preferences.decode(Data("bad".utf8)), Preferences()) }
    func testInvalidPersistedTimeoutSanitized() throws {
        var p = Preferences(); p.minutes = -5
        XCTAssertEqual(Preferences.decode(try JSONEncoder().encode(p)).minutes, 5)
    }
    func testDefaultOnlyBuiltIn() {
        let p = Preferences(); XCTAssertTrue(p.includes(speaker())); XCTAssertFalse(p.includes(speaker(builtIn: false)))
    }
    func testDeviceIdentityNotName() {
        var p = Preferences(); let external = speaker(uid: "external", builtIn: false)
        p.selectedDevices[external.selectionID] = external.name
        XCTAssertTrue(p.includes(external)); XCTAssertFalse(p.includes(speaker(uid: "replacement", builtIn: false)))
        XCTAssertFalse(p.includes(speaker(uid: "external", route: "headphone", builtIn: false)))
    }
    func testBuiltInCanBeDisabled() { var p = Preferences(); p.protectBuiltIn = false; XCTAssertFalse(p.includes(speaker())) }
    func testInitialGraceAndExactDeadline() {
        var policy = IdlePolicy(); let p = Preferences()
        XCTAssertFalse(policy.evaluate(device: speaker(), playback: .idle, preferences: p, sleeping: false, now: 10))
        XCTAssertEqual(policy.deadline, 310)
        XCTAssertFalse(policy.evaluate(device: speaker(), playback: .idle, preferences: p, sleeping: false, now: 309.99))
        XCTAssertTrue(policy.evaluate(device: speaker(), playback: .idle, preferences: p, sleeping: false, now: 310))
    }
    func testPlayingNeverHasDeadline() {
        var policy = IdlePolicy()
        for now in [0.0, 301, 10000] {
            XCTAssertFalse(policy.evaluate(device: speaker(), playback: .playing, preferences: .init(), sleeping: false, now: now))
            XCTAssertNil(policy.deadline)
        }
    }
    func testPlaybackResetsDeadline() {
        var policy = IdlePolicy()
        _ = policy.evaluate(device: speaker(), playback: .idle, preferences: .init(), sleeping: false, now: 0)
        _ = policy.evaluate(device: speaker(), playback: .playing, preferences: .init(), sleeping: false, now: 290)
        _ = policy.evaluate(device: speaker(), playback: .idle, preferences: .init(), sleeping: false, now: 299)
        XCTAssertEqual(policy.deadline, 599)
    }
    func testZeroCancelsAndPlaybackDoesNotRestore() {
        var policy = IdlePolicy()
        _ = policy.evaluate(device: speaker(), playback: .idle, preferences: .init(), sleeping: false, now: 0)
        XCTAssertFalse(policy.evaluate(device: speaker(0), playback: .playing, preferences: .init(), sleeping: false, now: 500))
        XCTAssertEqual(policy.state, .zero); XCTAssertNil(policy.deadline)
    }
    func testManualVolumeChangeRestarts() {
        var policy = IdlePolicy()
        _ = policy.evaluate(device: speaker(), playback: .idle, preferences: .init(), sleeping: false, now: 0)
        XCTAssertFalse(policy.evaluate(device: speaker(0.6), playback: .idle, preferences: .init(), sleeping: false, now: 299))
        XCTAssertEqual(policy.deadline, 599)
    }
    func testDeviceChangeRestarts() {
        var policy = IdlePolicy()
        _ = policy.evaluate(device: speaker(), playback: .idle, preferences: .init(), sleeping: false, now: 0)
        _ = policy.evaluate(device: speaker(id: 2), playback: .idle, preferences: .init(), sleeping: false, now: 299)
        XCTAssertEqual(policy.deadline, 599)
    }
    func testRouteChangeRestarts() {
        var policy = IdlePolicy()
        _ = policy.evaluate(device: speaker(), playback: .idle, preferences: .init(), sleeping: false, now: 0)
        _ = policy.evaluate(device: speaker(route: "other"), playback: .idle, preferences: .init(), sleeping: false, now: 299)
        XCTAssertEqual(policy.deadline, 599)
    }
    func testBlockedStatesDiscardDeadline() {
        var disabled = Preferences(); disabled.enabled = false
        let scenarios: [(OutputDevice?, Playback, Preferences, Bool, GuardState)] = [
            (speaker(), .idle, disabled, false, .paused), (speaker(), .idle, .init(), true, .sleeping),
            (nil, .idle, .init(), false, .unavailable), (speaker(builtIn: false), .idle, .init(), false, .excluded),
            (speaker(controllable: false), .idle, .init(), false, .unsupported),
            (speaker(muted: true), .idle, .init(), false, .muted),
            (speaker(), .unknown, .init(), false, .fault("播放状态未知")),
            (speaker(), .starting, .init(), false, .checkingSignal)]
        for (device, playback, preferences, sleeping, state) in scenarios {
            var policy = IdlePolicy()
            _ = policy.evaluate(device: speaker(), playback: .idle, preferences: .init(), sleeping: false, now: 0)
            XCTAssertFalse(policy.evaluate(device: device, playback: playback, preferences: preferences, sleeping: sleeping, now: 999))
            XCTAssertEqual(policy.state, state); XCTAssertNil(policy.deadline)
        }
    }
    func testInvalidVolumeCannotTrigger() {
        for volume: Float in [.nan, .infinity, -0.1, 1.1] {
            var policy = IdlePolicy()
            XCTAssertFalse(policy.evaluate(device: speaker(volume), playback: .idle, preferences: .init(), sleeping: false, now: 1000))
            XCTAssertEqual(policy.state, .fault("音量读数无效"))
        }
    }
}

private final class FakeAudio: AudioService {
    var onChange: (() -> Void)?
    var onSignalCheck: (() -> Void)?
    var signalRunID: UInt64 = 0
    var outputRouteGeneration: UInt64 = 0
    var sourceWatchAvailable = true
    var sourceStampChanged = false
    var sourceReads = 0
    var failSourceRead = false
    var device: OutputDevice? = speaker()
    var activity: Playback = .idle
    var nextActivity: Playback?
    var monitored: OutputDevice?
    var signal = false
    var modelTapRebind = false
    var sources: [PlaybackProcess] = []
    var writes = 0
    var restoreWrites = 0
    var volumeWrites = 0
    var reads = 0
    var failRead = false, failMonitor = false, failZeroMonitor = false, failWrite = false, failStart = false, failPlayback = false
    var starts = 0, stops = 0
    var transient = false, failRestore = false, failPostZeroRead = false
    var zeroFailure: Error?, restoreFailure: Error?
    var failSnapshot = false
    var beforeZero: (() -> Void)?
    var zeroSnapshot: VolumeSnapshot?
    var upgradeLayout: [UInt32] = [0]
    var upgradeValues: [Float]?
    var restoredSnapshot: VolumeSnapshot?
    func start() throws { starts += 1; if failStart { throw GuardError("start", retryable: transient) } }
    func stop() { stops += 1; monitored = nil }
    func currentDevice() throws -> OutputDevice? {
        reads += 1; if failRead { throw GuardError("read", retryable: transient) }; return device
    }
    func devices() throws -> [OutputDevice] { device.map { [$0] } ?? [] }
    func setMonitoring(device: OutputDevice?, signal: Bool) throws {
        if (failMonitor && device != nil) || (failZeroMonitor && device?.volume == 0) { throw GuardError("monitor", retryable: transient) }
        if modelTapRebind {
            if let device, signal {
                if !self.signal || TapConfiguration.requiresRebuild(from: monitored, to: device) { signalRunID += 1 }
            } else if self.signal { signalRunID += 1 }
        }
        monitored = device; self.signal = signal
    }
    func playback(for device: OutputDevice, signal: Bool) throws -> Playback {
        if failPlayback { throw GuardError("playback", retryable: transient) }
        if let nextActivity { self.nextActivity = nil; return nextActivity }
        return activity
    }
    func watchSignalSources(_ enabled: Bool) -> Bool { !enabled || sourceWatchAvailable }
    func signalSourcesMayHaveChanged(for device: OutputDevice) -> Bool { sourceStampChanged }
    func playingProcesses(for device: OutputDevice) throws -> [PlaybackProcess] {
        sourceReads += 1
        if failSourceRead { throw GuardError("source") }
        sourceStampChanged = false
        return sources
    }
    func volumeSnapshot(for device: OutputDevice) throws -> VolumeSnapshot {
        if failSnapshot { throw GuardError("snapshot") }
        return VolumeSnapshot(values: [device.volume])
    }
    func upgradeOutput(for device: OutputDevice) throws -> UpgradeOutput {
        if failSnapshot { throw GuardError("snapshot") }
        return UpgradeOutput(layout: upgradeLayout,
            snapshot: VolumeSnapshot(values: upgradeValues ?? Array(repeating: device.volume, count: upgradeLayout.count)))
    }
    func zero(_ expected: OutputDevice) throws -> VolumeSnapshot {
        beforeZero?()
        if let zeroFailure { throw zeroFailure }
        if failWrite { throw GuardError("write", retryable: transient) }
        guard device == expected else { throw GuardError("changed") }
        writes += 1; device = speaker(0, id: expected.id, uid: expected.uid, route: expected.route, builtIn: expected.builtInSpeaker)
        if failPostZeroRead { failRead = true }
        return zeroSnapshot ?? VolumeSnapshot(values: [expected.volume], controlLayout: [0])
    }
    func setOutputVolume(_ expected: OutputDevice, percent: Int) throws -> OutputDevice {
        guard let device, device.id == expected.id, device.selectionID == expected.selectionID else {
            throw GuardError("route changed")
        }
        if failWrite { throw GuardError("volume write") }
        let updated = speaker(Float(percent) / 100, id: device.id, uid: device.uid, route: device.route,
                              builtIn: device.builtInSpeaker, muted: device.muted)
        volumeWrites += 1
        self.device = updated
        return updated
    }
    func restore(_ expectedZero: OutputDevice, snapshot: VolumeSnapshot) throws {
        if let restoreFailure { throw restoreFailure }
        if failRestore { throw GuardError("restore write", retryable: transient) }
        let volume = snapshot.displayVolume
        guard device == expectedZero, volume > 0, volume <= 1 else { throw GuardError("restore changed") }
        restoreWrites += 1
        restoredSnapshot = snapshot
        device = speaker(volume, id: expectedZero.id, uid: expectedZero.uid, route: expectedZero.route,
                         builtIn: expectedZero.builtInSpeaker, muted: expectedZero.muted)
    }
}
private final class FakeScheduler: GuardScheduler {
    var action: (() -> Void)?
    var deadline: TimeInterval?
    func schedule(at deadline: TimeInterval, action: @escaping () -> Void) { self.deadline = deadline; self.action = action }
    func cancel() { action = nil; deadline = nil }
}

final class ControllerTests: XCTestCase {
    private var audio: FakeAudio!, scheduler: FakeScheduler!, controller: GuardController!
    private var time = 0.0
    override func setUp() {
        audio = FakeAudio(); scheduler = FakeScheduler(); time = 0
        controller = GuardController(audio: audio, scheduler: scheduler, now: { [unowned self] in self.time })
    }
    override func tearDown() { controller.stop(); controller = nil }
    private func explicitUpgradeFixture() throws -> (UUID, Preferences, [Float]) {
        var p = Preferences(); p.recoveryPromptEnabled = true
        let original: [Float] = [Float(bitPattern: 0x3ef0a3d7), Float(bitPattern: 0x3e19999b)]
        audio.device = speaker(original[0])
        audio.upgradeLayout = [1, 2]
        audio.zeroSnapshot = VolumeSnapshot(values: original, controlLayout: [1, 2])
        controller.configure(p)
        controller.start()
        time = 300; controller.refresh()
        guard let id = controller.upgradeRecoveryID else { throw GuardError("missing explicit fixture") }
        return (id, p, original)
    }
    func testUpgradeCarriesExactChannelsAndNeverWritesOnImport() throws {
        let (id, p, original) = try explicitUpgradeFixture()
        guard let record = try controller.makeUpgradeRecovery(expectedID: id) else { throw GuardError("missing export") }
        let decoded = try JSONDecoder().decode(UpgradeRecovery.self, from: JSONEncoder().encode(record))
        let next = FakeAudio(); next.device = speaker(0); next.upgradeLayout = [1, 2]
        let upgraded = GuardController(audio: next, scheduler: FakeScheduler(), preferences: p)
        defer { upgraded.stop() }
        XCTAssertTrue(upgraded.start(upgrade: decoded))
        XCTAssertFalse(upgraded.start(upgrade: decoded))
        XCTAssertEqual(upgraded.menuVolumeAction, .zero(previousVolume: original[0]))
        XCTAssertFalse(upgraded.recoveryImplicit)
        XCTAssertEqual(next.restoreWrites + next.volumeWrites + next.writes, 0)
        XCTAssertEqual(next.device?.muted, false)
        guard let importedID = upgraded.upgradeRecoveryID else { throw GuardError("missing import") }
        XCTAssertNotEqual(id, importedID)
        try upgraded.restoreVolume(for: importedID)
        XCTAssertEqual(next.restoredSnapshot?.values.map(\.bitPattern), original.map(\.bitPattern))
        XCTAssertEqual(next.restoreWrites, 1)
        let noRecord = try upgraded.makeUpgradeRecovery(expectedID: nil)
        XCTAssertNil(noRecord)
    }
    func testUpgradeRejectsChangedRecordOrUnreadableSource() throws {
        let (id, _, _) = try explicitUpgradeFixture()
        XCTAssertNil(try? controller.makeUpgradeRecovery(expectedID: UUID()))
        XCTAssertNil(try? controller.makeUpgradeRecovery(expectedID: nil))
        audio.failSnapshot = true
        XCTAssertNil(try? controller.makeUpgradeRecovery(expectedID: id))
        XCTAssertEqual(controller.upgradeRecoveryID, id)
        audio.failSnapshot = false
        audio.upgradeLayout = [0, 2]
        XCTAssertNil(try? controller.makeUpgradeRecovery(expectedID: id))
        audio.upgradeLayout = [1, 2]
        audio.outputRouteGeneration += 1
        XCTAssertNil(try? controller.makeUpgradeRecovery(expectedID: id))
        XCTAssertEqual(audio.restoreWrites + audio.volumeWrites, 0)
    }
    func testUpgradeRejectsChangedRouteVolumeMuteLayoutAndReadFailure() throws {
        let (id, p, _) = try explicitUpgradeFixture()
        guard let record = try controller.makeUpgradeRecovery(expectedID: id) else { throw GuardError("missing export") }
        for scenario in 0...7 {
            let next = FakeAudio(); next.device = speaker(0); next.upgradeLayout = [1, 2]
            var targetPrefs = p
            switch scenario {
            case 0: next.device = speaker(0, route: "different")
            case 1: next.device = speaker(0.2, muted: true)
            case 2: next.device = speaker(0, muted: true)
            case 3: next.upgradeLayout = [0, 2]
            case 4: next.failSnapshot = true
            case 5: next.device = speaker(0, uid: "replacement")
            case 6: targetPrefs.minutes += 1
            default: next.upgradeValues = [0, 0.01]
            }
            let upgraded = GuardController(audio: next, scheduler: FakeScheduler(), preferences: targetPrefs)
            XCTAssertFalse(upgraded.start(upgrade: record))
            XCTAssertNil(upgraded.upgradeRecoveryID)
            XCTAssertEqual(next.restoreWrites + next.writes + next.volumeWrites, 0)
            upgraded.stop()
        }
    }
    func testUpgradeNoRecordAndManualChangeAfterImport() throws {
        XCTAssertNil(try? controller.makeUpgradeRecovery(expectedID: nil))
        let (id, p, _) = try explicitUpgradeFixture()
        guard let record = try controller.makeUpgradeRecovery(expectedID: id) else { throw GuardError("missing export") }
        let next = FakeAudio(); next.device = speaker(0); next.upgradeLayout = [1, 2]
        let upgraded = GuardController(audio: next, scheduler: FakeScheduler(), preferences: p)
        defer { upgraded.stop() }
        XCTAssertTrue(upgraded.start(upgrade: record))
        guard let upgradedID = upgraded.upgradeRecoveryID else { throw GuardError("missing import") }
        next.device = speaker(0.2)
        upgraded.refresh()
        XCTAssertNil(try? upgraded.restoreVolume(for: upgradedID))
        let noRecord = try upgraded.makeUpgradeRecovery(expectedID: nil)
        XCTAssertNil(noRecord)
        XCTAssertEqual(next.restoreWrites, 0)
    }
    func testUpgradeRejectsOldRouteGenerationAfterImport() throws {
        let (id, p, _) = try explicitUpgradeFixture()
        guard let record = try controller.makeUpgradeRecovery(expectedID: id) else { throw GuardError("missing export") }
        let next = FakeAudio(); next.device = speaker(0); next.upgradeLayout = [1, 2]
        let upgraded = GuardController(audio: next, scheduler: FakeScheduler(), preferences: p)
        defer { upgraded.stop() }
        XCTAssertTrue(upgraded.start(upgrade: record))
        guard let upgradedID = upgraded.upgradeRecoveryID else { throw GuardError("missing import") }
        next.outputRouteGeneration += 1
        XCTAssertNil(try? upgraded.restoreVolume(for: upgradedID))
        XCTAssertNil(upgraded.upgradeRecoveryID)
        XCTAssertTrue(upgraded.recoveryImplicit)
        XCTAssertEqual(next.restoreWrites, 0)
        let noExplicitRecord = try upgraded.makeUpgradeRecovery(expectedID: nil)
        XCTAssertNil(noExplicitRecord)
    }
    func testMenuVolumeWorksFromZeroAndManualZeroSuppressesRecovery() throws {
        var p = Preferences()
        p.recoveryPromptEnabled = true
        controller.configure(p)
        audio.device = speaker(0)
        controller.start()
        XCTAssertTrue(controller.recoveryContextRetained)
        guard let zero = controller.device else { throw GuardError("missing zero device") }
        try controller.adjustOutputVolume(for: zero, percent: 41)
        XCTAssertEqual(controller.device?.volume, 0.41)
        XCTAssertFalse(controller.recoveryContextRetained)
        guard let raised = controller.device else { throw GuardError("missing raised device") }
        try controller.adjustOutputVolume(for: raised, percent: 0)
        XCTAssertEqual(controller.device?.volume, 0)
        XCTAssertTrue(controller.zeroWatchSuppressed)
        XCTAssertFalse(controller.recoveryContextRetained)
    }

    func testMenuVolumePreservesMuteOnExcludedDeviceAndRejectsStaleRoute() throws {
        audio.device = speaker(0.33, builtIn: false, muted: true)
        controller.start()
        XCTAssertEqual(controller.state, .excluded)
        guard let device = controller.device else { throw GuardError("missing excluded device") }
        try controller.adjustOutputVolume(for: device, percent: 65)
        XCTAssertEqual(controller.device?.volume, 0.65)
        XCTAssertTrue(controller.device?.muted == true)
        audio.device = speaker(0.5, route: "new", builtIn: false)
        do {
            try controller.adjustOutputVolume(for: device, percent: 80)
            XCTAssertTrue(false)
        } catch { XCTAssertEqual(error.localizedDescription, "route changed") }
        XCTAssertEqual(audio.volumeWrites, 1)
        XCTAssertEqual(controller.device?.volume, 0.5)
    }

    func testMenuVolumeChannelScaling() throws {
        let values = VolumeSnapshot(values: [0.8, 0.4])
        XCTAssertEqual(try values.adjusting(toPercent: 60).values, [0.6, 0.3])
        XCTAssertEqual(try values.adjusting(toPercent: 0).values, [0, 0])
        XCTAssertEqual(try VolumeSnapshot(values: [0, 0]).adjusting(toPercent: 35).values, [0.35, 0.35])
        XCTAssertNil(try? values.adjusting(toPercent: 101))
    }
    func testMenuVolumePresentationDistinguishesScalarMuteAndAction() {
        func show(_ device: OutputDevice, _ action: AutomaticVolumeAction? = nil) -> MenuVolumePresentation? {
            MenuVolumePresentation(device: device, action: action)
        }
        XCTAssertEqual(show(speaker(0.41))?.value, "41%")
        XCTAssertEqual(show(speaker(0.001))?.value, "1%")
        XCTAssertEqual(show(speaker(0))?.value, "0%")
        XCTAssertEqual(show(speaker(0))?.detail, "")
        XCTAssertNil(show(speaker(0))?.automaticTitle)
        XCTAssertNil(show(speaker(0))?.recoveryStatus)
        XCTAssertEqual(show(speaker(0.41, muted: true))?.value, "系统静音 · 设定音量 41%")
        XCTAssertEqual(show(speaker(0, muted: true))?.value, "系统静音 · 设定音量 0%")
        XCTAssertEqual(show(speaker(0, muted: true), .zero(previousVolume: 0.41))?.accessibilityValue,
                       "系统静音 · 设定音量 0%，调零前 41%，等待恢复")
        let overlay = show(speaker(0, muted: true), .zero(previousVolume: 0.47))
        XCTAssertEqual(overlay?.muted, true)
        XCTAssertEqual(overlay?.number, "0%")
        XCTAssertEqual(overlay?.automaticTitle, "超时自动调零")
        XCTAssertEqual(overlay?.recoveryStatus, "调零前 47%，等待恢复")
        XCTAssertEqual(show(speaker(0), .playbackSilenced(restoreVolume: 0.41))?.accessibilityValue,
                       "0%，本次保持静音，可恢复至 41%")
        XCTAssertEqual(show(speaker(0), .remindersPaused)?.accessibilityValue, "0%，已保持静音，恢复提醒已暂停")
        XCTAssertEqual(show(speaker(0), .zero(previousVolume: 0.001))?.detail, "调零前 <1%，等待恢复")
        XCTAssertEqual(show(speaker(0), .playbackSilenced(restoreVolume: 0))?.detail, "")
        XCTAssertEqual(show(speaker(0), .playbackSilenced(restoreVolume: .infinity))?.detail, "")
        XCTAssertEqual(show(speaker(0.41), .remindersPaused)?.detail, "")
        XCTAssertEqual(show(speaker(0.41, muted: true), .mute(previousVolume: 0.41))?.detail,
                       "卫士超时自动静音 · 静音前 41%")
        XCTAssertEqual(show(speaker(0), .mute(previousVolume: 0))?.detail, "")
        XCTAssertEqual(show(speaker(0.41, muted: true), .mute(previousVolume: 0.7))?.detail, "")
        XCTAssertEqual(show(speaker(0.41, muted: true), .zero(previousVolume: 0.7))?.detail, "")
        XCTAssertEqual(show(speaker(0), .zero(previousVolume: .nan))?.detail, "")
        XCTAssertNil(show(speaker(.nan), .zero(previousVolume: 0.4)))
    }
    func testMenuDoesNotDisplayHistoryWithoutRecovery() {
        audio.device = speaker(0.64)
        audio.zeroSnapshot = VolumeSnapshot(values: [0.23, 0.64])
        controller.start(); time = 300; scheduler.action?()
        XCTAssertFalse(controller.recoveryContextRetained)
        XCTAssertNil(controller.menuVolumeAction)
        audio.device = speaker(0, muted: true); audio.onChange?()
        XCTAssertTrue(controller.device?.muted == true)
        XCTAssertNil(controller.menuVolumeAction)
        audio.device = speaker(0); audio.onChange?()
        XCTAssertNil(controller.menuVolumeAction)
        audio.device = speaker(0.18, muted: true); audio.onChange?()
        XCTAssertNil(controller.menuVolumeAction)
        audio.device = speaker(0); audio.onChange?()
        XCTAssertNil(controller.menuVolumeAction)
    }
    func testMenuAutomaticZeroClearsAfterRestoreOrManualVolume() throws {
        armRecovery()
        let expected = AutomaticVolumeAction.zero(previousVolume: speaker().volume)
        XCTAssertEqual(controller.menuVolumeAction, expected)
        guard let promptID = controller.recoveryPromptID else { throw GuardError("missing recovery prompt") }
        try controller.restoreVolume(for: promptID, targetPercent: 37)
        XCTAssertEqual(controller.device?.volume, 0.37)
        XCTAssertNil(controller.menuVolumeAction)
        time += 300; scheduler.action?()
        XCTAssertEqual(controller.menuVolumeAction, .zero(previousVolume: 0.37))
        guard let nextPrompt = controller.recoveryPromptID else { throw GuardError("missing next recovery prompt") }
        controller.keepSilent(for: nextPrompt, scope: .zeroRound)
        XCTAssertTrue(controller.recoveryContextRetained)
        XCTAssertEqual(controller.menuVolumeAction, .remindersPaused)
        XCTAssertEqual(controller.pendingRestorePercent, "37%")
        guard let zero = controller.device else { throw GuardError("missing zero device") }
        try controller.adjustOutputVolume(for: zero, percent: 23)
        XCTAssertNil(controller.menuVolumeAction); XCTAssertFalse(controller.zeroWatchSuppressed)
        guard let raised = controller.device else { throw GuardError("missing raised device") }
        try controller.adjustOutputVolume(for: raised, percent: 0)
        XCTAssertNil(controller.menuVolumeAction)
        XCTAssertEqual(controller.device?.volume, 0)
        audio.device = speaker(0.5); controller.refresh()
        time += 300; scheduler.action?()
        XCTAssertEqual(controller.menuVolumeAction, .zero(previousVolume: 0.5))
        guard let staleZero = controller.device else { throw GuardError("missing zero device") }
        audio.device = speaker(0.6)
        try controller.adjustOutputVolume(for: staleZero, percent: 0)
        XCTAssertNil(controller.menuVolumeAction)
    }
    func testMenuAutomaticZeroExpiresAfterOutputContinuityBreak() {
        let breaks: [() -> Void] = [
            { self.audio.device = speaker(0, id: 2) },
            { self.audio.device = speaker(0, uid: "different-uid") },
            { self.audio.device = speaker(0, route: "different-route") },
            { self.audio.device = nil },
            { self.audio.outputRouteGeneration += 1 },
            { self.controller.setSleeping(true); self.controller.setSleeping(false) },
            { self.audio.failRead = true }
        ]
        for breakContinuity in breaks {
            controller.stop()
            audio.device = speaker(); audio.failRead = false
            var p = Preferences(); p.recoveryPromptEnabled = true
            controller.configure(p); controller.start(); time += 300; scheduler.action?()
            XCTAssertNotNil(controller.menuVolumeAction)
            breakContinuity()
            controller.refresh()
            XCTAssertNil(controller.menuVolumeAction)
            audio.failRead = false; audio.device = speaker(0)
            controller.retry()
            time += 3; scheduler.action?(); controller.refresh()
            XCTAssertNil(controller.menuVolumeAction)
        }
    }
    func testMenuDoesNotInferSourceFromImplicitRecoveryOrWriteFailure() {
        var p = Preferences()
        p.recoveryPromptEnabled = true
        controller.configure(p)
        audio.device = speaker(0); controller.start()
        XCTAssertTrue(controller.recoveryImplicit)
        XCTAssertNil(controller.menuVolumeAction)
        audio.device = speaker(); audio.failPostZeroRead = true; audio.transient = true
        controller.refresh(); time += 300; scheduler.action?()
        XCTAssertTrue(controller.recoveryContextRetained)
        XCTAssertNil(controller.menuVolumeAction)
        audio.failRead = false; audio.failPostZeroRead = false
        time += 3; scheduler.action?()
        XCTAssertTrue(controller.recoveryContextRetained)
        XCTAssertEqual(controller.menuVolumeAction, .zero(previousVolume: 0.4))
        audio.device = speaker(); audio.failWrite = true
        controller.refresh(); time += 300; scheduler.action?()
        XCTAssertNil(controller.menuVolumeAction)
    }
    private func completeRecoveryConfirmation() {
        guard let deadline = scheduler.deadline, let action = scheduler.action else {
            XCTAssertTrue(false); return
        }
        time = deadline; action()
    }
    private func armRecovery(strict: Bool = false) {
        var p = Preferences(); p.recoveryPromptEnabled = true; p.detectSilentStream = strict
        controller.configure(p); controller.start(); time = 300; scheduler.action?()
        XCTAssertTrue(controller.recoveryContextRetained)
    }
    func testTransientRetryBackoffAndExhaustion() {
        audio.transient = true; audio.failStart = true; controller.start()
        XCTAssertEqual(scheduler.deadline, 3); XCTAssertEqual(controller.automaticRetryCount, 1)
        for (instant, next) in [(3.0, 13.0), (13.0, 43.0)] {
            time = instant; scheduler.action?(); XCTAssertEqual(scheduler.deadline, next)
        }
        time = 43; scheduler.action?()
        XCTAssertEqual(controller.state, .fault("start")); XCTAssertNil(scheduler.action)
        XCTAssertEqual(audio.starts, 4); XCTAssertEqual(controller.automaticRetryCount, 3)
        controller.refresh(); audio.onChange?(); XCTAssertEqual(audio.starts, 4)
        XCTAssertEqual(audio.writes, 0); XCTAssertEqual(audio.restoreWrites, 0)
        audio.failStart = false; controller.retry(); time = 46; scheduler.action?()
        XCTAssertEqual(controller.state, .waiting(346)); XCTAssertEqual(controller.automaticRetryCount, 0)
    }
    func testWatchdogRebuildsLatchedDetectionFault() {
        audio.failRead = true; controller.start()
        XCTAssertEqual(controller.state, .fault("read")); XCTAssertNil(scheduler.action)
        XCTAssertEqual(controller.lastFault?.message, "read")
        audio.failRead = false
        controller.heartbeat()
        XCTAssertEqual(controller.state, .waiting(300)); XCTAssertEqual(controller.automaticRetryCount, 0)
        XCTAssertEqual(audio.starts, 2); XCTAssertNotNil(audio.monitored)
        XCTAssertNil(controller.sustainedFaultMessage)
    }
    func testHeartbeatRechecksDormantStatesWithoutNotifications() {
        audio.device = speaker(0); controller.start()
        XCTAssertEqual(controller.state, .zero); XCTAssertNil(audio.monitored)
        audio.device = speaker()  // volume raised with no listener callback (silent notification loss)
        controller.heartbeat()
        XCTAssertEqual(controller.state, .waiting(300)); XCTAssertTrue(controller.monitorActive)
        XCTAssertNotNil(audio.monitored); XCTAssertEqual(audio.writes, 0)
        audio.activity = .playing; audio.onChange?()
        XCTAssertEqual(controller.state, .playing)
        audio.activity = .idle; time = 350  // playback stopped with no listener callback
        controller.heartbeat()
        XCTAssertEqual(controller.state, .waiting(650))
    }
    func testHeartbeatSkipsDuringWriteFaultPauseSleepAndCooldown() {
        for phase in 0...3 {
            tearDown(); setUp(); controller.start()
            var expected: GuardState = .waiting(300)
            if phase == 0 {
                audio.failWrite = true; time = 300; scheduler.action?()
                expected = .fault("write")
            } else if phase == 1 {
                var p = Preferences(); p.enabled = false; controller.configure(p); expected = .paused
            } else if phase == 2 {
                controller.setSleeping(true); expected = .sleeping
            } else {
                controller.retry(); expected = .retrying
            }
            let cooldownDeadline = scheduler.deadline
            let startsBefore = audio.starts
            audio.device = speaker(0.6)
            controller.heartbeat()
            XCTAssertEqual(controller.state, expected)
            XCTAssertEqual(audio.starts, startsBefore)
            if phase == 3 { XCTAssertEqual(scheduler.deadline, cooldownDeadline) }
        }
    }
    func testSustainedFaultWatchdogKeepsRebuildingWithThrottledDiagnostics() {
        var events: [DiagnosticEvent] = []; controller.onDiagnostic = { events.append($0) }
        audio.failRead = true; controller.start()
        XCTAssertEqual(events.filter { $0.kind == "fault" }.count, 1)
        for _ in 0..<20 { controller.heartbeat() }
        XCTAssertEqual(events.filter { $0.kind == "fault" }.count, 1)
        XCTAssertEqual(events.filter { $0.kind == "watchdogRetry" }.count, 1)
        XCTAssertEqual(controller.state, .fault("read"))
        XCTAssertEqual(controller.sustainedFaultMessage, "read")
        XCTAssertEqual(audio.starts, 21); XCTAssertEqual(audio.writes, 0)
        controller.heartbeat()
        XCTAssertEqual(events.filter { $0.kind == "watchdogRetry" }.count, 2)
        audio.failRead = false; controller.heartbeat()
        XCTAssertEqual(controller.state, .waiting(300)); XCTAssertNil(controller.sustainedFaultMessage)
    }
    func testHeartbeatPreservesRecoveryConfirmationDeadline() {
        armRecovery()
        audio.sources = [PlaybackProcess(pid: 1)]; audio.onChange?()
        XCTAssertEqual(scheduler.deadline, 302); XCTAssertTrue(controller.recoveryConfirmationActive)
        controller.heartbeat()
        XCTAssertEqual(scheduler.deadline, 302); XCTAssertTrue(controller.recoveryConfirmationActive)
        time = 302; scheduler.action?()
        XCTAssertTrue(controller.recoveryContextRetained); XCTAssertEqual(audio.restoreWrites, 0)
    }
    func testZeroCancellationReconcilesWithoutFaultLatch() {
        for changed in [speaker(0.2), speaker(id: 2)] {
            tearDown(); setUp(); controller.start()
            audio.beforeZero = { [unowned self] in self.audio.device = changed }
            audio.zeroFailure = AudioOperationFailure.cancelled("changed before write")
            time = 300; scheduler.action?()
            XCTAssertEqual(controller.state, .waiting(600)); XCTAssertEqual(audio.writes, 0)
            XCTAssertNil(controller.lastFault); XCTAssertEqual(controller.automaticRetryCount, 0)
            audio.beforeZero = nil; audio.zeroFailure = nil
            time = 600; scheduler.action?(); XCTAssertEqual(audio.writes, 1)
        }
        tearDown(); setUp(); controller.start()
        audio.beforeZero = { [unowned self] in self.audio.activity = .playing }
        audio.zeroFailure = AudioOperationFailure.cancelled("playback resumed")
        time = 300; scheduler.action?()
        XCTAssertEqual(controller.state, .playing); XCTAssertNil(scheduler.action); XCTAssertNil(controller.lastFault)
    }
    func testZeroPreflightReadCanRetryWithoutWriteLatch() {
        controller.start()
        audio.zeroFailure = AudioOperationFailure.preflight(GuardError("preflight read", retryable: true))
        time = 300; scheduler.action?()
        XCTAssertTrue(controller.automaticRetryPending); XCTAssertEqual(audio.writes, 0)
        audio.zeroFailure = nil; time = 303; scheduler.action?()
        XCTAssertEqual(controller.state, .waiting(603))
        time = 603; scheduler.action?(); XCTAssertEqual(audio.writes, 1)
    }
    func testManualZeroReadFailureRetriesAndExcludedDoesNotLatch() {
        controller.start(); audio.failRead = true; audio.transient = true; controller.zeroNow()
        XCTAssertTrue(controller.automaticRetryPending); XCTAssertEqual(audio.writes, 0)
        audio.failRead = false; time = 3; scheduler.action?()
        XCTAssertEqual(controller.state, .waiting(303))
        audio.device = speaker(builtIn: false); controller.zeroNow()
        XCTAssertEqual(controller.state, .excluded)
        audio.device = speaker(); audio.onChange?(); XCTAssertEqual(controller.state, .waiting(303))
    }
    func testManualZeroCannotInterruptRetryCooldown() {
        controller.start(); controller.retry(); let stale = scheduler.action
        controller.zeroNow(); XCTAssertEqual(audio.writes, 0)
        XCTAssertEqual(controller.state, .retrying)
        time = 3; stale?(); XCTAssertEqual(controller.state, .waiting(303))
    }
    func testRestoreChangedWithoutNotificationReleasesMonitor() {
        armRecovery(); let id = controller.recoveryPromptID!
        audio.device = speaker(0, id: 2)
        do { try controller.restoreVolume(for: id); XCTAssertTrue(false) } catch {}
        XCTAssertTrue(controller.recoveryContextRetained); XCTAssertTrue(controller.recoveryMonitoringActive)
        XCTAssertNotNil(audio.monitored); XCTAssertEqual(audio.restoreWrites, 0)
    }
    func testRestoreAdapterCancellationDoesNotLatch() {
        armRecovery(); let id = controller.recoveryPromptID!
        audio.restoreFailure = AudioOperationFailure.cancelled("route changed before write")
        do { try controller.restoreVolume(for: id); XCTAssertTrue(false) } catch {}
        XCTAssertTrue(controller.recoveryContextRetained); XCTAssertTrue(controller.recoveryImplicit)
        XCTAssertNotNil(audio.monitored)
        XCTAssertNil(controller.lastFault); XCTAssertEqual(audio.restoreWrites, 0)
        audio.device = speaker(); audio.onChange?(); XCTAssertEqual(controller.state, .waiting(600))
    }
    func testRestorePreflightTransientPreservesContext() throws {
        armRecovery(); let id = controller.recoveryPromptID!
        audio.restoreFailure = AudioOperationFailure.preflight(GuardError("read", retryable: true))
        do { try controller.restoreVolume(for: id); XCTAssertTrue(false) } catch {}
        XCTAssertTrue(controller.automaticRetryPending); XCTAssertTrue(controller.recoveryContextRetained)
        audio.restoreFailure = nil; time = 303; scheduler.action?()
        try controller.restoreVolume(for: id); XCTAssertEqual(audio.restoreWrites, 1)
    }
    func testQuietHealthyPeriodResetsBudgetBeforeNextFault() {
        controller.start(); audio.transient = true; audio.failRead = true; audio.onChange?()
        audio.failRead = false; time = 3; scheduler.action?()
        time = 64; audio.failRead = true; audio.onChange?()
        XCTAssertEqual(controller.automaticRetryCount, 1); XCTAssertEqual(scheduler.deadline, 67)
    }
    func testIgnoredPlaybackCountsAsHealthyRecovery() {
        var p = Preferences(); p.recoveryPromptEnabled = true
        p.ignoredRecoveryApps = [IgnoredRecoveryApp(bundleIdentifier: "example.ignored", name: "Ignored")]
        controller.configure(p); controller.start(); time = 300; scheduler.action?()
        audio.transient = true; audio.failRead = true; audio.onChange?()
        audio.failRead = false; audio.sources = [PlaybackProcess(pid: 1, bundleIdentifier: "example.ignored")]
        time = 303; scheduler.action?(); time = 364; audio.onChange?()
        XCTAssertEqual(controller.automaticRetryCount, 0); XCTAssertTrue(controller.recoveryContextRetained)
    }
    func testStopStartClearsDetectionFaultButNotWriteFault() {
        audio.failRead = true; controller.start(); controller.stop()
        audio.failRead = false; controller.start(); XCTAssertEqual(controller.state, .waiting(300))
        audio.failWrite = true; time = 300; scheduler.action?(); controller.stop(); controller.start()
        XCTAssertEqual(controller.state, .fault("write")); XCTAssertEqual(audio.writes, 0)
    }
    func testTransientRetryHealthBudgetAndFullIdlePeriod() {
        controller.start(); audio.transient = true; audio.failRead = true; audio.onChange?()
        XCTAssertTrue(controller.automaticRetryPending); XCTAssertEqual(scheduler.deadline, 3)
        audio.failRead = false; time = 3; scheduler.action?()
        XCTAssertEqual(scheduler.deadline, 303); XCTAssertEqual(audio.writes, 0)
        time = 10; audio.failRead = true; audio.onChange?()
        XCTAssertEqual(scheduler.deadline, 20); XCTAssertEqual(controller.automaticRetryCount, 2)
        audio.failRead = false; time = 20; scheduler.action?()
        time = 80; audio.onChange?(); XCTAssertEqual(controller.automaticRetryCount, 0)
        audio.failRead = true; audio.onChange?(); XCTAssertEqual(scheduler.deadline, 83)
    }
    func testTransientRetryPreservesRecoveryAndDeduplicatesPlayback() throws {
        armRecovery(strict: true)
        var prompts = 0; controller.onRecoveryPrompt = { _ in prompts += 1 }
        audio.activity = .playing; audio.onChange?(); completeRecoveryConfirmation()
        let id = controller.recoveryPromptID!; XCTAssertEqual(prompts, 1)
        audio.transient = true; audio.failPlayback = true; audio.onChange?()
        XCTAssertTrue(controller.recoveryContextRetained); XCTAssertNil(controller.recoveryPromptID)
        XCTAssertNil(audio.monitored); XCTAssertTrue(controller.automaticRetryPending)
        do { try controller.restoreVolume(for: id); XCTAssertTrue(false) } catch { XCTAssertEqual(audio.restoreWrites, 0) }
        audio.failPlayback = false; time = scheduler.deadline!; scheduler.action?()
        XCTAssertEqual(controller.recoveryPromptID, id); XCTAssertEqual(prompts, 1)
        audio.activity = .idle; audio.onChange?(); completeRecoveryConfirmation()
        audio.activity = .playing; audio.onChange?()
        completeRecoveryConfirmation(); XCTAssertEqual(prompts, 2)
        guard let fresh = controller.recoveryPromptID else { throw GuardError("missing fresh prompt") }
        XCTAssertNotEqual(fresh, id)
        do { try controller.restoreVolume(for: id); XCTAssertTrue(false) } catch { XCTAssertEqual(audio.restoreWrites, 0) }
        try controller.restoreVolume(for: fresh, targetPercent: 12)
        XCTAssertEqual(audio.device?.volume, 0.12)
    }
    func testTransientRetryRevalidatesOutputAndVolume() {
        for changed in [speaker(0, id: 2), speaker(0, route: "changed"), speaker(0.2), speaker(0, muted: true)] {
            tearDown(); setUp(); armRecovery(strict: true)
            let id = controller.recoveryPromptID!
            audio.transient = true; audio.failPlayback = true; audio.onChange?()
            audio.failPlayback = false; audio.device = changed; time = scheduler.deadline!; scheduler.action?()
            do { try controller.restoreVolume(for: id); XCTAssertTrue(false) }
            catch { XCTAssertEqual(audio.restoreWrites, 0) }
            // Zero-volume protected states re-arm implicit zero-watch; volume or mute changes do not.
            XCTAssertEqual(controller.recoveryContextRetained, changed.volume == 0 && !changed.muted)
        }
    }
    func testTransientRetryCancellationMatrix() {
        for action in 0...3 {
            tearDown(); setUp(); controller.start()
            audio.transient = true; audio.failRead = true; audio.onChange?()
            let stale = scheduler.action
            audio.failRead = false
            if action == 0 { controller.stop() }
            else if action == 1 { controller.setSleeping(true) }
            else { var p = Preferences(); p.enabled = action != 2; p.detectSilentStream = action == 3; controller.configure(p) }
            let starts = audio.starts; time = 3; stale?()
            XCTAssertEqual(audio.starts, starts); XCTAssertFalse(controller.automaticRetryPending)
            XCTAssertEqual(audio.writes, 0)
        }
    }
    func testTransientWriteFailuresNeverAutomaticallyRetry() {
        controller.start(); audio.transient = true; audio.failWrite = true
        time = 300; scheduler.action?()
        XCTAssertEqual(controller.state, .fault("write")); XCTAssertNil(scheduler.action)
        XCTAssertEqual(controller.automaticRetryCount, 0)
        controller.setSleeping(true); controller.setSleeping(false)
        XCTAssertEqual(controller.state, .fault("write")); XCTAssertNil(scheduler.action)
    }
    func testRestoreWriteFailureLatchesAndConsumesRecovery() {
        armRecovery(); let id = controller.recoveryPromptID!
        audio.transient = true; audio.failRestore = true
        do { try controller.restoreVolume(for: id); XCTAssertTrue(false) } catch { XCTAssertTrue(true) }
        XCTAssertFalse(controller.recoveryContextRetained); XCTAssertNil(scheduler.action)
        XCTAssertEqual(controller.state, .fault("restore write")); XCTAssertEqual(controller.automaticRetryCount, 0)
    }
    func testDiagnosticHistorySurvivesManualRetry() {
        var events: [DiagnosticEvent] = []; controller.onDiagnostic = { events.append($0) }
        audio.failStart = true; controller.start()
        let fault = controller.lastFault
        audio.failStart = false; controller.retry(); time = 3; scheduler.action?()
        XCTAssertEqual(controller.lastFault, fault)
        XCTAssertEqual(events.filter { $0.kind == "fault" }.count, 1)
        XCTAssertTrue(events.contains { $0.kind == "manualRetry" && $0.message.contains("start") })
    }
    func testTransientMonitorFailureAtZeroPreservesOriginal() throws {
        var p = Preferences(); p.recoveryPromptEnabled = true; controller.configure(p)
        controller.start(); audio.transient = true; audio.failZeroMonitor = true
        time = 300; scheduler.action?()
        XCTAssertEqual(audio.device?.volume, 0); XCTAssertTrue(controller.recoveryContextRetained)
        audio.failZeroMonitor = false; time = 303; scheduler.action?()
        try controller.restoreVolume(for: controller.recoveryPromptID!)
        XCTAssertEqual(audio.device?.volume, 0.4)
    }
    func testPostZeroReadTransientPreservesVerifiedSnapshot() throws {
        var p = Preferences(); p.recoveryPromptEnabled = true; controller.configure(p)
        controller.start(); audio.transient = true; audio.failPostZeroRead = true
        time = 300; scheduler.action?()
        XCTAssertEqual(audio.device?.volume, 0); XCTAssertTrue(controller.recoveryContextRetained)
        XCTAssertTrue(controller.automaticRetryPending)
        audio.failRead = false; time = 303; scheduler.action?()
        try controller.restoreVolume(for: controller.recoveryPromptID!)
        XCTAssertEqual(audio.device?.volume, 0.4); XCTAssertEqual(audio.writes, 1)
    }
    func testRestoreSelectedVolumeAndConsumeContext() throws {
        armRecovery()
        let id = controller.recoveryPromptID!
        try controller.restoreVolume(for: id, targetPercent: 12)
        XCTAssertEqual(audio.device?.volume, 0.12); XCTAssertEqual(audio.restoreWrites, 1)
        XCTAssertFalse(controller.recoveryContextRetained)
        do { try controller.restoreVolume(for: id, targetPercent: 80); XCTAssertTrue(false) }
        catch { XCTAssertEqual(audio.restoreWrites, 1) }
    }
    func testInvalidSelectionDoesNotWriteAndCanRetry() throws {
        armRecovery()
        let id = controller.recoveryPromptID!
        do { try controller.restoreVolume(for: id, targetPercent: 0); XCTAssertTrue(false) }
        catch { XCTAssertEqual(audio.restoreWrites, 0) }
        XCTAssertTrue(controller.recoveryContextRetained)
        try controller.restoreVolume(for: id, targetPercent: 100)
        XCTAssertEqual(audio.device?.volume, 1)
    }
    func testSelectedRestoreRejectsExternalChange() {
        armRecovery()
        let id = controller.recoveryPromptID!
        audio.device = speaker(0.3)
        do { try controller.restoreVolume(for: id, targetPercent: 12); XCTAssertTrue(false) }
        catch { XCTAssertEqual(audio.restoreWrites, 0) }
        XCTAssertEqual(audio.device?.volume, 0.3)
    }
    func testRetryRetainsRecoveryAndOriginalVolume() throws {
        armRecovery()
        let id = controller.recoveryPromptID!
        var prompts: [RecoveryPrompt] = []; controller.onRecoveryPrompt = { prompts.append($0) }
        controller.retry()
        XCTAssertTrue(controller.recoveryContextRetained); XCTAssertNil(controller.recoveryPromptID)
        XCTAssertFalse(controller.recoveryMonitoringActive); XCTAssertNil(audio.monitored)
        do { try controller.restoreVolume(for: id); XCTAssertTrue(false) }
        catch { XCTAssertEqual(audio.restoreWrites, 0) }
        time = 303; scheduler.action?()
        XCTAssertEqual(controller.recoveryPromptID, id); XCTAssertTrue(controller.recoveryMonitoringActive)
        audio.sources = [PlaybackProcess(pid: 1)]; audio.onChange?(); completeRecoveryConfirmation()
        XCTAssertEqual(prompts.count, 1); XCTAssertEqual(prompts.first?.volume, 0.4)
        try controller.restoreVolume(for: id)
        XCTAssertEqual(audio.restoreWrites, 1); XCTAssertEqual(audio.device?.volume, 0.4)
    }
    func testStrictRetryDoesNotTreatStartupAsPlayback() {
        armRecovery(strict: true)
        var prompts = 0; controller.onRecoveryPrompt = { _ in prompts += 1 }
        controller.retry(); audio.activity = .starting; time = 303; scheduler.action?()
        XCTAssertTrue(controller.recoveryMonitoringActive); XCTAssertFalse(controller.recoveryConfirmationActive)
        XCTAssertNil(scheduler.deadline); XCTAssertEqual(prompts, 0)
        audio.activity = .idle; time = 304; audio.onChange?()
        XCTAssertEqual(prompts, 0); XCTAssertFalse(controller.recoveryConfirmationActive)
        audio.activity = .playing; time = 305; audio.onChange?()
        XCTAssertEqual(scheduler.deadline, 307); completeRecoveryConfirmation()
        XCTAssertEqual(prompts, 1); XCTAssertEqual(audio.restoreWrites, 0)
    }
    func testRetryResetsCandidateAndInvalidatesOldDeadline() {
        armRecovery()
        var prompts = 0; controller.onRecoveryPrompt = { _ in prompts += 1 }
        audio.sources = [PlaybackProcess(pid: 1)]; audio.onChange?()
        let old = scheduler.action
        time = 301; controller.retry(); XCTAssertFalse(controller.recoveryConfirmationActive)
        time = 302; old?(); XCTAssertEqual(prompts, 0)
        time = 304; scheduler.action?(); XCTAssertEqual(scheduler.deadline, 306)
        completeRecoveryConfirmation(); XCTAssertEqual(prompts, 1)
    }
    func testRetryDoesNotRepeatAlreadyPromptedPlayback() {
        armRecovery(strict: true)
        var prompts = 0; controller.onRecoveryPrompt = { _ in prompts += 1 }
        audio.activity = .playing; audio.onChange?(); completeRecoveryConfirmation()
        XCTAssertEqual(prompts, 1)
        controller.retry(); audio.activity = .starting; time = 305; scheduler.action?()
        audio.activity = .playing; time = 306; audio.onChange?()
        XCTAssertEqual(prompts, 1); XCTAssertNil(scheduler.deadline)
        audio.activity = .idle; audio.onChange?(); completeRecoveryConfirmation()
        audio.activity = .playing; audio.onChange?(); completeRecoveryConfirmation()
        XCTAssertEqual(prompts, 2)
    }
    func testRetryPreservesRoundSilenceAndManualZero() {
        armRecovery(); controller.keepSilent(for: controller.recoveryPromptID!, scope: .zeroRound)
        controller.retry(); time = 303; scheduler.action?()
        XCTAssertTrue(controller.recoveryContextRetained); XCTAssertNil(audio.monitored)
        audio.device = speaker(); audio.onChange?(); controller.zeroNow()
        controller.retry(); time = 306; scheduler.action?()
        XCTAssertFalse(controller.recoveryContextRetained); XCTAssertEqual(audio.restoreWrites, 0)
    }
    func testRetryRevalidatesDeviceAndVolume() {
        armRecovery(); let id = controller.recoveryPromptID!
        controller.retry(); audio.device = speaker(0, id: 2)
        time = 303; scheduler.action?()
        XCTAssertTrue(controller.recoveryContextRetained); XCTAssertTrue(controller.recoveryMonitoringActive)
        XCTAssertNotNil(audio.monitored); XCTAssertTrue(controller.recoveryImplicit)
        do { try controller.restoreVolume(for: id); XCTAssertTrue(false) }
        catch { XCTAssertEqual(audio.restoreWrites, 0) }
    }
    func testRetryRejectsChangedNonzeroVolume() {
        armRecovery(); controller.retry(); audio.device = speaker(0.2)
        time = 303; scheduler.action?()
        XCTAssertFalse(controller.recoveryContextRetained); XCTAssertTrue(controller.monitorActive)
        XCTAssertEqual(scheduler.deadline, 603); XCTAssertEqual(audio.restoreWrites, 0)
    }
    func testRetrySettingsChangeConsumesContext() {
        armRecovery(strict: true); let id = controller.recoveryPromptID!
        controller.retry()
        var p = controller.preferences; p.detectSilentStream = false; controller.configure(p)
        XCTAssertFalse(controller.recoveryContextRetained)
        time = 303; scheduler.action?()
        XCTAssertTrue(controller.recoveryContextRetained); XCTAssertNotNil(audio.monitored)
        XCTAssertEqual(audio.signal, false)
        do { try controller.restoreVolume(for: id); XCTAssertTrue(false) }
        catch { XCTAssertEqual(audio.restoreWrites, 0) }
    }
    func testRetrySleepAndStopDiscardRetainedContext() {
        armRecovery(); controller.retry(); let old = scheduler.action
        controller.setSleeping(true); XCTAssertFalse(controller.recoveryContextRetained)
        time = 303; old?(); XCTAssertEqual(audio.starts, 1)
        controller.retry(); XCTAssertNil(scheduler.action)
        controller.setSleeping(false)
        XCTAssertTrue(controller.recoveryMonitoringActive); XCTAssertNotNil(audio.monitored)  // zero-watch after wake
        controller.stop(); controller.setSleeping(false); XCTAssertEqual(audio.starts, 2)
    }
    func testRetryFailureDiscardsRetainedContext() {
        armRecovery(); controller.retry(); audio.failStart = true
        time = 303; scheduler.action?()
        XCTAssertEqual(controller.state, .fault("start")); XCTAssertFalse(controller.recoveryContextRetained)
        XCTAssertEqual(controller.recoveryEndReason, "检测重建或读取失败：start")
        XCTAssertNil(scheduler.action); XCTAssertEqual(audio.restoreWrites, 0)
    }
    func testRetryRejectsRouteMuteMissingAndUncontrollable() {
        for changed: OutputDevice? in [speaker(0, route: "headphone"), speaker(0, muted: true),
                                      nil, speaker(0, controllable: false)] {
            let service = FakeAudio(), clock = FakeScheduler()
            var instant = 0.0, p = Preferences(); p.recoveryPromptEnabled = true
            let subject = GuardController(audio: service, scheduler: clock, preferences: p, now: { instant })
            subject.start(); instant = 300; clock.action?()
            let id = subject.recoveryPromptID!
            subject.retry(); service.device = changed; instant = 303; clock.action?()
            do { try subject.restoreVolume(for: id); XCTAssertTrue(false) }
            catch { XCTAssertEqual(service.restoreWrites, 0) }
            let watchable = changed.map { $0.volume == 0 && !$0.muted && $0.controllable } ?? false
            XCTAssertEqual(subject.recoveryContextRetained, watchable)
            XCTAssertEqual(service.monitored != nil, changed.map { $0.controllable && !$0.muted } ?? false)
            subject.stop()
        }
    }
    func testRetryDisabledSettingsAndStopCannotResurrectRecovery() {
        for variant in 0...3 {
            let service = FakeAudio(), clock = FakeScheduler()
            var instant = 0.0, p = Preferences(); p.recoveryPromptEnabled = true
            let subject = GuardController(audio: service, scheduler: clock, preferences: p, now: { instant })
            subject.start(); instant = 300; clock.action?(); subject.retry()
            let stale = clock.action
            if variant == 3 { subject.stop() }
            else {
                if variant == 0 { p.enabled = false }
                if variant == 1 { p.recoveryPromptEnabled = false }
                if variant == 2 { p.protectBuiltIn = false }
                subject.configure(p)
            }
            instant = 303; stale?()
            XCTAssertFalse(subject.recoveryContextRetained); XCTAssertNil(service.monitored)
            XCTAssertEqual(service.restoreWrites, 0); subject.stop()
        }
    }
    func testRetryRecoveryMonitorAndReadFailuresReleaseContext() {
        for variant in 0...2 {
            let service = FakeAudio(), clock = FakeScheduler()
            var instant = 0.0, p = Preferences(); p.recoveryPromptEnabled = true; p.detectSilentStream = true
            let subject = GuardController(audio: service, scheduler: clock, preferences: p, now: { instant })
            subject.start(); instant = 300; clock.action?(); subject.retry()
            if variant == 0 { service.failRead = true }
            if variant == 1 { service.failZeroMonitor = true }
            if variant == 2 { service.failPlayback = true }
            instant = 303; clock.action?()
            XCTAssertFalse(subject.recoveryContextRetained); XCTAssertNil(service.monitored)
            XCTAssertNotNil(subject.recoveryEndReason); XCTAssertEqual(service.restoreWrites, 0)
            subject.stop()
        }
    }
    func testAutoZeroAndRelease() {
        controller.start(); XCTAssertNotNil(audio.monitored); time = 300; scheduler.action?()
        XCTAssertEqual(audio.writes, 1); XCTAssertNil(audio.monitored); XCTAssertNil(scheduler.action)
        XCTAssertEqual(controller.state, .zero)
    }
    func testZeroDoesNotMonitor() {
        audio.device = speaker(0); controller.start()
        XCTAssertNil(audio.monitored); XCTAssertNil(scheduler.action); XCTAssertFalse(controller.monitorActive)
    }
    func testMutedDoesNotMonitor() {
        audio.device = speaker(muted: true); controller.start(); XCTAssertNil(audio.monitored)
        XCTAssertEqual(controller.state, .muted)
    }
    func testExcludedDoesNotMonitor() {
        audio.device = speaker(builtIn: false); controller.start(); XCTAssertNil(audio.monitored)
        XCTAssertEqual(controller.state, .excluded)
    }
    func testStaleTimerIgnoredOnPlayback() {
        controller.start(); let old = scheduler.action
        audio.activity = .playing; audio.onChange?(); time = 300; old?()
        XCTAssertEqual(audio.writes, 0); XCTAssertNil(scheduler.action)
    }
    func testStaleTimerIgnoredAfterStop() {
        controller.start(); let old = scheduler.action; controller.stop(); time = 300; old?()
        XCTAssertEqual(audio.writes, 0); XCTAssertNil(audio.onChange)
    }
    func testDeadlineRechecksPlayback() {
        controller.start(); audio.activity = .playing; time = 300; scheduler.action?()
        XCTAssertEqual(audio.writes, 0); XCTAssertEqual(controller.state, .playing)
    }
    func testDeadlineRechecksDevice() {
        controller.start(); audio.device = speaker(id: 2); time = 300; scheduler.action?()
        XCTAssertEqual(audio.writes, 0); XCTAssertEqual(scheduler.deadline, 600)
    }
    func testWakeRestartsGrace() {
        controller.start(); controller.setSleeping(true); time = 2000
        XCTAssertNil(audio.monitored); controller.setSleeping(false)
        XCTAssertEqual(scheduler.deadline, 2300); XCTAssertEqual(audio.writes, 0)
    }
    func testPreferenceChangeRestartsGrace() {
        controller.start(); time = 250; var p = Preferences(); p.minutes = 1; controller.configure(p)
        XCTAssertEqual(scheduler.deadline, 310)
    }
    func testPauseAndResume() {
        controller.start(); var p = Preferences(); p.enabled = false; controller.configure(p)
        XCTAssertNil(audio.monitored); XCTAssertNil(scheduler.action)
        time = 1000; p.enabled = true; controller.configure(p); XCTAssertEqual(scheduler.deadline, 1300)
    }
    func testSignalSwitchPassedToAdapter() {
        controller.start(); var p = Preferences(); p.detectSilentStream = true; controller.configure(p)
        XCTAssertTrue(audio.signal); p.detectSilentStream = false; controller.configure(p); XCTAssertFalse(audio.signal)
    }
    func testWriteFailureLatchesWithoutRetryLoop() {
        controller.start(); audio.failWrite = true; time = 300; scheduler.action?()
        XCTAssertEqual(controller.state, .fault("write")); XCTAssertNil(scheduler.action); XCTAssertNil(audio.monitored)
        audio.onChange?(); XCTAssertEqual(audio.writes, 0); XCTAssertNil(audio.monitored)
        audio.failWrite = false; controller.retry()
        XCTAssertEqual(controller.state, .retrying); XCTAssertEqual(scheduler.deadline, 303)
        XCTAssertEqual(audio.starts, 1); time = 303; scheduler.action?()
        XCTAssertEqual(audio.starts, 2); XCTAssertEqual(scheduler.deadline, 603)
    }
    func testRetryCooldownIgnoresCallbacksAndDuplicateRequests() {
        controller.start(); controller.retry()
        let retryAction = scheduler.action
        XCTAssertEqual(controller.state, .retrying); XCTAssertEqual(scheduler.deadline, 3)
        XCTAssertNil(audio.monitored); XCTAssertEqual(audio.starts, 1); XCTAssertEqual(audio.stops, 1)
        audio.onChange?(); controller.configure(.init()); controller.retry()
        XCTAssertEqual(controller.state, .retrying); XCTAssertEqual(scheduler.deadline, 3)
        XCTAssertEqual(audio.starts, 1); XCTAssertEqual(audio.stops, 1)
        time = 3; retryAction?()
        XCTAssertEqual(audio.starts, 2); XCTAssertNotNil(audio.monitored); XCTAssertEqual(scheduler.deadline, 303)
    }
    func testStopOrSleepInvalidatesPendingRetry() {
        controller.start(); controller.retry(); let stoppedAction = scheduler.action
        controller.stop(); time = 3; stoppedAction?(); XCTAssertEqual(audio.starts, 1)
        controller.start(); controller.retry(); let sleepingAction = scheduler.action
        controller.setSleeping(true); time = 6; sleepingAction?()
        XCTAssertEqual(controller.state, .sleeping); XCTAssertEqual(audio.starts, 2)
        controller.setSleeping(false)
        XCTAssertEqual(audio.starts, 3); XCTAssertEqual(scheduler.deadline, 306)
    }
    func testReadFailureDoesNotMute() {
        controller.start(); audio.failRead = true; time = 300; scheduler.action?()
        XCTAssertEqual(audio.writes, 0); XCTAssertEqual(controller.state, .fault("read"))
    }
    func testListenerFailureDoesNotMute() {
        audio.failMonitor = true; controller.start(); XCTAssertNil(scheduler.action)
        XCTAssertEqual(controller.state, .fault("monitor")); XCTAssertEqual(audio.writes, 0)
    }
    func testStartFailureVisible() {
        audio.failStart = true; controller.start(); XCTAssertEqual(controller.state, .fault("start"))
    }
    func testManualZeroAllowedDuringPlayback() {
        audio.activity = .playing; controller.start(); controller.zeroNow()
        XCTAssertEqual(audio.writes, 1); XCTAssertEqual(controller.state, .zero)
    }
    func testManualZeroRejectsExcluded() {
        audio.device = speaker(builtIn: false); controller.start(); controller.zeroNow(); XCTAssertEqual(audio.writes, 0)
    }
    func testRestorePlaybackNeverWritesNonzero() {
        audio.device = speaker(0); controller.start(); audio.activity = .playing; audio.onChange?()
        XCTAssertEqual(audio.writes, 0); XCTAssertEqual(audio.device?.volume, 0)
    }
    func testSelectedExternalGetsProtectionAndUnselectStops() {
        let external = speaker(uid: "usb", builtIn: false); audio.device = external; controller.start()
        var p = Preferences(); p.selectedDevices[external.selectionID] = external.name; controller.configure(p)
        XCTAssertNotNil(audio.monitored); p.selectedDevices = [:]; controller.configure(p); XCTAssertNil(audio.monitored)
    }
    func testUnknownPlaybackCancels() {
        controller.start(); audio.activity = .unknown; audio.onChange?()
        XCTAssertEqual(scheduler.deadline, 3); XCTAssertEqual(audio.writes, 0)
        XCTAssertTrue(controller.automaticRetryPending)
    }
    func testAutoZeroArmsRecoveryAndPromptsOnPlaybackEdge() throws {
        var p = Preferences(); p.recoveryPromptEnabled = true; p.recoveryPromptSeconds = 45
        controller.configure(p)
        var prompts: [RecoveryPrompt] = []; controller.onRecoveryPrompt = { prompts.append($0) }
        controller.start(); time = 300; scheduler.action?()
        XCTAssertEqual(controller.state, .zero); XCTAssertTrue(controller.recoveryMonitoringActive)
        XCTAssertNotNil(audio.monitored); XCTAssertEqual(audio.signal, false)
        audio.sources = [PlaybackProcess(pid: 123)]; audio.onChange?()
        XCTAssertTrue(prompts.isEmpty); XCTAssertTrue(controller.recoveryConfirmationActive)
        XCTAssertEqual(scheduler.deadline, 302)
        completeRecoveryConfirmation()
        XCTAssertFalse(controller.recoveryConfirmationActive)
        XCTAssertEqual(prompts.count, 1); XCTAssertEqual(prompts[0].volume, 0.4)
        XCTAssertEqual(prompts[0].timeout, 45); XCTAssertEqual(prompts[0].processes, audio.sources)
        audio.onChange?(); XCTAssertEqual(prompts.count, 1)
        try controller.restoreVolume(for: prompts[0].id)
        XCTAssertEqual(audio.restoreWrites, 1); XCTAssertEqual(audio.device?.volume, 0.4)
        XCTAssertFalse(controller.recoveryMonitoringActive)
    }
    func testChangingIgnoredAppsInvalidatesVisiblePrompt() throws {
        var p = Preferences(); p.recoveryPromptEnabled = true; p.recoveryPlaybackConfirmationMilliseconds = 500
        controller.configure(p)
        var prompt: RecoveryPrompt?; controller.onRecoveryPrompt = { prompt = $0 }
        controller.start(); time = 300; scheduler.action?()
        audio.sources = [PlaybackProcess(pid: 1, bundleIdentifier: "com.example.Player", name: "Player")]
        audio.onChange?(); time = 301; scheduler.action?()
        XCTAssertNotNil(prompt); XCTAssertNotNil(controller.recoveryPromptID)
        p.ignoredRecoveryApps = [IgnoredRecoveryApp(bundleIdentifier: "com.example.Player", name: "Player")]
        controller.configure(p)
        XCTAssertNil(controller.recoveryPromptID)
        do { try controller.restoreVolume(for: prompt!.id); XCTAssertTrue(false) } catch { XCTAssertEqual(audio.restoreWrites, 0) }
        audio.sources = []; audio.onChange?(); completeRecoveryConfirmation()
        audio.sources = [PlaybackProcess(pid: 2, bundleIdentifier: "com.example.Other", name: "Other")]; audio.onChange?()
        completeRecoveryConfirmation(); XCTAssertNotNil(controller.recoveryPromptID)
    }
    func testSynchronousRecoveryCallbackCannotResurrectContext() {
        var p = Preferences(); p.recoveryPromptEnabled = true; controller.configure(p)
        controller.onRecoveryPrompt = { [unowned self] prompt in try? self.controller.restoreVolume(for: prompt.id) }
        controller.start(); time = 300; scheduler.action?()
        audio.sources = [PlaybackProcess(pid: 123)]; audio.onChange?(); completeRecoveryConfirmation()
        XCTAssertEqual(audio.restoreWrites, 1); XCTAssertNil(controller.recoveryPromptID)
        XCTAssertFalse(controller.recoveryMonitoringActive)
    }
    func testRecoveryCanPromptAgainOnlyAfterPlaybackStops() {
        var p = Preferences(); p.recoveryPromptEnabled = true; controller.configure(p)
        var prompts: [RecoveryPrompt] = []; controller.onRecoveryPrompt = { prompts.append($0) }
        controller.start(); time = 300; scheduler.action?()
        audio.sources = [PlaybackProcess(pid: 1)]; audio.onChange?(); completeRecoveryConfirmation(); audio.onChange?()
        audio.sources = []; audio.onChange?(); completeRecoveryConfirmation()
        audio.sources = [PlaybackProcess(pid: 2)]; audio.onChange?()
        completeRecoveryConfirmation()
        XCTAssertEqual(prompts.count, 2)
    }
    func testRecoveryPromptRemainsValidWhenPlaybackStops() {
        armRecovery()
        var prompts: [RecoveryPrompt] = []; controller.onRecoveryPrompt = { prompts.append($0) }
        audio.sources = [PlaybackProcess(pid: 1)]; audio.onChange?(); completeRecoveryConfirmation()
        guard let first = prompts.first else { XCTAssertTrue(false); return }
        var presented = true
        controller.isRecoveryPromptPresented = { $0 == first.id && presented }
        audio.sources = []; audio.onChange?()
        time += 0.5; audio.sources = [PlaybackProcess(pid: 2)]; audio.onChange?()
        XCTAssertEqual(controller.recoveryPromptID, first.id)
        XCTAssertEqual(prompts.count, 1)
        audio.sources = []; audio.onChange?(); completeRecoveryConfirmation()
        XCTAssertEqual(controller.recoveryPromptID, first.id)
        controller.requestManualRecovery()
        audio.sources = [PlaybackProcess(pid: 3)]; audio.onChange?(); completeRecoveryConfirmation()
        XCTAssertEqual(controller.recoveryPromptID, first.id); XCTAssertEqual(prompts.count, 1)
        presented = false
        audio.onChange?(); XCTAssertEqual(prompts.count, 1)
        audio.sources = []; audio.onChange?(); completeRecoveryConfirmation()
        audio.sources = [PlaybackProcess(pid: 4)]; audio.onChange?(); completeRecoveryConfirmation()
        XCTAssertEqual(prompts.count, 2); XCTAssertNotEqual(controller.recoveryPromptID, first.id)
        audio.device = speaker(0, id: 2); audio.onChange?()
        XCTAssertNotEqual(controller.recoveryPromptID, prompts.last?.id)
        XCTAssertEqual(audio.restoreWrites, 0)
    }
    func testRecoveryConfirmationResetsWhenPlaybackStops() {
        var p = Preferences(); p.recoveryPromptEnabled = true; controller.configure(p)
        var prompts = 0; controller.onRecoveryPrompt = { _ in prompts += 1 }
        controller.start(); time = 300; scheduler.action?()
        audio.sources = [PlaybackProcess(pid: 1)]; audio.onChange?()
        let staleConfirmation = scheduler.action
        XCTAssertEqual(scheduler.deadline, 302)
        time = 301; audio.sources = []; audio.onChange?()
        XCTAssertNil(scheduler.action); XCTAssertFalse(controller.recoveryConfirmationActive)
        time = 302; staleConfirmation?(); XCTAssertEqual(prompts, 0)
        audio.sources = [PlaybackProcess(pid: 1)]; audio.onChange?()
        XCTAssertEqual(scheduler.deadline, 304)
        completeRecoveryConfirmation(); XCTAssertEqual(prompts, 1)
    }
    func testChangingRecoveryConfirmationRestartsCandidate() {
        var p = Preferences(); p.recoveryPromptEnabled = true; controller.configure(p)
        var prompts = 0; controller.onRecoveryPrompt = { _ in prompts += 1 }
        controller.start(); time = 300; scheduler.action?()
        audio.sources = [PlaybackProcess(pid: 1)]; audio.onChange?()
        time = 301; p.recoveryPlaybackConfirmationMilliseconds = 5_000; controller.configure(p)
        XCTAssertEqual(scheduler.deadline, 306); XCTAssertEqual(prompts, 0)
        completeRecoveryConfirmation(); XCTAssertEqual(prompts, 1)
    }
    func testRoundSilencePreservesRecoveryAndStopsMonitoring() {
        var p = Preferences(); p.recoveryPromptEnabled = true; controller.configure(p)
        var prompts: [RecoveryPrompt] = []; controller.onRecoveryPrompt = { prompts.append($0) }
        controller.start(); time = 300; scheduler.action?()
        audio.sources = [PlaybackProcess(pid: 1)]; audio.onChange?(); completeRecoveryConfirmation()
        XCTAssertEqual(prompts.count, 1); XCTAssertNotNil(controller.recoveryPromptID)
        controller.keepSilent(for: UUID(), scope: .zeroRound)
        XCTAssertNotNil(controller.recoveryPromptID); XCTAssertTrue(controller.recoveryMonitoringActive)
        controller.keepSilent(for: prompts[0].id, scope: .zeroRound)
        XCTAssertNil(controller.recoveryPromptID); XCTAssertFalse(controller.recoveryMonitoringActive)
        XCTAssertNil(audio.monitored); XCTAssertEqual(audio.restoreWrites, 0)
        XCTAssertEqual(audio.device?.volume, 0); XCTAssertEqual(controller.lastAction, "保持静音，不再提醒")
        XCTAssertEqual(controller.pendingRestorePercent, "40%")
        XCTAssertEqual(controller.menuVolumeAction, .remindersPaused)
        audio.sources = []; audio.onChange?(); audio.sources = [PlaybackProcess(pid: 2)]; audio.onChange?()
        XCTAssertEqual(prompts.count, 1)
        audio.device = speaker(0, muted: true); audio.onChange?()
        XCTAssertNil(controller.pendingRestorePercent)
        XCTAssertEqual(controller.menuVolumeAction, .remindersPaused)
        audio.device = speaker(0); audio.onChange?()
        XCTAssertTrue(controller.zeroWatchSuppressed); XCTAssertNil(audio.monitored)
        XCTAssertEqual(prompts.count, 1)
        do { _ = try controller.makeUpgradeRecovery(expectedID: nil); XCTAssertTrue(false) }
        catch { XCTAssertTrue(error.localizedDescription.contains("无法安全交接")) }
        audio.device = speaker(0, route: "new-output"); audio.onChange?()
        XCTAssertNil(controller.menuVolumeAction); XCTAssertNil(controller.pendingRestorePercent)
        XCTAssertFalse(controller.zeroWatchSuppressed)
    }
    func testKeepThisPlaybackSpansShortPauseAndOverlappingSources() {
        armRecovery()
        let first = PlaybackProcess(pid: 1), second = PlaybackProcess(pid: 2)
        var prompts: [RecoveryPrompt] = []; controller.onRecoveryPrompt = { prompts.append($0) }
        audio.sources = [first]; audio.onChange?(); completeRecoveryConfirmation()
        controller.keepSilent(for: prompts[0].id, scope: .playback)
        XCTAssertEqual(prompts[0].currentVolume, 0)
        XCTAssertTrue(controller.recoveryMonitoringActive); XCTAssertFalse(controller.zeroWatchSuppressed)
        XCTAssertEqual(controller.pendingRestorePercent, "40%"); XCTAssertEqual(audio.restoreWrites, 0)
        XCTAssertEqual(controller.menuVolumeAction, .playbackSilenced(restoreVolume: 0.4))
        audio.sources = [first, second]; audio.onChange?()
        audio.sources = [second]; audio.onChange?()
        audio.sources = []; audio.onChange?(); let cancelledStop = scheduler.action
        time += 1; audio.sources = [first]; audio.onChange?()
        time += 1; cancelledStop?(); XCTAssertEqual(prompts.count, 1)
        XCTAssertEqual(controller.menuVolumeAction, .playbackSilenced(restoreVolume: 0.4))
        audio.sources = []; audio.onChange?(); completeRecoveryConfirmation()
        XCTAssertEqual(controller.menuVolumeAction, .zero(previousVolume: 0.4))
        audio.sources = [second]; audio.onChange?(); completeRecoveryConfirmation()
        XCTAssertEqual(prompts.count, 2); XCTAssertEqual(prompts.last?.processes, [second])
    }
    func testRoundSilenceUpgradeAndManualRestoreAreExplicit() throws {
        let (id, p, original) = try explicitUpgradeFixture()
        controller.keepSilent(for: id, scope: .zeroRound)
        guard let exported = try controller.makeUpgradeRecovery(expectedID: id) else { throw GuardError("missing export") }
        let record = try JSONDecoder().decode(UpgradeRecovery.self, from: JSONEncoder().encode(exported))
        let next = FakeAudio(); next.device = speaker(0); next.upgradeLayout = [1, 2]
        next.sources = [PlaybackProcess(pid: 91)]
        let nextScheduler = FakeScheduler()
        let upgraded = GuardController(audio: next, scheduler: nextScheduler, preferences: p, now: { [unowned self] in self.time })
        defer { upgraded.stop() }
        var prompts: [RecoveryPrompt] = []; upgraded.onRecoveryPrompt = { prompts.append($0) }
        XCTAssertTrue(upgraded.start(upgrade: record)); XCTAssertTrue(upgraded.recoveryRoundSilenced)
        XCTAssertEqual(upgraded.menuVolumeAction, .remindersPaused)
        XCTAssertEqual(upgraded.pendingRestorePercent, "47%")
        XCTAssertEqual(upgraded.preferences, p); XCTAssertFalse(upgraded.recoveryMonitoringActive)
        XCTAssertEqual(next.restoreWrites, 0); XCTAssertTrue(prompts.isEmpty)
        upgraded.requestManualRecovery()
        guard let manual = prompts.last else { throw GuardError("missing manual confirmation") }
        XCTAssertTrue(manual.manual); XCTAssertEqual(manual.currentVolume, 0)
        XCTAssertEqual(next.restoreWrites, 0)
        try upgraded.restoreVolume(for: manual.id)
        XCTAssertEqual(next.restoredSnapshot?.values, original)
        XCTAssertFalse(upgraded.zeroWatchSuppressed); XCTAssertNil(upgraded.pendingRestorePercent)
        XCTAssertNil(upgraded.menuVolumeAction)
        next.sources = []; next.onChange?()
        if let deadline = nextScheduler.deadline { time = deadline; nextScheduler.action?() }
        XCTAssertEqual(next.device?.volume, 0); XCTAssertTrue(upgraded.recoveryMonitoringActive)
        next.sources = [PlaybackProcess(pid: 92)]; next.onChange?()
        if let deadline = nextScheduler.deadline { time = deadline; nextScheduler.action?() }
        XCTAssertEqual(prompts.count, 2)
        XCTAssertEqual(prompts.last?.manual, false)
    }
    func testUpgradeCarriesOnlyExplicitPlaybackSilenceAndAcceptsLegacyReceipt() throws {
        let (id, p, original) = try explicitUpgradeFixture()
        audio.sources = [PlaybackProcess(pid: 1)]; audio.onChange?(); completeRecoveryConfirmation()
        controller.keepSilent(for: id, scope: .playback)
        guard let exported = try controller.makeUpgradeRecovery(expectedID: id) else { throw GuardError("missing export") }
        let encoded = try JSONEncoder().encode(exported)
        var legacy = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        legacy.removeValue(forKey: "playbackSilenced"); legacy.removeValue(forKey: "roundSilenced")
        for (payload, expected) in [(encoded, AutomaticVolumeAction.playbackSilenced(restoreVolume: original[0])),
                                    (try JSONSerialization.data(withJSONObject: legacy), .zero(previousVolume: original[0]))] {
            let next = FakeAudio(); next.device = speaker(0); next.upgradeLayout = [1, 2]
            next.sources = audio.sources
            let subject = GuardController(audio: next, scheduler: FakeScheduler(), preferences: p)
            defer { subject.stop() }
            let decoded = try JSONDecoder().decode(UpgradeRecovery.self, from: payload)
            XCTAssertTrue(subject.start(upgrade: decoded)); XCTAssertEqual(subject.menuVolumeAction, expected)
            XCTAssertEqual(subject.pendingRestorePercent, "47%"); XCTAssertEqual(next.restoreWrites, 0)
            next.outputRouteGeneration += 1; next.onChange?()
            XCTAssertNil(subject.menuVolumeAction); XCTAssertNil(subject.pendingRestorePercent)
        }
    }
    private func startStrictZeroWatch(ignored: [IgnoredRecoveryApp] = []) {
        var p = Preferences()
        p.recoveryPromptEnabled = true; p.detectSilentStream = true; p.ignoredRecoveryApps = ignored
        controller.configure(p); audio.device = speaker(0); controller.start()
    }
    func testPCMSilenceKeepsTheHotPathLocal() {
        startStrictZeroWatch()
        let reads = audio.reads
        let fullChecks = controller.fullCheckCount
        var updates = 0
        controller.onUpdate = { updates += 1 }
        audio.sources = [PlaybackProcess(pid: 1)]
        for _ in 0..<30 { time += 0.5; audio.onSignalCheck?() }
        XCTAssertEqual(controller.signalCheckCount, 30)
        XCTAssertEqual(controller.fullCheckCount, fullChecks)
        XCTAssertEqual(audio.reads, reads)
        XCTAssertEqual(audio.sourceReads, 0)
        XCTAssertEqual(updates, 0)
        XCTAssertFalse(controller.recoveryConfirmationActive)
        controller.heartbeat()
        XCTAssertEqual(audio.reads, reads + 1)
    }
    func testPCMConfirmsRepeatedInStreamTransitions() {
        startStrictZeroWatch()
        var prompts = 0
        controller.onRecoveryPrompt = { _ in prompts += 1 }
        audio.sources = [PlaybackProcess(pid: 1)]
        for trial in 1...30 {
            time += 0.5; audio.activity = .playing; audio.onSignalCheck?()
            let deadline = time + 2
            XCTAssertEqual(scheduler.deadline, deadline)
            let reads = audio.sourceReads
            time += 0.5; audio.onSignalCheck?()
            XCTAssertEqual(audio.sourceReads, reads)
            time = deadline; scheduler.action?()
            XCTAssertEqual(prompts, trial)
            time += 0.5; audio.activity = .idle; audio.onSignalCheck?()
            completeRecoveryConfirmation()
        }
        XCTAssertEqual(audio.restoreWrites, 0)
    }
    func testPCMSourceChangeFromAllIgnoredToMixedWithoutHalEvent() {
        let ignore = IgnoredRecoveryApp(bundleIdentifier: "demo.ignore", name: "Ignored")
        let ignored = PlaybackProcess(pid: 10, bundleIdentifier: "demo.ignore")
        let eligible = PlaybackProcess(pid: 11, bundleIdentifier: "demo.eligible")
        startStrictZeroWatch(ignored: [ignore])
        var prompts: [RecoveryPrompt] = []
        controller.onRecoveryPrompt = { prompts.append($0) }
        audio.sources = [ignored]; audio.activity = .playing; audio.onSignalCheck?()
        XCTAssertNil(scheduler.deadline)
        let reads = audio.sourceReads
        time = 0.5; audio.onSignalCheck?()
        XCTAssertEqual(audio.sourceReads, reads)
        time = 1; audio.sources = [ignored, eligible]; audio.sourceStampChanged = true; audio.onSignalCheck?()
        XCTAssertEqual(scheduler.deadline, 3)
        time = 3; scheduler.action?()
        XCTAssertEqual(prompts.first?.processes, [eligible])
    }
    func testPCMDelayedEdgeIsConsumedOnceAndDeadlineReadsFreshSamples() {
        startStrictZeroWatch()
        var prompts = 0
        controller.onRecoveryPrompt = { _ in prompts += 1 }
        audio.sources = [PlaybackProcess(pid: 1)]
        audio.nextActivity = .playing
        audio.onSignalCheck?()
        XCTAssertEqual(scheduler.deadline, 2)
        XCTAssertTrue(controller.recoveryConfirmationActive)
        time = 2; scheduler.action?()
        XCTAssertEqual(prompts, 0)
        XCTAssertFalse(controller.recoveryConfirmationActive)
    }
    func testPCMDeadlineRevalidatesSourcesAndRoute() {
        let ignore = IgnoredRecoveryApp(bundleIdentifier: "demo.ignore", name: "Ignored")
        startStrictZeroWatch(ignored: [ignore])
        var prompts = 0
        controller.onRecoveryPrompt = { _ in prompts += 1 }
        audio.sources = [PlaybackProcess(pid: 1)]
        audio.activity = .playing; audio.onSignalCheck?()
        time = 2; audio.failSourceRead = true; scheduler.action?()
        XCTAssertEqual(prompts, 0)
        XCTAssertFalse(controller.recoveryConfirmationActive)
        time = 2.5; audio.failSourceRead = false; audio.onSignalCheck?()
        XCTAssertEqual(scheduler.deadline, 4.5)
        time = 4.5; audio.sources = [PlaybackProcess(pid: 2, bundleIdentifier: "demo.ignore")]
        scheduler.action?()
        XCTAssertEqual(prompts, 0)
        time = 5; audio.sources = [PlaybackProcess(pid: 1)]
        audio.onChange?()
        let old = scheduler.action
        time = 7; audio.device = speaker(0, id: 2); old?()
        XCTAssertEqual(prompts, 0)
        XCTAssertEqual(scheduler.deadline, 9)
    }
    func testPCMOldDeadlineAndTickCannotReuseRebuiltTap() {
        startStrictZeroWatch()
        var prompts = 0
        controller.onRecoveryPrompt = { _ in prompts += 1 }
        audio.activity = .playing; audio.onSignalCheck?()
        let old = scheduler.action
        let checks = controller.signalCheckCount
        time = 1; audio.signalRunID += 1; audio.onSignalCheck?()
        XCTAssertEqual(controller.signalCheckCount, checks)
        audio.onChange?()
        XCTAssertEqual(scheduler.deadline, 3)
        time = 2; old?()
        XCTAssertEqual(prompts, 0)
        let afterRebuild = scheduler.action
        let oldTick = audio.onSignalCheck
        controller.setSleeping(true)
        time = 4; oldTick?(); afterRebuild?()
        XCTAssertEqual(prompts, 0)
        XCTAssertEqual(controller.state, .sleeping)
        controller.setSleeping(false)
        XCTAssertEqual(scheduler.deadline, 6)
    }
    func testSilentStreamRecoveryWaitsForAudibleSignal() {
        var p = Preferences(); p.recoveryPromptEnabled = true; p.detectSilentStream = true; controller.configure(p)
        var prompts: [RecoveryPrompt] = []; controller.onRecoveryPrompt = { prompts.append($0) }
        controller.start(); time = 300; scheduler.action?()
        XCTAssertTrue(controller.recoveryMonitoringActive); XCTAssertTrue(audio.signal)
        audio.sources = [PlaybackProcess(pid: 1)]
        audio.activity = .idle; audio.onChange?()
        XCTAssertTrue(prompts.isEmpty)
        audio.activity = .playing; audio.onChange?(); completeRecoveryConfirmation()
        XCTAssertEqual(prompts.count, 1); XCTAssertEqual(prompts[0].processes, audio.sources)
        audio.onChange?(); XCTAssertEqual(prompts.count, 1)
        audio.activity = .idle; audio.onChange?(); completeRecoveryConfirmation()
        audio.activity = .playing; audio.onChange?(); completeRecoveryConfirmation(); XCTAssertEqual(prompts.count, 2)
    }
    func testSilentStreamRecoveryFailureKeepsSuccessfulZero() {
        var p = Preferences(); p.recoveryPromptEnabled = true; p.detectSilentStream = true; controller.configure(p)
        controller.start(); time = 300; scheduler.action?()
        audio.failPlayback = true; audio.onChange?()
        XCTAssertEqual(controller.state, .zero); XCTAssertEqual(audio.device?.volume, 0)
        XCTAssertNil(controller.recoveryPromptID); XCTAssertFalse(controller.recoveryMonitoringActive)
        XCTAssertNil(audio.monitored)
        XCTAssertEqual(controller.recoveryEndReason, "恢复信号检测失败：playback")
    }
    func testStrictZeroRebindsAndMuteEndsConfirmation() {
        var p = Preferences(); p.recoveryPromptEnabled = true; p.detectSilentStream = true
        controller.configure(p)
        audio.modelTapRebind = true
        var prompts = 0
        controller.onRecoveryPrompt = { _ in prompts += 1 }
        controller.start()
        let protectionRun = audio.signalRunID
        time = 300; scheduler.action?()
        XCTAssertEqual(audio.signalRunID, protectionRun + 1)
        XCTAssertTrue(controller.recoveryMonitoringActive)
        audio.activity = .playing; audio.onSignalCheck?()
        XCTAssertTrue(controller.recoveryConfirmationActive)
        let oldDeadline = scheduler.action
        time = 301; audio.device = speaker(0, muted: true); audio.onChange?()
        XCTAssertFalse(controller.recoveryMonitoringActive)
        XCTAssertFalse(audio.signal)
        time = 302; oldDeadline?()
        XCTAssertEqual(prompts, 0)
        audio.activity = .idle; audio.device = speaker(0); audio.onChange?()
        XCTAssertEqual(audio.signalRunID, protectionRun + 3)
        XCTAssertFalse(controller.recoveryConfirmationActive)
        audio.activity = .playing; audio.onSignalCheck?()
        time = 304; scheduler.action?()
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(audio.restoreWrites, 0)
    }
    func testChangingRecoveryDetectionModeInvalidatesContext() {
        var p = Preferences(); p.recoveryPromptEnabled = true; p.detectSilentStream = true; controller.configure(p)
        var prompts = 0; controller.onRecoveryPrompt = { _ in prompts += 1 }
        controller.start(); time = 300; scheduler.action?()
        let id = controller.recoveryPromptID!
        audio.sources = [PlaybackProcess(pid: 1)]
        p.detectSilentStream = false; controller.configure(p)
        XCTAssertNotEqual(controller.recoveryPromptID, id)
        XCTAssertTrue(controller.recoveryImplicit); XCTAssertNotNil(audio.monitored); XCTAssertEqual(audio.signal, false)
        XCTAssertEqual(audio.restoreWrites, 0); XCTAssertEqual(prompts, 0)
        XCTAssertEqual(controller.recoveryEndReason, "保护或恢复设置已变更")
    }
    func testExcludingRecoveryDeviceInvalidatesContext() {
        var p = Preferences(); p.recoveryPromptEnabled = true; controller.configure(p)
        controller.start(); time = 300; scheduler.action?()
        p.protectBuiltIn = false; controller.configure(p)
        XCTAssertNil(controller.recoveryPromptID); XCTAssertNil(audio.monitored)
    }
    func testManualZeroNeverArmsRecovery() {
        var p = Preferences(); p.recoveryPromptEnabled = true; controller.configure(p)
        audio.activity = .playing; controller.start(); controller.zeroNow()
        audio.sources = [PlaybackProcess(pid: 1)]; audio.onChange?()
        XCTAssertFalse(controller.recoveryMonitoringActive)
    }
    func testRecoveryRejectsChangedDeviceOrVolume() {
        var p = Preferences(); p.recoveryPromptEnabled = true; controller.configure(p)
        var prompt: RecoveryPrompt?; controller.onRecoveryPrompt = { prompt = $0 }
        controller.start(); time = 300; scheduler.action?()
        audio.sources = [PlaybackProcess(pid: 1)]; audio.onChange?(); completeRecoveryConfirmation()
        audio.device = speaker(0, id: 2); audio.onChange?()
        XCTAssertNotEqual(controller.recoveryPromptID, prompt!.id)
        do { try controller.restoreVolume(for: prompt!.id); XCTAssertTrue(false) }
        catch { XCTAssertEqual(audio.restoreWrites, 0) }
    }
    func testDisablingRecoveryReleasesZeroVolumeMonitor() {
        var p = Preferences(); p.recoveryPromptEnabled = true; controller.configure(p)
        controller.start(); time = 300; scheduler.action?(); XCTAssertTrue(controller.recoveryMonitoringActive)
        p.recoveryPromptEnabled = false; controller.configure(p)
        XCTAssertFalse(controller.recoveryMonitoringActive); XCTAssertNil(audio.monitored)
    }
    func testRecoveryListenerFailureDoesNotInvalidateSuccessfulZero() {
        var p = Preferences(); p.recoveryPromptEnabled = true; controller.configure(p)
        controller.start(); audio.failZeroMonitor = true; time = 300; scheduler.action?()
        XCTAssertEqual(controller.state, .zero); XCTAssertEqual(audio.device?.volume, 0)
        XCTAssertFalse(controller.recoveryMonitoringActive); XCTAssertNil(controller.recoveryPromptID)
    }
    func testSleepOrMissingDeviceInvalidatesRecovery() {
        var p = Preferences(); p.recoveryPromptEnabled = true; controller.configure(p)
        controller.start(); time = 300; scheduler.action?(); XCTAssertNotNil(controller.recoveryPromptID)
        controller.setSleeping(true); XCTAssertNil(controller.recoveryPromptID)
        controller.setSleeping(false); audio.device = speaker(); audio.onChange?(); time = 600; scheduler.action?()
        XCTAssertNotNil(controller.recoveryPromptID)
        audio.device = nil; audio.onChange?(); XCTAssertNil(controller.recoveryPromptID)
    }
    func testImplicitWatchReArmsAfterRecoveryInvalidation() throws {
        var events: [DiagnosticEvent] = []; controller.onDiagnostic = { events.append($0) }
        armRecovery()
        audio.device = speaker(0, route: "flipped"); audio.onChange?()  // route flip drops the credential
        XCTAssertTrue(controller.recoveryContextRetained); XCTAssertTrue(controller.recoveryMonitoringActive)
        XCTAssertTrue(controller.recoveryImplicit); XCTAssertNotNil(audio.monitored)
        XCTAssertTrue(events.contains { $0.kind == "implicitWatch" })
        var prompts: [RecoveryPrompt] = []; controller.onRecoveryPrompt = { prompts.append($0) }
        audio.sources = [PlaybackProcess(pid: 7)]; audio.onChange?(); completeRecoveryConfirmation()
        XCTAssertEqual(prompts.count, 1); XCTAssertEqual(prompts[0].volume, 0.25)
        XCTAssertFalse(prompts[0].originalVolumeKnown)
        try controller.restoreVolume(for: prompts[0].id)
        XCTAssertEqual(audio.device?.volume, 0.25); XCTAssertEqual(audio.restoreWrites, 1)
    }
    func testKeepSilentSuppressesZeroWatchUntilVolumeLeavesZero() {
        var p = Preferences(); p.recoveryPromptEnabled = true; controller.configure(p)
        var prompts: [RecoveryPrompt] = []; controller.onRecoveryPrompt = { prompts.append($0) }
        controller.start(); time = 300; scheduler.action?()
        audio.sources = [PlaybackProcess(pid: 1)]; audio.onChange?(); completeRecoveryConfirmation()
        XCTAssertEqual(prompts.count, 1)
        controller.keepSilent(for: prompts[0].id, scope: .zeroRound)
        XCTAssertTrue(controller.zeroWatchSuppressed)
        audio.sources = []; audio.onChange?()
        audio.sources = [PlaybackProcess(pid: 2)]; audio.onChange?()
        XCTAssertEqual(prompts.count, 1); XCTAssertNil(audio.monitored)
        audio.device = speaker(); audio.onChange?()  // leaving zero re-engages active protection
        XCTAssertFalse(controller.zeroWatchSuppressed); XCTAssertTrue(controller.monitorActive)
        audio.device = speaker(0); audio.onChange?()  // manual return to zero re-arms the watch
        XCTAssertTrue(controller.recoveryContextRetained); XCTAssertTrue(controller.recoveryImplicit)
        audio.sources = [PlaybackProcess(pid: 3)]; audio.onChange?(); completeRecoveryConfirmation()
        XCTAssertEqual(prompts.count, 2)
    }
    func testManualZeroSuppressesZeroWatchUntilVolumeLeavesZero() {
        var p = Preferences(); p.recoveryPromptEnabled = true; controller.configure(p)
        audio.activity = .playing; controller.start(); controller.zeroNow()
        XCTAssertTrue(controller.zeroWatchSuppressed)
        audio.sources = [PlaybackProcess(pid: 1)]; audio.onChange?()
        XCTAssertFalse(controller.recoveryMonitoringActive); XCTAssertNil(audio.monitored)
        audio.device = speaker(); audio.activity = .idle; audio.onChange?()
        XCTAssertFalse(controller.zeroWatchSuppressed)
        time = 300; scheduler.action?()  // idle again → fresh auto-zero with a verified snapshot
        XCTAssertEqual(audio.writes, 2); XCTAssertFalse(controller.recoveryImplicit)
    }
    func testImplicitWatchWithoutHistoryUsesSuggestedVolume() throws {
        var p = Preferences(); p.recoveryPromptEnabled = true; controller.configure(p)
        var prompts: [RecoveryPrompt] = []; controller.onRecoveryPrompt = { prompts.append($0) }
        audio.device = speaker(0); controller.start()
        XCTAssertTrue(controller.recoveryContextRetained); XCTAssertTrue(controller.recoveryImplicit)
        audio.sources = [PlaybackProcess(pid: 1)]; audio.onChange?(); completeRecoveryConfirmation()
        XCTAssertEqual(prompts.count, 1); XCTAssertEqual(prompts[0].volume, 0.25)
        XCTAssertFalse(prompts[0].originalVolumeKnown)
        try controller.restoreVolume(for: prompts[0].id)
        XCTAssertEqual(audio.device?.volume, 0.25); XCTAssertEqual(audio.restoreWrites, 1)
    }
    func testImplicitWatchRequiresEligibleDeviceAndSettings() {
        for variant in 0...4 {
            let service = FakeAudio(), clock = FakeScheduler()
            var instant = 0.0, p = Preferences(); p.recoveryPromptEnabled = true
            if variant == 0 { service.device = speaker(0, muted: true) }
            if variant == 1 { service.device = speaker(0, builtIn: false) }
            if variant == 2 { service.device = speaker(0, controllable: false) }
            if variant == 3 { p.recoveryPromptEnabled = false; service.device = speaker(0) }
            if variant == 4 { p.enabled = false; service.device = speaker(0) }
            let subject = GuardController(audio: service, scheduler: clock, preferences: p, now: { instant })
            subject.start()
            XCTAssertFalse(subject.recoveryContextRetained); XCTAssertNil(service.monitored)
            XCTAssertFalse(subject.recoveryImplicit); subject.stop()
        }
    }
    func testImplicitWatchEndsWhenVolumeLeavesZeroOrMutes() {
        var p = Preferences(); p.recoveryPromptEnabled = true; controller.configure(p)
        audio.device = speaker(0); controller.start()
        XCTAssertTrue(controller.recoveryImplicit)
        audio.device = speaker(0.3); audio.onChange?()
        XCTAssertFalse(controller.recoveryContextRetained); XCTAssertTrue(controller.monitorActive)
        audio.device = speaker(0, muted: true); audio.onChange?()  // zero takes precedence over muted
        XCTAssertFalse(controller.recoveryContextRetained); XCTAssertNil(audio.monitored)
        XCTAssertEqual(controller.state, .zero)
        audio.device = speaker(muted: true); audio.onChange?()
        XCTAssertEqual(controller.state, .muted)
    }
}

final class MeterTests: XCTestCase {
    func testAggregateStartsWithoutWaitingForPlayback() {
        let id = UUID()
        let properties = TapConfiguration.aggregateProperties(tapUUID: id)
        XCTAssertEqual(properties[kAudioAggregateDeviceTapAutoStartKey] as? Bool, false)
        XCTAssertEqual(properties[kAudioAggregateDeviceIsPrivateKey] as? Bool, true)
        let taps = properties[kAudioAggregateDeviceTapListKey] as? [[String: Any]]
        XCTAssertEqual(taps?.count, 1)
        XCTAssertEqual(taps?.first?[kAudioSubTapUIDKey] as? String, id.uuidString)
    }
    func testTapConfigurationDoesNotMuteOrCaptureMicrophone() {
        let description = TapConfiguration.description(deviceUID: "synthetic-output-uid")
        XCTAssertEqual(description.deviceUID, "synthetic-output-uid")
        XCTAssertTrue(description.isExclusive); XCTAssertTrue(description.isPrivate)
        XCTAssertTrue(description.processes.isEmpty)
        XCTAssertEqual(description.muteBehavior, .unmuted)
    }
    func testPlaybackProcessResolvesBareExecutableByPath() {
        let pid = pid_t(getpid())
        let process = SystemAudio.playbackProcess(pid: pid)
        XCTAssertEqual(process.pid, pid)
        XCTAssertNotNil(process.applicationIdentity)
        XCTAssertFalse(process.name?.isEmpty ?? true)
        if process.bundleIdentifier == nil {
            let entry = IgnoredRecoveryApp(bundleIdentifier: nil, bundlePath: process.bundlePath, name: process.name ?? "未命名进程")
            XCTAssertTrue(entry.matches(process))
        }
    }
    func testEnclosingApplicationResolvesUnregisteredChildByBundleMetadata() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let app = parent.appendingPathComponent("Chat.app")
        let contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "example.chat", "CFBundlePackageType": "APPL"]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        let helper = contents.appendingPathComponent("Frameworks/Chat Helper.app/Contents/MacOS/Chat Helper")
        let owner = SystemAudio.enclosingApplicationBundle(forPath: helper.path)
        XCTAssertEqual(owner?.bundleIdentifier, "example.chat")
        let entry = IgnoredRecoveryApp(bundleIdentifier: "example.chat", name: "Chat")
        XCTAssertTrue(entry.matches(PlaybackProcess(pid: 42, bundleIdentifier: owner?.bundleIdentifier)))
        XCTAssertNil(SystemAudio.enclosingApplicationBundle(forPath: app.path + ".backup/Contents/MacOS/helper"))
        XCTAssertNil(SystemAudio.enclosingApplicationBundle(forPath: app.path + "/tmp/helper"))
    }
    func testTapBindingOnlyChangesAtObservationBoundaries() {
        XCTAssertTrue(TapConfiguration.requiresRebuild(from: nil, to: speaker()))
        XCTAssertTrue(TapConfiguration.requiresRebuild(from: speaker(), to: speaker(0)))
        XCTAssertTrue(TapConfiguration.requiresRebuild(from: speaker(0), to: speaker()))
        XCTAssertTrue(TapConfiguration.requiresRebuild(from: speaker(0), to: speaker(0, muted: true)))
        XCTAssertTrue(TapConfiguration.requiresRebuild(from: speaker(0), to: speaker(0, route: "headphones")))
        XCTAssertTrue(TapConfiguration.requiresRebuild(from: speaker(0), to: speaker(0, id: 2)))
        XCTAssertFalse(TapConfiguration.requiresRebuild(from: speaker(), to: speaker(0.42)))
        XCTAssertFalse(TapConfiguration.requiresRebuild(from: speaker(0), to: speaker(0)))
    }
    func testMeterEmitsOnlyFirstNonzeroAfterDebouncedSilence() {
        let meter = sg_create()!
        defer { sg_destroy(meter) }
        let silence: [Float] = [0, -0.0]
        let tone: [Float] = [0.000001, 0]
        XCTAssertEqual(sg_consume(meter, silence, silence.count, 1), 0)
        XCTAssertEqual(sg_consume(meter, tone, tone.count, 100), 1)
        XCTAssertEqual(sg_consume(meter, tone, tone.count, 200), 0)
        XCTAssertEqual(sg_consume(meter, silence, silence.count, 600_000_199), 0)
        XCTAssertEqual(sg_consume(meter, tone, tone.count, 600_000_199), 0)
        XCTAssertEqual(sg_consume(meter, tone, tone.count, 1_200_000_199), 1)
    }
    func testSignalStartupGrace() throws {
        var health = SignalHealth(started: 1)
        XCTAssertEqual(try health.evaluate(now: 100, buffer: 0, sound: 0, invalid: false), .starting)
    }
    func testSignalMissingCallbacksFail() {
        var health = SignalHealth(started: 1)
        do { _ = try health.evaluate(now: 4_000_000_000, buffer: 0, sound: 0, invalid: false); XCTAssertTrue(false) }
        catch { XCTAssertTrue(true) }
    }
    func testSignalStaleCallbacksFail() {
        var health = SignalHealth(started: 1)
        do { _ = try health.evaluate(now: 4_000_000_000, buffer: 1_000_000_000, sound: 0, invalid: false); XCTAssertTrue(false) }
        catch { XCTAssertTrue(true) }
    }
    func testSignalDigitalSilenceTransitions() throws {
        var health = SignalHealth(started: 1)
        XCTAssertEqual(try health.evaluate(now: 100, buffer: 50, sound: 0, invalid: false), .idle)
        XCTAssertEqual(try health.evaluate(now: 1_000_000_000, buffer: 999_000_000, sound: 0, invalid: false), .idle)
    }
    func testSignalShortSoundRetainedAcrossDelayedPoll() throws {
        var health = SignalHealth(started: 1)
        _ = try health.evaluate(now: 100, buffer: 50, sound: 0, invalid: false)
        XCTAssertEqual(try health.evaluate(now: 3_000_000_000, buffer: 2_990_000_000, sound: 1_000_000_000, invalid: false), .playing)
        XCTAssertEqual(try health.evaluate(now: 3_500_000_000, buffer: 3_490_000_000, sound: 1_000_000_000, invalid: false), .idle)
    }
    func testSignalPauseUsesSixHundredMillisecondDebounce() throws {
        var health = SignalHealth(started: 1)
        _ = try health.evaluate(now: 1_000_000_000, buffer: 999_000_000, sound: 900_000_000, invalid: false)
        XCTAssertEqual(try health.evaluate(now: 1_499_999_999, buffer: 1_490_000_000, sound: 900_000_000, invalid: false), .playing)
        XCTAssertEqual(try health.evaluate(now: 1_500_000_000, buffer: 1_490_000_000, sound: 900_000_000, invalid: false), .idle)
    }
    func testSignalInvalidClockAndSamplesFail() {
        for (now, buffer, invalid): (UInt64, UInt64, Bool) in [(2, 3, false), (2, 1, true)] {
            var health = SignalHealth(started: 1)
            do { _ = try health.evaluate(now: now, buffer: buffer, sound: 0, invalid: invalid); XCTAssertTrue(false) }
            catch { XCTAssertTrue(true) }
        }
    }
    func testDigitalSilence() {
        let meter = sg_create()!; defer { sg_destroy(meter) }
        let samples: [Float] = [0, -0, 0]; _ = samples.withUnsafeBufferPointer { sg_consume(meter, $0.baseAddress, $0.count, 100) }
        XCTAssertEqual(sg_last_buffer(meter), 100); XCTAssertEqual(sg_last_sound(meter), 0)
    }
    func testQuietSoundIsNotSilence() {
        let meter = sg_create()!; defer { sg_destroy(meter) }
        let samples: [Float] = [0, Float.leastNonzeroMagnitude]
        _ = samples.withUnsafeBufferPointer { sg_consume(meter, $0.baseAddress, $0.count, 200) }
        XCTAssertEqual(sg_last_sound(meter), 200)
    }
    func testInvalidSamples() {
        let meter = sg_create()!; defer { sg_destroy(meter) }
        let samples: [Float] = [.nan]; _ = samples.withUnsafeBufferPointer { sg_consume(meter, $0.baseAddress, $0.count, 300) }
        XCTAssertEqual(sg_invalid(meter), 1)
    }
    func testInvalidSampleAfterSoundIsNotSkipped() {
        for invalid: Float in [.nan, .infinity, -.infinity] {
            let meter = sg_create()!
            let samples: [Float] = [0.1, 0, invalid]
            _ = samples.withUnsafeBufferPointer { sg_consume(meter, $0.baseAddress, $0.count, 300) }
            XCTAssertEqual(sg_invalid(meter), 1); XCTAssertEqual(sg_last_buffer(meter), 300)
            sg_destroy(meter)
        }
    }
    func testMissingBufferIsNotSilenceEvidence() {
        let meter = sg_create()!; defer { sg_destroy(meter) }
        sg_consume(meter, nil, 0, 300); XCTAssertEqual(sg_last_buffer(meter), 0)
    }
}

let policyTests = PolicyTests()
let controllerTests = ControllerTests()
let meterTests = MeterTests()
let suites: [(XCTestCase, [(String, () throws -> Void)])] = [
    (policyTests, [
        ("status presentation", policyTests.testStatusPresentation),
        ("menu countdown boundaries", policyTests.testMenuCountdownBoundaries),
        ("defaults", policyTests.testDefaultSettings),
        ("ignored app identity", policyTests.testIgnoredRecoveryAppIdentityAndMigration),
        ("ignored app mixed playback", policyTests.testIgnoredRecoveryAppMixedPlaybackStillPrompts),
        ("ignored nested app", policyTests.testIgnoredRecoveryAppMatchesNestedApplicationBundle),
        ("timeout bounds", policyTests.testTimeoutValidation),
        ("preferences persistence", policyTests.testPreferencesRoundTrip), ("corrupt preferences", policyTests.testCorruptPreferencesUseDefaults),
        ("legacy preferences migration", policyTests.testLegacyPreferencesMigration), ("recovery timeout bounds", policyTests.testRecoveryTimeoutValidation),
        ("recovery confirmation bounds", policyTests.testRecoveryConfirmationValidation),
        ("volume snapshot display", policyTests.testVolumeSnapshotUsesVisibleMaximum),
        ("bounded private diagnostics", policyTests.testDiagnosticJournalBoundedPersistentAndPrivate),
        ("audio error classification", policyTests.testAudioErrorRetryClassification),
        ("selected volume balance", policyTests.testSelectedVolumePreservesBalanceAndExactOriginal),
        ("selected volume invalid", policyTests.testSelectedVolumeRejectsInvalidTargetsAndSnapshots),
        ("invalid saved timeout", policyTests.testInvalidPersistedTimeoutSanitized), ("built-in default", policyTests.testDefaultOnlyBuiltIn),
        ("stable identity", policyTests.testDeviceIdentityNotName), ("disable built-in", policyTests.testBuiltInCanBeDisabled),
        ("exact deadline", policyTests.testInitialGraceAndExactDeadline), ("continuous playback", policyTests.testPlayingNeverHasDeadline),
        ("playback reset", policyTests.testPlaybackResetsDeadline), ("zero state", policyTests.testZeroCancelsAndPlaybackDoesNotRestore),
        ("volume change", policyTests.testManualVolumeChangeRestarts), ("device change", policyTests.testDeviceChangeRestarts),
        ("route change", policyTests.testRouteChangeRestarts), ("blocked states", policyTests.testBlockedStatesDiscardDeadline),
        ("invalid volume", policyTests.testInvalidVolumeCannotTrigger)
    ]),
    (controllerTests, [
        ("menu volume and manual zero", controllerTests.testMenuVolumeWorksFromZeroAndManualZeroSuppressesRecovery),
        ("menu volume mute and route", controllerTests.testMenuVolumePreservesMuteOnExcludedDeviceAndRejectsStaleRoute),
        ("menu volume channel scaling", controllerTests.testMenuVolumeChannelScaling),
        ("menu volume presentation", controllerTests.testMenuVolumePresentationDistinguishesScalarMuteAndAction),
        ("upgrade exact channels and no writes", controllerTests.testUpgradeCarriesExactChannelsAndNeverWritesOnImport),
        ("upgrade changed record or failed preflight", controllerTests.testUpgradeRejectsChangedRecordOrUnreadableSource),
        ("upgrade rejects changed output", controllerTests.testUpgradeRejectsChangedRouteVolumeMuteLayoutAndReadFailure),
        ("upgrade no record and manual change", controllerTests.testUpgradeNoRecordAndManualChangeAfterImport),
        ("upgrade prevents restoring an old route generation", controllerTests.testUpgradeRejectsOldRouteGenerationAfterImport),
        ("menu hides history without recovery", controllerTests.testMenuDoesNotDisplayHistoryWithoutRecovery),
        ("menu automatic zero restore and manual volume", controllerTests.testMenuAutomaticZeroClearsAfterRestoreOrManualVolume),
        ("menu automatic zero output continuity", controllerTests.testMenuAutomaticZeroExpiresAfterOutputContinuityBreak),
        ("menu no source from implicit recovery or failures", controllerTests.testMenuDoesNotInferSourceFromImplicitRecoveryOrWriteFailure),
        ("zero cancellation reconciliation", controllerTests.testZeroCancellationReconcilesWithoutFaultLatch),
        ("zero preflight read retry", controllerTests.testZeroPreflightReadCanRetryWithoutWriteLatch),
        ("manual zero read and exclusion", controllerTests.testManualZeroReadFailureRetriesAndExcludedDoesNotLatch),
        ("manual zero cooldown", controllerTests.testManualZeroCannotInterruptRetryCooldown),
        ("restore changed cleanup", controllerTests.testRestoreChangedWithoutNotificationReleasesMonitor),
        ("restore adapter cancellation", controllerTests.testRestoreAdapterCancellationDoesNotLatch),
        ("restore preflight retry", controllerTests.testRestorePreflightTransientPreservesContext),
        ("quiet healthy retry budget", controllerTests.testQuietHealthyPeriodResetsBudgetBeforeNextFault),
        ("ignored recovery healthy budget", controllerTests.testIgnoredPlaybackCountsAsHealthyRecovery),
        ("controller restart fault lifecycle", controllerTests.testStopStartClearsDetectionFaultButNotWriteFault),
        ("automatic retry backoff", controllerTests.testTransientRetryBackoffAndExhaustion),
        ("automatic retry healthy budget", controllerTests.testTransientRetryHealthBudgetAndFullIdlePeriod),
        ("automatic retry recovery dedup", controllerTests.testTransientRetryPreservesRecoveryAndDeduplicatesPlayback),
        ("automatic retry route safety", controllerTests.testTransientRetryRevalidatesOutputAndVolume),
        ("automatic retry cancellation", controllerTests.testTransientRetryCancellationMatrix),
        ("transient writes stay latched", controllerTests.testTransientWriteFailuresNeverAutomaticallyRetry),
        ("restore write latch", controllerTests.testRestoreWriteFailureLatchesAndConsumesRecovery),
        ("manual retry diagnostic history", controllerTests.testDiagnosticHistorySurvivesManualRetry),
        ("zero listener automatic retry", controllerTests.testTransientMonitorFailureAtZeroPreservesOriginal),
        ("post zero read recovery", controllerTests.testPostZeroReadTransientPreservesVerifiedSnapshot),
        ("selected restore", controllerTests.testRestoreSelectedVolumeAndConsumeContext),
        ("invalid selection retry", controllerTests.testInvalidSelectionDoesNotWriteAndCanRetry),
        ("selected restore external change", controllerTests.testSelectedRestoreRejectsExternalChange),
        ("retry retained original volume", controllerTests.testRetryRetainsRecoveryAndOriginalVolume),
        ("retry strict startup", controllerTests.testStrictRetryDoesNotTreatStartupAsPlayback),
        ("retry candidate restart", controllerTests.testRetryResetsCandidateAndInvalidatesOldDeadline),
        ("retry prompt deduplication", controllerTests.testRetryDoesNotRepeatAlreadyPromptedPlayback),
        ("retry keeps round silence and manual zero", controllerTests.testRetryPreservesRoundSilenceAndManualZero),
        ("retry changed device", controllerTests.testRetryRevalidatesDeviceAndVolume),
        ("retry changed volume", controllerTests.testRetryRejectsChangedNonzeroVolume),
        ("retry changed settings", controllerTests.testRetrySettingsChangeConsumesContext),
        ("retry sleep retained context", controllerTests.testRetrySleepAndStopDiscardRetainedContext),
        ("retry retained failure", controllerTests.testRetryFailureDiscardsRetainedContext),
        ("watchdog rebuild", controllerTests.testWatchdogRebuildsLatchedDetectionFault),
        ("heartbeat dormant recheck", controllerTests.testHeartbeatRechecksDormantStatesWithoutNotifications),
        ("heartbeat skip matrix", controllerTests.testHeartbeatSkipsDuringWriteFaultPauseSleepAndCooldown),
        ("sustained fault throttling", controllerTests.testSustainedFaultWatchdogKeepsRebuildingWithThrottledDiagnostics),
        ("heartbeat recovery deadline", controllerTests.testHeartbeatPreservesRecoveryConfirmationDeadline),
        ("retry device safety matrix", controllerTests.testRetryRejectsRouteMuteMissingAndUncontrollable),
        ("retry lifecycle safety matrix", controllerTests.testRetryDisabledSettingsAndStopCannotResurrectRecovery),
        ("retry failure safety matrix", controllerTests.testRetryRecoveryMonitorAndReadFailuresReleaseContext),
        ("auto zero cleanup", controllerTests.testAutoZeroAndRelease), ("zero no monitor", controllerTests.testZeroDoesNotMonitor),
        ("mute no monitor", controllerTests.testMutedDoesNotMonitor), ("excluded no monitor", controllerTests.testExcludedDoesNotMonitor),
        ("stale timer playback", controllerTests.testStaleTimerIgnoredOnPlayback), ("stale timer exit", controllerTests.testStaleTimerIgnoredAfterStop),
        ("deadline playback check", controllerTests.testDeadlineRechecksPlayback), ("deadline device check", controllerTests.testDeadlineRechecksDevice),
        ("wake grace", controllerTests.testWakeRestartsGrace), ("setting grace", controllerTests.testPreferenceChangeRestartsGrace),
        ("pause resume", controllerTests.testPauseAndResume), ("signal switch", controllerTests.testSignalSwitchPassedToAdapter),
        ("write failure latch", controllerTests.testWriteFailureLatchesWithoutRetryLoop), ("read failure", controllerTests.testReadFailureDoesNotMute),
        ("retry cooldown", controllerTests.testRetryCooldownIgnoresCallbacksAndDuplicateRequests),
        ("retry cancellation", controllerTests.testStopOrSleepInvalidatesPendingRetry),
        ("listener failure", controllerTests.testListenerFailureDoesNotMute), ("start failure", controllerTests.testStartFailureVisible),
        ("manual zero", controllerTests.testManualZeroAllowedDuringPlayback), ("manual excluded", controllerTests.testManualZeroRejectsExcluded),
        ("never restore", controllerTests.testRestorePlaybackNeverWritesNonzero), ("external selection", controllerTests.testSelectedExternalGetsProtectionAndUnselectStops),
        ("unknown playback", controllerTests.testUnknownPlaybackCancels),
        ("recovery playback edge", controllerTests.testAutoZeroArmsRecoveryAndPromptsOnPlaybackEdge),
        ("recovery callback reentrancy", controllerTests.testSynchronousRecoveryCallbackCannotResurrectContext),
        ("ignored app invalidates prompt", controllerTests.testChangingIgnoredAppsInvalidatesVisiblePrompt),
        ("recovery next playback", controllerTests.testRecoveryCanPromptAgainOnlyAfterPlaybackStops),
        ("recovery prompt survives confirmed stop", controllerTests.testRecoveryPromptRemainsValidWhenPlaybackStops),
        ("recovery confirmation reset", controllerTests.testRecoveryConfirmationResetsWhenPlaybackStops),
        ("recovery confirmation setting reset", controllerTests.testChangingRecoveryConfirmationRestartsCandidate),
        ("round silence retains target without monitoring", controllerTests.testRoundSilencePreservesRecoveryAndStopsMonitoring),
        ("recovery short pause and multiple sources", controllerTests.testKeepThisPlaybackSpansShortPauseAndOverlappingSources),
        ("round silence upgrade and manual restore", controllerTests.testRoundSilenceUpgradeAndManualRestoreAreExplicit),
        ("upgrade explicit playback silence and legacy receipt", controllerTests.testUpgradeCarriesOnlyExplicitPlaybackSilenceAndAcceptsLegacyReceipt),
        ("PCM local ticks", controllerTests.testPCMSilenceKeepsTheHotPathLocal),
        ("PCM repeated in-stream changes", controllerTests.testPCMConfirmsRepeatedInStreamTransitions),
        ("PCM missed HAL source event", controllerTests.testPCMSourceChangeFromAllIgnoredToMixedWithoutHalEvent),
        ("PCM delayed edge not consumed twice", controllerTests.testPCMDelayedEdgeIsConsumedOnceAndDeadlineReadsFreshSamples),
        ("PCM deadline revalidation", controllerTests.testPCMDeadlineRevalidatesSourcesAndRoute),
        ("PCM stale generation", controllerTests.testPCMOldDeadlineAndTickCannotReuseRebuiltTap),
        ("silent stream recovery signal edge", controllerTests.testSilentStreamRecoveryWaitsForAudibleSignal),
        ("silent stream recovery failure isolation", controllerTests.testSilentStreamRecoveryFailureKeepsSuccessfulZero),
        ("strict zero rebind and mute", controllerTests.testStrictZeroRebindsAndMuteEndsConfirmation),
        ("recovery detection mode invalidation", controllerTests.testChangingRecoveryDetectionModeInvalidatesContext),
        ("recovery device exclusion invalidation", controllerTests.testExcludingRecoveryDeviceInvalidatesContext),
        ("manual zero no recovery", controllerTests.testManualZeroNeverArmsRecovery),
        ("recovery changed device", controllerTests.testRecoveryRejectsChangedDeviceOrVolume),
        ("disable recovery", controllerTests.testDisablingRecoveryReleasesZeroVolumeMonitor),
        ("recovery listener isolation", controllerTests.testRecoveryListenerFailureDoesNotInvalidateSuccessfulZero),
        ("recovery lifecycle invalidation", controllerTests.testSleepOrMissingDeviceInvalidatesRecovery),
        ("implicit watch re-arm", controllerTests.testImplicitWatchReArmsAfterRecoveryInvalidation),
        ("keep silent zero watch", controllerTests.testKeepSilentSuppressesZeroWatchUntilVolumeLeavesZero),
        ("manual zero zero watch", controllerTests.testManualZeroSuppressesZeroWatchUntilVolumeLeavesZero),
        ("implicit watch unknown volume", controllerTests.testImplicitWatchWithoutHistoryUsesSuggestedVolume),
        ("implicit watch eligibility", controllerTests.testImplicitWatchRequiresEligibleDeviceAndSettings),
        ("implicit watch invalidation", controllerTests.testImplicitWatchEndsWhenVolumeLeavesZeroOrMutes)
    ]),
    (meterTests, [("aggregate immediate start", meterTests.testAggregateStartsWithoutWaitingForPlayback),
                  ("tap configuration", meterTests.testTapConfigurationDoesNotMuteOrCaptureMicrophone),
                  ("tap binding boundaries", meterTests.testTapBindingOnlyChangesAtObservationBoundaries),
                  ("meter onset notification", meterTests.testMeterEmitsOnlyFirstNonzeroAfterDebouncedSilence),
                  ("bundle owner for unregistered helper", meterTests.testEnclosingApplicationResolvesUnregisteredChildByBundleMetadata),
                  ("bare executable identity", meterTests.testPlaybackProcessResolvesBareExecutableByPath),
                  ("signal startup", meterTests.testSignalStartupGrace), ("signal absent", meterTests.testSignalMissingCallbacksFail),
                  ("signal stale", meterTests.testSignalStaleCallbacksFail), ("signal silence", meterTests.testSignalDigitalSilenceTransitions),
                  ("signal delayed poll", meterTests.testSignalShortSoundRetainedAcrossDelayedPoll), ("signal corrupt", meterTests.testSignalInvalidClockAndSamplesFail),
                  ("signal pause debounce", meterTests.testSignalPauseUsesSixHundredMillisecondDebounce),
                  ("digital silence", meterTests.testDigitalSilence), ("quiet sound", meterTests.testQuietSoundIsNotSilence),
                  ("invalid samples", meterTests.testInvalidSamples),
                  ("invalid samples after sound", meterTests.testInvalidSampleAfterSoundIsNotSkipped),
                  ("missing callback", meterTests.testMissingBufferIsNotSilenceEvidence)])
]
var count = 0
for (suite, tests) in suites {
    for (name, test) in tests {
        count += 1; suite.setUp(); let before = failures
        do { try test() } catch { failures += 1; print("FAIL \(name): \(error)") }
        suite.tearDown(); print("\(failures == before ? "PASS" : "FAIL") \(name)")
    }
}
print("TESTS=\(count); ASSERTIONS=\(assertions); FAILURES=\(failures)")
exit(failures == 0 ? 0 : 1)
