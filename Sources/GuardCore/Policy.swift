import Foundation

public enum AppVersion {
    public static let current = "0.4.18"
    public static let build = "34"
}

public struct Preferences: Codable, Equatable {
    public var enabled = true
    public var minutes = 5
    public var detectSilentStream = false
    public var protectBuiltIn = true
    public var selectedDevices: [String: String] = [:]
    public var recoveryPromptEnabled = false
    public var recoveryPromptSeconds = 60
    public var recoveryPlaybackConfirmationMilliseconds = 2_000
    public var ignoredRecoveryApps: [IgnoredRecoveryApp] = []
    /// Suggested restore level for zero-watch prompts whose original volume was never observed.
    public static let implicitWatchRestoreVolume: Float = 0.25
    public init() {}
    public var ignoredRecoveryAppIdentities: Set<String> {
        Set(ignoredRecoveryApps.flatMap { $0.identities })
    }
    public func isIgnoredRecoveryApp(_ process: PlaybackProcess) -> Bool {
        guard !process.identities.isEmpty else { return false }
        return ignoredRecoveryApps.contains { $0.matches(process) }
    }
    public func recoveryPromptProcesses(from processes: [PlaybackProcess]) -> [PlaybackProcess]? {
        guard !processes.isEmpty else { return [] }
        let ignoredOnly = processes.allSatisfy { isIgnoredRecoveryApp($0) }
        return ignoredOnly ? nil : processes.filter { !isIgnoredRecoveryApp($0) }
    }
    public var timeout: TimeInterval { Double((1...120).contains(minutes) ? minutes : 5) * 60 }
    public var recoveryPromptTimeout: TimeInterval { Double((5...600).contains(recoveryPromptSeconds) ? recoveryPromptSeconds : 60) }
    public var recoveryPlaybackConfirmation: TimeInterval {
        Double((500...30_000).contains(recoveryPlaybackConfirmationMilliseconds) ? recoveryPlaybackConfirmationMilliseconds : 2_000) / 1_000
    }
    public func includes(_ device: OutputDevice) -> Bool {
        device.builtInSpeaker ? protectBuiltIn : selectedDevices[device.selectionID] != nil
    }
    public static func decode(_ data: Data?) -> Preferences {
        guard let data, var value = try? JSONDecoder().decode(Self.self, from: data) else { return .init() }
        if !(1...120).contains(value.minutes) { value.minutes = 5 }
        if !(5...600).contains(value.recoveryPromptSeconds) { value.recoveryPromptSeconds = 60 }
        if !(500...30_000).contains(value.recoveryPlaybackConfirmationMilliseconds) {
            value.recoveryPlaybackConfirmationMilliseconds = 2_000
        }
        var uniqueApps: [IgnoredRecoveryApp] = []
        var identities = Set<String>()
        for app in value.ignoredRecoveryApps where !app.name.isEmpty {
            guard let identity = app.identity, identities.insert(identity).inserted else { continue }
            uniqueApps.append(app)
        }
        value.ignoredRecoveryApps = uniqueApps
        return value
    }
    private enum CodingKeys: String, CodingKey {
        case enabled, minutes, detectSilentStream, protectBuiltIn, selectedDevices
        case recoveryPromptEnabled, recoveryPromptSeconds, recoveryPlaybackConfirmationMilliseconds
        case ignoredRecoveryApps
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        minutes = try values.decodeIfPresent(Int.self, forKey: .minutes) ?? 5
        detectSilentStream = try values.decodeIfPresent(Bool.self, forKey: .detectSilentStream) ?? false
        protectBuiltIn = try values.decodeIfPresent(Bool.self, forKey: .protectBuiltIn) ?? true
        selectedDevices = try values.decodeIfPresent([String: String].self, forKey: .selectedDevices) ?? [:]
        recoveryPromptEnabled = try values.decodeIfPresent(Bool.self, forKey: .recoveryPromptEnabled) ?? false
        recoveryPromptSeconds = try values.decodeIfPresent(Int.self, forKey: .recoveryPromptSeconds) ?? 60
        recoveryPlaybackConfirmationMilliseconds = try values.decodeIfPresent(
            Int.self, forKey: .recoveryPlaybackConfirmationMilliseconds) ?? 2_000
        ignoredRecoveryApps = try values.decodeIfPresent([IgnoredRecoveryApp].self, forKey: .ignoredRecoveryApps) ?? []
    }
}

public struct IgnoredRecoveryApp: Codable, Equatable, Hashable {
    public let bundleIdentifier: String?
    public let bundlePath: String?
    public let name: String
    public init(bundleIdentifier: String? = nil, bundlePath: String? = nil, name: String) {
        self.bundleIdentifier = bundleIdentifier?.isEmpty == true ? nil : bundleIdentifier
        if let bundlePath, !bundlePath.isEmpty {
            self.bundlePath = URL(fileURLWithPath: bundlePath).standardizedFileURL.path
        } else {
            self.bundlePath = nil
        }
        self.name = name
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(bundleIdentifier: try values.decodeIfPresent(String.self, forKey: .bundleIdentifier),
                  bundlePath: try values.decodeIfPresent(String.self, forKey: .bundlePath),
                  name: try values.decodeIfPresent(String.self, forKey: .name) ?? "")
    }
    private enum CodingKeys: String, CodingKey { case bundleIdentifier, bundlePath, name }
    public var identities: [String] {
        [bundleIdentifier.map { "bundle:\($0)" }, bundlePath.map { "path:\($0)" }].compactMap { $0 }
    }
    public var identity: String? { identities.first }
    public func matches(_ process: PlaybackProcess) -> Bool {
        if let bundleIdentifier, let processIdentifier = process.bundleIdentifier {
            if bundleIdentifier == processIdentifier { return true }
        }
        guard let bundlePath, let processPath = process.bundlePath else { return false }
        let candidate = URL(fileURLWithPath: processPath).standardizedFileURL.path
        if bundlePath == candidate { return true }
        return bundlePath.hasSuffix(".app") && candidate.hasPrefix(bundlePath + "/Contents/") && candidate.hasSuffix(".app")
    }
}

