import Foundation

public enum AutomaticVolumeAction: Equatable {
    case zero(previousVolume: Float)
    case mute(previousVolume: Float)
    case playbackSilenced(restoreVolume: Float)
    case remindersPaused
}

public struct MenuVolumePresentation {
    public let percent: Int
    public let muted: Bool
    public let automaticTitle: String?
    public let recoveryStatus: String?
    public var number: String { "\(percent)%" }
    public var value: String { muted ? "系统静音 · 设定音量 \(number)" : number }
    public var detail: String {
        recoveryStatus ?? ""
    }
    public var accessibilityValue: String { detail.isEmpty ? value : "\(value)，\(detail)" }

    public static func percent(_ volume: Float) -> Int {
        guard volume.isFinite, volume > 0 else { return 0 }
        return max(1, Int((min(1, volume) * 100).rounded()))
    }

    public init?(device: OutputDevice, action: AutomaticVolumeAction?) {
        guard device.controllable, device.volume.isFinite, (0...1).contains(device.volume) else { return nil }
        percent = Self.percent(device.volume)
        muted = device.muted
        switch action {
        case .zero(let previous) where device.volume == 0 && previous.isFinite && previous > 0 && previous <= 1:
            automaticTitle = "超时自动调零"
            recoveryStatus = "调零前 \(RecoveryPrompt.percentText(previous))，等待恢复"
        case .playbackSilenced(let target) where device.volume == 0 && target.isFinite && target > 0 && target <= 1:
            automaticTitle = nil
            recoveryStatus = "本次保持静音，可恢复至 \(RecoveryPrompt.percentText(target))"
        case .remindersPaused where device.volume == 0:
            automaticTitle = nil
            recoveryStatus = "已保持静音，恢复提醒已暂停"
        case .mute(let previous) where device.muted && previous == device.volume:
            automaticTitle = "超时自动静音"
            recoveryStatus = "卫士超时自动静音 · 静音前 \(Self.percent(previous))%"
        default:
            automaticTitle = nil
            recoveryStatus = nil
        }
    }
}

public enum GuardPresentation {
    public static func headline(_ state: GuardState, now: TimeInterval) -> String {
        switch state {
        case .zero: return "当前音量为 0%"
        case .muted: return "系统已静音"
        case .playing: return "正在播放，保持音量"
        case .waiting(let deadline):
            let remaining = deadline - now
            if remaining >= 60 { return "空闲中，约 \(Int(ceil(remaining / 60))) 分钟后归零" }
            if remaining > 0 { return "空闲中，\(max(1, Int(remaining))) 秒后归零" }
            return "空闲计时已到，等待归零"
        case .paused: return "自动保护已暂停"
        case .sleeping: return "睡眠中，等待唤醒"
        case .retrying: return "正在重新核对"
        case .checkingSignal: return "正在等待音频样本"
        case .unavailable: return "未发现输出设备"
        case .excluded: return "当前设备未加入保护"
        case .unsupported: return "当前设备无法调节音量"
        case .fault: return "保护需要检查"
        }
    }
}
