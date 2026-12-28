import Foundation
import smc_power

struct LimitPreferences {
    let limit: Int
    let gap: Int
    let heatLimit: Int?
    // Privileged cfprefsd can keep an old cross-user snapshot even across
    // helper restarts. Read only the authenticated caller's persisted domain.
    init(uid: uid_t) throws {
        guard uid != 0, let home = getpwuid(uid)?.pointee.pw_dir else { throw FirmwareLimit.Failure.invalid }
        let path = String(cString: home) + "/Library/Preferences/com.srimanachanta.stasis.plist"
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw FirmwareLimit.Failure.invalid }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == uid, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, info.st_size <= 1048576 else { throw FirmwareLimit.Failure.invalid }
        let count = Int(info.st_size)
        var bytes = Data(count: count)
        let n = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress!, count) }
        guard n == count, let prefs = try PropertyListSerialization.propertyList(
            from: bytes, format: nil) as? [String:Any], prefs["manageCharging"] as? Bool == true
        else { throw FirmwareLimit.Failure.invalid }
        limit = prefs["chargeLimit"] as? Int ?? 80
        let sailing = prefs["sailingMode"] as? Bool ?? true
        gap = sailing ? (prefs["sailingModeLimit"] as? Int ?? 5) : 1
        heatLimit = (prefs["enableHeatProtectionMode"] as? Bool ?? true)
            ? (prefs["heatProtectionLimit"] as? Int ?? 40) : nil
    }
}