public struct OutputDevice: Equatable {
    public let id: UInt32
    public let uid: String
    public let name: String
    public let route: String
    public let builtInSpeaker: Bool
    public let volume: Float
    public let muted: Bool
    public let controllable: Bool
    public var selectionID: String { uid + "|" + route }
    public init(id: UInt32, uid: String, name: String, route: String = "default", builtInSpeaker: Bool,
                volume: Float, muted: Bool = false, controllable: Bool = true) {
        self.id = id; self.uid = uid; self.name = name; self.route = route
        self.builtInSpeaker = builtInSpeaker; self.volume = volume
        self.muted = muted; self.controllable = controllable
    }
}

public enum Playback: Equatable { case idle, playing, starting, unknown }
public struct PlaybackProcess: Equatable {
    public let pid: Int32
    public let bundleIdentifier: String?
    public let bundlePath: String?
    public let name: String?
    public init(pid: Int32, bundleIdentifier: String? = nil, bundlePath: String? = nil, name: String? = nil) {
        self.pid = pid; self.bundleIdentifier = bundleIdentifier; self.bundlePath = bundlePath; self.name = name
    }
    public var identities: [String] {
        [bundleIdentifier.map { "bundle:\($0)" }, bundlePath.map { "path:\($0)" }].compactMap { $0 }
    }
    public var applicationIdentity: String? { identities.first }
}
public struct VolumeSnapshot: Equatable {
    public let values: [Float]
    public let controlLayout: [UInt32]?
    public var displayVolume: Float { values.max() ?? 0 }
    public init(values: [Float], controlLayout: [UInt32]? = nil) {
        self.values = values; self.controlLayout = controlLayout
    }
    public func restoring(toPercent percent: Int?) throws -> VolumeSnapshot {
        guard !values.isEmpty, values.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
              displayVolume > 0 else { throw GuardError("原音量记录无效") }
        guard let percent else { return self }
        guard (1...100).contains(percent) else { throw GuardError("恢复音量必须为 1–100%") }
        return VolumeSnapshot(values: try adjusting(toPercent: percent).values, controlLayout: controlLayout)
    }
    public func adjusting(toPercent percent: Int) throws -> VolumeSnapshot {
        guard (0...100).contains(percent),
              !values.isEmpty, values.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
            throw GuardError("音量目标或通道无效")
        }
        let target = Float(percent) / 100
        let peak = displayVolume
        return VolumeSnapshot(values: values.map { peak > 0 ? ($0 / peak) * target : target })
    }
}
public struct RecoveryPrompt: Equatable {
    public let id: UUID
    public let deviceName: String
    public let volume: Float
    public let processes: [PlaybackProcess]
    public let timeout: TimeInterval
    public let currentVolume: Float
    public let manual: Bool
    /// False when the suggested volume is a default rather than a verified pre-zero level.
    public let originalVolumeKnown: Bool
    public init(id: UUID, deviceName: String, volume: Float, processes: [PlaybackProcess], timeout: TimeInterval,
                originalVolumeKnown: Bool = true, currentVolume: Float = 0, manual: Bool = false) {
        self.id = id; self.deviceName = deviceName; self.volume = volume
        self.processes = processes; self.timeout = timeout; self.originalVolumeKnown = originalVolumeKnown
        self.currentVolume = currentVolume; self.manual = manual
    }
    public static func percentText(_ volume: Float) -> String {
        guard volume.isFinite, (0...1).contains(volume) else { return "未知" }
        return volume > 0 && volume < 0.01 ? "<1%" : "\(Int((volume * 100).rounded()))%"
    }
}
public enum GuardState: Equatable {
    case paused, sleeping, retrying, checkingSignal, unavailable, excluded, unsupported, zero, muted, playing, waiting(TimeInterval), fault(String)
}

/// Pure policy. Time is monotonic, and every invalidation discards the previous deadline.
public struct IdlePolicy {
    public private(set) var state: GuardState = .unavailable
    public private(set) var deadline: TimeInterval?
    private var identity: String?
    private var volume: Float?
    public init() {}
    public mutating func reset() { deadline = nil; identity = nil; volume = nil }
    public mutating func evaluate(device: OutputDevice?, playback: Playback, preferences: Preferences,
                                  sleeping: Bool, now: TimeInterval) -> Bool {
        guard preferences.enabled else { return stop(.paused) }
        guard !sleeping else { return stop(.sleeping) }
        guard let device else { return stop(.unavailable) }
        guard preferences.includes(device) else { return stop(.excluded) }
        guard device.controllable else { return stop(.unsupported) }
        guard device.volume.isFinite, (0...1).contains(device.volume) else { return stop(.fault("音量读数无效")) }
        guard device.volume > 0 else { return stop(.zero) }
        guard !device.muted else { return stop(.muted) }
        guard playback != .unknown else { return stop(.fault("播放状态未知")) }
        guard playback != .starting else { return stop(.checkingSignal) }
        let key = "\(device.id)|\(device.selectionID)"
        if identity != key || volume != device.volume { deadline = nil }
        identity = key; volume = device.volume
        guard playback == .idle else { deadline = nil; state = .playing; return false }
        if deadline == nil { deadline = now + preferences.timeout }
        state = .waiting(deadline!)
        return now >= deadline!
    }
    @discardableResult private mutating func stop(_ next: GuardState) -> Bool {
        reset(); state = next; return false
    }
}
