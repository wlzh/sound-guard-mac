import CoreAudio
import Darwin
import Foundation
import AppKit
import GuardCore

public final class SystemAudio: AudioService {
    public var onChange: (() -> Void)?
    public var onSignalCheck: (() -> Void)?
    public private(set) var signalRunID: UInt64 = 0
    public private(set) var outputRouteGeneration: UInt64 = 0
    public private(set) var sourceCheckCount = 0
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private let baseline = Listeners()
    private let outputListeners = Listeners()
    private let processListeners = Listeners()
    private var tap: SignalTap?
    private var monitored: OutputDevice?
    private var pending = false
    private var active = false
    public private(set) var upgradeOutputChanged = false
    private var upgradeWatch = false
    private var lifecycle: UInt64 = 0
    private var signalSourcesWatched = false
    private var signalSourcePIDs: [AudioObjectID: pid_t]?
    public var listenerCount: Int { baseline.count + outputListeners.count + processListeners.count }
    public var playbackListenerCount: Int { processListeners.count }
    public var signalActive: Bool { tap != nil }
    public var signalHasFreshSamples: Bool { tap?.hasFreshSamples ?? false }
    public var signalSampleAges: (buffer: UInt64?, sound: UInt64?) { tap?.sampleAges ?? (nil, nil) }
    public init() {}
    /// A short-lived, read-only witness. An unrelated aggregate-device removal is not a route change.
    public func startUpgradeWatch() throws -> OutputDevice {
        active = true
        upgradeWatch = true
        upgradeOutputChanged = false
        try baseline.replace([
            Property(system, kAudioHardwarePropertyDefaultOutputDevice),
            Property(system, kAudioHardwarePropertyServiceRestarted)
        ], changed: { [weak self] _ in self?.upgradeOutputChanged = true })
        guard let output = try currentDevice(), output.controllable, !output.muted, output.volume == 0 else {
            throw GuardError("升级观测需要同一可控的未静音零音量输出")
        }
        return output
    }
    private func changed() {
        guard active, !pending else { return }
        pending = true
        let token = lifecycle
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lifecycle == token else { return }; self.pending = false
            if self.active { self.onChange?() }
        }
    }
    public func start() throws {
        active = true
        try baseline.replace([
            Property(system, kAudioHardwarePropertyDefaultOutputDevice),
            Property(system, kAudioHardwarePropertyDevices),
            Property(system, kAudioHardwarePropertyServiceRestarted)
        ], changed: { [weak self] property in
            guard let self else { return }
            if property.selector == kAudioHardwarePropertyServiceRestarted {
                self.outputRouteGeneration &+= 1
                self.outputListeners.clear(); self.processListeners.clear()
                self.dropTap()
            } else if property.selector == kAudioHardwarePropertyDefaultOutputDevice {
                self.outputRouteGeneration &+= 1
                self.dropTap()
            }
            self.changed()
        })
    }
    public func stop() {
        active = false; lifecycle &+= 1; pending = false; monitored = nil
        upgradeWatch = false
        dropTap()
        processListeners.clear(); outputListeners.clear(); baseline.clear()
    }
    private func controls(_ id: UInt32) throws -> [Property] {
        let main = Property(id, kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeOutput)
        if main.exists && main.settable { return [main] }
        let streams = try Property(id, kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput).array()
        var count: UInt32 = 0
        for stream in streams {
            let format = try Property(stream, kAudioStreamPropertyVirtualFormat).scalar(AudioStreamBasicDescription())
            count += format.mChannelsPerFrame
        }
        guard count > 0, count <= 64 else { return [] }
        let channels = (1...count).map { Property(id, kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeOutput, $0) }
        return channels.allSatisfy { $0.exists && $0.settable } ? channels : []
    }
    private func inspect(_ id: UInt32) throws -> OutputDevice {
        let uid = try Property(id, kAudioDevicePropertyDeviceUID).string()
        let name = try Property(id, kAudioObjectPropertyName).string()
        let transport = try Property(id, kAudioDevicePropertyTransportType).scalar(UInt32(0))
        let streams = try Property(id, kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput).array()
        let terminals = try streams.map { try Property($0, kAudioStreamPropertyTerminalType).scalar(UInt32(0)) }
        let source = Property(id, kAudioDevicePropertyDataSource, kAudioDevicePropertyScopeOutput)
        let sourceValue: UInt32? = source.exists ? try source.scalar(UInt32(0)) : nil
        let jack = Property(id, kAudioDevicePropertyJackIsConnected, kAudioDevicePropertyScopeOutput)
        let jackConnected: Bool = jack.exists ? try jack.scalar(UInt32(0)) != 0 : false
        // Never infer built-in speakers from a localized device name alone.
        let internalSpeakerSource: UInt32 = 0x6973706b // 'ispk'
        let builtIn = transport == kAudioDeviceTransportTypeBuiltIn && !jackConnected &&
            (sourceValue == internalSpeakerSource || (sourceValue == nil && !terminals.isEmpty &&
              terminals.allSatisfy { $0 == kAudioStreamTerminalTypeSpeaker }))
        let route = "\(sourceValue.map(String.init) ?? "none"):\(jackConnected):" + terminals.map(String.init).joined(separator: ",")
        let controls = try controls(id)
        let volumes = try controls.map { try $0.scalar(Float32(0)) }
        guard volumes.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { throw GuardError("设备音量无效") }
        let mute = Property(id, kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
        let muted = mute.exists ? try mute.scalar(UInt32(0)) != 0 : false
        return OutputDevice(id: id, uid: uid, name: name, route: route, builtInSpeaker: builtIn,
                            volume: volumes.max() ?? 0, muted: muted, controllable: !controls.isEmpty)
    }
    public func devices() throws -> [OutputDevice] {
        let ids = try Property(system, kAudioHardwarePropertyDevices).array()
        return ids.compactMap { id in
            guard let streams = try? Property(id, kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput).array(),
                  !streams.isEmpty, id != tap?.aggregateID else { return nil }
            if let device = try? inspect(id) { return device }
            return OutputDevice(id: id,
                uid: (try? Property(id, kAudioDevicePropertyDeviceUID).string()) ?? "unavailable:\(id)",
                name: ((try? Property(id, kAudioObjectPropertyName).string()) ?? "未知输出设备") + "（属性读取失败）",
                route: "unknown", builtInSpeaker: false, volume: 0, controllable: false)
        }
    }
    public func currentDevice() throws -> OutputDevice? {
        let id = try Property(system, kAudioHardwarePropertyDefaultOutputDevice).scalar(UInt32(0))
        guard id != 0 else { outputListeners.clear(); return nil }
        do {
            return try outputDevice(id)
        } catch {
            // The default device can vanish between reading its ID and inspecting it during a
            // route change; re-read the default once and inspect the settled device.
            guard (error as? GuardError)?.retryable == true else { throw error }
            let fresh = try Property(system, kAudioHardwarePropertyDefaultOutputDevice).scalar(UInt32(0))
            guard fresh != 0, fresh != id else { throw error }
            return try outputDevice(fresh)
        }
    }
    private func outputDevice(_ id: UInt32) throws -> OutputDevice {
        let device = try inspect(id)
        var watch = Set(try controls(id))
        for selector in [kAudioDevicePropertyMute, kAudioDevicePropertyDataSource,
                         kAudioDevicePropertyJackIsConnected, kAudioDevicePropertyStreams] {
            let p = Property(id, selector, kAudioDevicePropertyScopeOutput)
            if p.exists { watch.insert(p) }
        }
        for selector in [kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyOwnedObjects] {
            let p = Property(id, selector); if p.exists { watch.insert(p) }
        }
        for stream in try Property(id, kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput).array() {
            watch.insert(Property(stream, kAudioStreamPropertyVirtualFormat))
            watch.insert(Property(stream, kAudioStreamPropertyTerminalType))
        }
        if active {
            try outputListeners.replace(watch, changed: { [weak self] property in
                guard let self else { return }
                if self.upgradeWatch { self.upgradeOutputChanged = true; return }
                switch property.selector {
                case kAudioDevicePropertyDataSource, kAudioDevicePropertyJackIsConnected,
                     kAudioDevicePropertyStreams, kAudioDevicePropertyDeviceIsAlive,
                     kAudioStreamPropertyVirtualFormat, kAudioStreamPropertyTerminalType:
                    self.outputRouteGeneration &+= 1
                    self.dropTap()
                default: break
                }
                self.changed()
            })
        }
        return device
    }
    public func setMonitoring(device: OutputDevice?, signal: Bool) throws {
        guard let device else { monitored = nil; dropTap(); processListeners.clear(); return }
        if TapConfiguration.requiresRebuild(from: monitored, to: device) {
            dropTap(); processListeners.clear()
        }
        monitored = device
        if signal {
            if tap == nil {
                processListeners.clear()
                signalRunID &+= 1
                let token = signalRunID
                tap = try SignalTap(device: device, changed: { [weak self] in
                    guard let self, self.active, !self.pending, self.signalRunID == token else { return }
                    self.onSignalCheck?()
                })
            }
        } else {
            dropTap()
            try reconcileProcessListeners()
        }
    }
    private func dropTap() {
        if tap != nil { signalRunID &+= 1; tap = nil }
        if signalSourcesWatched { processListeners.clear() }
        signalSourcesWatched = false
        signalSourcePIDs = nil
    }
    public func watchSignalSources(_ enabled: Bool) -> Bool {
        guard tap != nil else { return false }
        if !enabled {
            if signalSourcesWatched { processListeners.clear() }
            signalSourcesWatched = false
            signalSourcePIDs = nil
            return true
        }
        do {
            try reconcileProcessListeners()
            signalSourcesWatched = true
            return true
        } catch {
            // Keep PCM authoritative even if HAL cannot watch source changes; retry only while playing.
            processListeners.clear()
            signalSourcesWatched = false
            return false
        }
    }
    private func reconcileProcessListeners() throws {
        let processes = try Property(system, kAudioHardwarePropertyProcessObjectList).array()
        func attach(_ list: [UInt32]) throws {
            var properties: Set<Property> = [Property(system, kAudioHardwarePropertyProcessObjectList)]
            for process in list {
                properties.insert(Property(process, kAudioProcessPropertyIsRunningOutput))
                properties.insert(Property(process, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput))
            }
            try processListeners.replace(properties, changed: { [weak self] _ in self?.changed() })
        }
        do { try attach(processes) }
        catch {
            // A process may exit between enumeration and registration. Reconcile once, not a polling loop.
            let fresh = try Property(system, kAudioHardwarePropertyProcessObjectList).array()
            guard Set(fresh) != Set(processes) else { throw error }
            try attach(fresh)
        }
    }
    public func playback(for device: OutputDevice, signal: Bool) throws -> Playback {
        if signal {
            guard let tap else { return .unknown }
            return try tap.playback()
        }
        for process in try Property(system, kAudioHardwarePropertyProcessObjectList).array() {
            do {
                let running = try Property(process, kAudioProcessPropertyIsRunningOutput).scalar(UInt32(0))
                if running != 0 {
                    let devices = try Property(process, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput).array()
                    if devices.contains(device.id) { return .playing }
                }
            } catch {
                let current = try Property(system, kAudioHardwarePropertyProcessObjectList).array()
                if current.contains(process) { throw error }
            }
        }
        return .idle
    }
    private struct ProcessStamp {
        let object: AudioObjectID
        let pid: pid_t
    }
    private func outputProcessStamps(for device: OutputDevice) throws -> [ProcessStamp] {
        var result: [ProcessStamp] = []
        for process in try Property(system, kAudioHardwarePropertyProcessObjectList).array() {
            do {
                guard try Property(process, kAudioProcessPropertyIsRunningOutput).scalar(UInt32(0)) != 0 else { continue }
                let devices = try Property(process, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput).array()
                guard devices.contains(device.id) else { continue }
                let pid = (try? Property(process, kAudioProcessPropertyPID).scalar(pid_t(0))) ?? 0
                result.append(ProcessStamp(object: process, pid: pid))
            } catch {
                let current = try Property(system, kAudioHardwarePropertyProcessObjectList).array()
                if current.contains(process) { throw error }
            }
        }
        return result
    }
    private func sourceIDs(_ sources: [ProcessStamp]) -> [AudioObjectID: pid_t] {
        sources.reduce(into: [:]) { $0[$1.object] = $1.pid }
    }
    public func signalSourcesMayHaveChanged(for device: OutputDevice) -> Bool {
        // Only an audible, all-ignored mix needs this fallback if HAL misses a source edge.
        guard let signalSourcePIDs, let sources = try? outputProcessStamps(for: device) else { return true }
        return sourceIDs(sources) != signalSourcePIDs
    }
    public func playingProcesses(for device: OutputDevice) throws -> [PlaybackProcess] {
        sourceCheckCount += 1
        let sources = try outputProcessStamps(for: device)
        if signalSourcesWatched { signalSourcePIDs = sourceIDs(sources) }
        return sources.map { Self.playbackProcess(pid: $0.pid) }
    }
    /// Bundle apps resolve through LaunchServices; bundleless players (CLI tools, daemons,
    /// helpers) fall back to their executable path so prompts can name them and ignore by path.
    public static func playbackProcess(pid: pid_t) -> PlaybackProcess {
        if pid > 0, let direct = NSRunningApplication(processIdentifier: pid) {
            let app = outerApplication(for: direct)
            if app === direct, direct.activationPolicy != .regular,
               let path = direct.bundleURL?.path, let owner = enclosingApplicationBundle(forPath: path) {
                return bundleProcess(pid: pid, owner: owner)
            }
            if app.bundleIdentifier != nil || app.bundleURL != nil {
                return PlaybackProcess(pid: pid, bundleIdentifier: app.bundleIdentifier,
                                       bundlePath: app.bundleURL?.standardizedFileURL.path,
                                       name: app.localizedName ?? app.bundleURL?.lastPathComponent)
            }
        }
        guard pid > 0 else { return PlaybackProcess(pid: pid) }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) + 1)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return PlaybackProcess(pid: pid) }
        let path = URL(fileURLWithPath: String(cString: buffer)).standardizedFileURL.path
        guard !path.isEmpty else { return PlaybackProcess(pid: pid) }
        if let owner = enclosingApplicationBundle(forPath: path) {
            return bundleProcess(pid: pid, owner: owner)
        }
        return PlaybackProcess(pid: pid, bundlePath: path, name: URL(fileURLWithPath: path).lastPathComponent)
    }
    private static func outerApplication(for application: NSRunningApplication) -> NSRunningApplication {
        guard application.activationPolicy != .regular,
              let path = application.bundleURL?.standardizedFileURL.path,
              let outerPath = enclosingApplicationBundle(forPath: path)?.bundleURL.standardizedFileURL.path else { return application }
        return NSWorkspace.shared.runningApplications.first {
            $0.activationPolicy == .regular && $0.bundleURL?.standardizedFileURL.path == outerPath
        } ?? application
    }
    public static func enclosingApplicationBundle(forPath path: String) -> Bundle? {
        let parts = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
        guard let index = parts.indices.dropLast().first(where: { parts[$0].hasSuffix(".app") && parts[$0 + 1] == "Contents" }),
              let bundle = Bundle(path: NSString.path(withComponents: Array(parts.prefix(through: index)))),
              bundle.bundleIdentifier != nil else { return nil }
        return bundle
    }
    private static func bundleProcess(pid: pid_t, owner: Bundle) -> PlaybackProcess {
        let name = (owner.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (owner.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? owner.bundleURL.deletingPathExtension().lastPathComponent
        return PlaybackProcess(pid: pid, bundleIdentifier: owner.bundleIdentifier,
                               bundlePath: owner.bundleURL.standardizedFileURL.path, name: name)
    }
    public func volumeSnapshot(for device: OutputDevice) throws -> VolumeSnapshot {
        let controls = try controls(device.id)
        let values = try controls.map { try $0.scalar(Float32(0)) }
        guard !values.isEmpty, values.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
            throw GuardError("设备音量无效")
        }
        return VolumeSnapshot(values: values)
    }
    public func upgradeOutput(for device: OutputDevice) throws -> UpgradeOutput {
        let controls = try controls(device.id)
        let values = try controls.map { try $0.scalar(Float32(0)) }
        guard try self.controls(device.id) == controls else { throw GuardError("设备音量通道已变化") }
        return UpgradeOutput(layout: controls.map(\.element), snapshot: VolumeSnapshot(values: values))
    }
    public func zero(_ expected: OutputDevice) throws -> VolumeSnapshot {
        let (current, controls, snapshot) = try preflight { () -> (OutputDevice, [Property], VolumeSnapshot) in
            guard let current = try currentDevice(), current.id == expected.id,
                  current.selectionID == expected.selectionID, current.volume == expected.volume,
                  current.muted == expected.muted, current.controllable else {
                throw AudioOperationFailure.cancelled("设备或音量已变化，本次归零取消")
            }
            if monitored != nil {
                guard try playback(for: current, signal: tap != nil) == .idle else {
                    throw AudioOperationFailure.cancelled("播放已恢复，本次归零取消")
                }
            }
            let controls = try self.controls(current.id)
            let snapshot = VolumeSnapshot(values: try controls.map { try $0.scalar(Float32(0)) },
                                          controlLayout: controls.map(\.element))
            guard !snapshot.values.isEmpty,
                  snapshot.values.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
                  snapshot.displayVolume == current.volume else {
                throw AudioOperationFailure.cancelled("音量通道已变化，本次归零取消")
            }
            return (current, controls, snapshot)
        }
        do { for control in controls { try control.writeZero() } }
        catch {
            for control in controls { try? control.writeZero() }
            throw error
        }
        guard let verified = try currentDevice(), verified.id == current.id,
              verified.selectionID == current.selectionID, verified.volume == 0,
              verified.muted == current.muted else {
            throw GuardError("归零后复核失败；请检查实际系统音量")
        }
        return snapshot
    }
    public func setOutputVolume(_ expected: OutputDevice, percent: Int) throws -> OutputDevice {
        let routeChanged = GuardError("输出设备或路由已变化，未继续调节音量")
        func matches(_ device: OutputDevice) -> Bool {
            device.id == expected.id && device.selectionID == expected.selectionID && device.controllable
        }
        guard let current = try currentDevice(), matches(current) else { throw routeChanged }
        let controls = try controls(current.id)
        let previous = VolumeSnapshot(values: try controls.map { try $0.scalar(Float32(0)) })
        let target = try previous.adjusting(toPercent: percent)
        guard let ready = try currentDevice(), matches(ready),
              try self.controls(ready.id) == controls else { throw routeChanged }
        guard try controls.map({ try $0.scalar(Float32(0)) }) == previous.values else {
            throw GuardError("系统音量已变化，请重试")
        }
        do {
            for (control, values) in zip(controls, zip(previous.values, target.values)) where values.0 != values.1 {
                try control.write(values.1, operation: "调节音量")
            }
        } catch {
            // A later input or a disconnected route must never trigger an automatic corrective write.
            throw GuardError(error.localizedDescription + "；请检查实际系统音量")
        }
        guard let verified = try currentDevice(), matches(verified) else { throw routeChanged }
        // Some hardware quantizes the requested level; the UI must show the actual readback.
        return verified
    }
    public func restore(_ expectedZero: OutputDevice, snapshot: VolumeSnapshot) throws {
        let (current, controls) = try preflight { () -> (OutputDevice, [Property]) in
            guard !snapshot.values.isEmpty, snapshot.displayVolume > 0,
                  snapshot.values.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }),
                  let current = try currentDevice(), current.id == expectedZero.id,
                  current.selectionID == expectedZero.selectionID, current.volume == 0,
                  current.muted == expectedZero.muted, current.controllable else {
                throw AudioOperationFailure.cancelled("设备或音量已变化，未恢复音量")
            }
            let controls = try self.controls(current.id)
            guard controls.count == snapshot.values.count,
                  snapshot.controlLayout.map({ $0 == controls.map(\.element) }) ?? true else {
                throw AudioOperationFailure.cancelled("设备音量通道已变化，未恢复音量")
            }
            return (current, controls)
        }
        do { for (control, value) in zip(controls, snapshot.values) { try control.write(value, operation: "恢复音量") } }
        catch {
            for control in controls { try? control.writeZero() }
            throw error
        }
        do {
            let restored = try controls.map { try $0.scalar(Float32(0)) }
            guard let verified = try currentDevice(), verified.id == current.id,
                  verified.selectionID == current.selectionID, verified.muted == current.muted,
                  zip(restored, snapshot.values).allSatisfy({ abs($0 - $1) < 0.001 }) else {
                throw GuardError("恢复后复核失败")
            }
        } catch {
            for control in controls { try? control.writeZero() }
            throw GuardError(error.localizedDescription + "；已尝试重新归零")
        }
    }
    private func preflight<T>(_ read: () throws -> T) throws -> T {
        do { return try read() }
        catch let failure as AudioOperationFailure { throw failure }
        catch { throw AudioOperationFailure.preflight(error) }
    }
}
