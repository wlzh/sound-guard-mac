import AppKit
import Darwin
import GuardCore
import GuardPlatform

let upgradeRequest = Notification.Name("uk.869hr.SoundGuard.prepareUpgrade.v1")

struct UpgradeTicket: Codable {
    let token: UUID
    let sourcePID: Int32
    let targetBuild: Int
    let expectedRecoveryID: UUID?
    let boot: String
    let requestedAt: TimeInterval
}

struct UpgradeReceipt: Codable {
    let ticket: UpgradeTicket
    let sourceBuild: Int
    let recovery: UpgradeRecovery?
    let error: String?
}

struct UpgradeFiles {
    static let ticketLifetime: TimeInterval = 12
    private static let limit = 65_536
    let directory: URL

    init(directory: URL = statusDirectory.appendingPathComponent("upgrade-v1")) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_uid == getuid(),
              info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o777 == 0o700 else {
            throw GuardError("升级交接目录不安全")
        }
    }

    static func bootID() throws -> String {
        var length = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &length, nil, 0) == 0, (2...128).contains(length) else {
            throw GuardError("无法验证当前系统启动代际")
        }
        var bytes = [CChar](repeating: 0, count: length)
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &length, nil, 0) == 0 else {
            throw GuardError("无法验证当前系统启动代际")
        }
        let result = String(cString: bytes)
        guard UUID(uuidString: result) != nil else { throw GuardError("无效的系统启动代际") }
        return result
    }

    static var now: TimeInterval {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(mach_continuous_time()) * Double(info.numer) / Double(info.denom) / 1e9
    }

    static func validate(_ ticket: UpgradeTicket, token: UUID) throws {
        let age = now - ticket.requestedAt
        guard ticket.token == token, ticket.boot == (try bootID()),
              age >= 0, age <= ticketLifetime else { throw GuardError("升级交接令牌已过期或无效") }
    }

    private func path(_ token: UUID, receipt: Bool) -> URL {
        directory.appendingPathComponent(token.uuidString + (receipt ? ".receipt" : ".request"))
    }

    private func publish<T: Encodable>(_ object: T, to url: URL) throws {
        let data = try JSONEncoder().encode(object)
        guard data.count <= Self.limit else { throw GuardError("升级交接数据过大") }
        let staging = directory.appendingPathComponent(UUID().uuidString + ".tmp")
        let fd = open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw GuardError("无法创建升级交接文件") }
        defer { close(fd); unlink(staging.path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard link(staging.path, url.path) == 0 else { throw GuardError("无法提交升级交接文件") }
    }

    private func read<T: Decodable>(_ type: T.Type, from url: URL, remove: Bool) throws -> T {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw GuardError("未找到可用的升级交接文件") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o777 == 0o600, (1...Self.limit).contains(Int(info.st_size)) else {
            throw GuardError("升级交接文件不安全")
        }
        // Claim before decoding. Failed or repeated launches cannot replay the payload.
        guard !remove || unlink(url.path) == 0 else { throw GuardError("升级交接已被消费") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try handle.read(upToCount: Self.limit + 1), data.count <= Self.limit else {
            throw GuardError("升级交接数据无效")
        }
        return try JSONDecoder().decode(type, from: data)
    }

    func prepare(_ ticket: UpgradeTicket) throws { try publish(ticket, to: path(ticket.token, receipt: false)) }
    func takeRequest(_ token: UUID) throws -> UpgradeTicket {
        try read(UpgradeTicket.self, from: path(token, receipt: false), remove: true)
    }
    func publish(_ receipt: UpgradeReceipt) throws {
        try publish(receipt, to: path(receipt.ticket.token, receipt: true))
    }
    func receipt(_ token: UUID, remove: Bool) throws -> UpgradeReceipt {
        try read(UpgradeReceipt.self, from: path(token, receipt: true), remove: remove)
    }
    private func marker(_ token: UUID, _ name: String) -> URL {
        directory.appendingPathComponent(token.uuidString + "." + name)
    }
    func mark(_ token: UUID, _ name: String, _ value: Bool = true) throws {
        try publish(value, to: marker(token, name))
    }
    func takeMark(_ token: UUID, _ name: String) -> Bool? {
        try? read(Bool.self, from: marker(token, name), remove: true)
    }
    func removeExpired() {
        // Sweep only our own protocol filenames, never preferences or other caches.
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for file in files where ["tmp", "request", "receipt", "receiver", "witness"].contains(file.pathExtension) &&
            UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil {
            if let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               Date().timeIntervalSince(modified) > Self.ticketLifetime * 2 {
                _ = unlink(file.path)
            }
        }
    }
}

func prepareUpgrade(arguments: [String]) throws {
    guard arguments.count == 6, let token = UUID(uuidString: arguments[2]),
          let pid = Int32(arguments[3]), pid > 0,
          let build = Int(arguments[4]), build > (Int(AppVersion.build) ?? Int.max),
          arguments[5] == "none" || UUID(uuidString: arguments[5]) != nil else {
        throw GuardError("用法：--prepare-upgrade TOKEN SOURCE_PID TARGET_BUILD RECOVERY_ID|none")
    }
    let files = try UpgradeFiles()
    files.removeExpired()
    let ticket = UpgradeTicket(token: token, sourcePID: pid, targetBuild: build,
        expectedRecoveryID: UUID(uuidString: arguments[5]), boot: try UpgradeFiles.bootID(), requestedAt: UpgradeFiles.now)
    let witness = SystemAudio()
    defer { witness.stop() }
    let expectedOutput = ticket.expectedRecoveryID == nil ? nil : try witness.startUpgradeWatch()
    try files.prepare(ticket)
    DistributedNotificationCenter.default().postNotificationName(upgradeRequest, object: token.uuidString,
        userInfo: nil, deliverImmediately: true)
    while UpgradeFiles.now - ticket.requestedAt < UpgradeFiles.ticketLifetime {
        if let receipt = try? files.receipt(token, remove: false) {
            if let error = receipt.error { throw GuardError(error) }
            if kill(pid, 0) != 0 && errno == ESRCH {
                guard UpgradeFiles.now - ticket.requestedAt < UpgradeFiles.ticketLifetime - 2 else {
                    throw GuardError("旧实例退出过慢，升级交接已超时")
                }
                print(receipt.recovery == nil ? "UPGRADE_READY=NO_EXPLICIT_RECORD" : "UPGRADE_READY=EXPLICIT_RECORD")
                fflush(stdout)
                if let expectedOutput {
                    while UpgradeFiles.now - ticket.requestedAt < UpgradeFiles.ticketLifetime {
                        if files.takeMark(token, "receiver") == true {
                            let unchanged = !witness.upgradeOutputChanged && (try? witness.currentDevice()) == expectedOutput
                            try files.mark(token, "witness", unchanged)
                            if !unchanged { throw GuardError("升级过程中输出发生变化，拒绝接续恢复") }
                            return
                        }
                        _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.025))
                    }
                    throw GuardError("升级目标未及时验证输出")
                }
                return
            }
        }
        _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.025))
    }
    throw GuardError("旧版本未确认升级交接；不要强制退出")
}

func witnessUpgrade(_ ticket: UpgradeTicket, files: UpgradeFiles) throws {
    let watcher = SystemAudio()
    defer { watcher.stop() }
    let initial = try watcher.startUpgradeWatch()
    try files.mark(ticket.token, "receiver")
    while UpgradeFiles.now - ticket.requestedAt < UpgradeFiles.ticketLifetime {
        if let permitted = files.takeMark(ticket.token, "witness") {
            guard permitted, !watcher.upgradeOutputChanged, try watcher.currentDevice() == initial else {
                throw GuardError("升级过程中输出无法验证")
            }
            return
        }
        _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.025))
    }
    throw GuardError("升级连续性见证超时")
}
