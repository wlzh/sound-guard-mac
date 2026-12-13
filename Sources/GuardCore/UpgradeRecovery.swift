import Foundation
import CryptoKit

/// A short-lived upgrade payload, not a general restart or crash-recovery record.
public struct UpgradeRecovery: Codable {
    let deviceID: UInt32
    let uid: String
    let route: String
    let muted: Bool
    let layout: [UInt32]
    let originalBits: [UInt32]
    let preferencesDigest: Data
    let playbackWasActive: Bool
    let playbackWasIgnoredOnly: Bool
    // Optional so build 32 receipts remain readable.
    var roundSilenced: Bool? = nil
    var playbackSilenced: Bool? = nil

    var snapshot: VolumeSnapshot { VolumeSnapshot(values: originalBits.map(Float.init(bitPattern:)), controlLayout: layout) }

    static func digest(_ preferences: Preferences) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return Data(SHA256.hash(data: try encoder.encode(preferences)))
    }

    func matches(_ device: OutputDevice, _ output: UpgradeOutput, preferences: Preferences) -> Bool {
        preferencesDigest == (try? Self.digest(preferences)) && preferences.enabled && preferences.recoveryPromptEnabled &&
            preferences.includes(device) && device.controllable &&
            deviceID == device.id && uid == device.uid && route == device.route &&
            muted == device.muted && !muted && device.volume == 0 &&
            !layout.isEmpty && layout == output.layout && originalBits.count == layout.count &&
            output.snapshot.values.count == layout.count && output.snapshot.values.allSatisfy { $0 == 0 } &&
            (try? snapshot.restoring(toPercent: nil)) != nil
    }
}

public struct UpgradeOutput {
    let layout: [UInt32]
    let snapshot: VolumeSnapshot
    public init(layout: [UInt32], snapshot: VolumeSnapshot) {
        self.layout = layout
        self.snapshot = snapshot
    }
}
