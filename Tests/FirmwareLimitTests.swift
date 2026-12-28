// Run with the command in README.md. No hardware access is needed.
import Foundation

final class Fake: FirmwareIO {
    var hi: UInt32 = 0, lo: UInt32 = 0, flag: UInt8 = 0
    var mutations = 0
    var breakNextLower = false
    func read() throws -> FirmwareLimit { .init(upper: hi, lower: lo, mode: flag) }
    func mode(_ value: UInt8) throws { flag = value; mutations += 1 }
    func upper(_ value: UInt32) throws { hi = value; mutations += 1 }
    func lower(_ value: UInt32) throws {
        if breakNextLower { breakNextLower = false; throw FirmwareLimit.Failure.verify }
        lo = value; mutations += 1
    }
}

@main struct Tests {
    static func main() throws {
        let io = Fake(), ctl = FirmwareController(io: io)
        let pair = try FirmwareLimit.request(enabled: false, limit: 90, gap: 5, percent: 95)
        precondition(pair.upper == 90 && pair.lower == 85 && pair.mode == 2)
        try ctl.apply(pair)
        let full = try FirmwareLimit.request(enabled: false, limit: 100, gap: 5, percent: 95)
        precondition(full == .off)
        let hot = try FirmwareLimit.request(enabled: false, limit: 100, gap: 5, percent: 95, heatPause: true)
        precondition(hot.mode == 2 && hot.upper < 95)
        try ctl.apply(full)
        precondition(io.flag == 0 && io.hi == 0 && io.lo == 0)
        try ctl.apply(pair)
        print("PASS: 90 -> 100 at 95%, heat protection and back to 90")
        let count = io.mutations
        try ctl.apply(pair)
        precondition(io.mutations == count)
        let other = try FirmwareLimit.request(enabled: false, limit: 85, gap: 3, percent: 90)
        io.breakNextLower = true
        do { try ctl.apply(other); fatalError() } catch FirmwareLimit.Failure.verify {}
        precondition(io.hi == 90 && io.lo == 85 && io.flag == 2)
        try ctl.apply(other)
        precondition(io.hi == 85 && io.lo == 82 && io.flag == 2)
        try ctl.apply(.off)
        precondition(io.flag == 0 && io.hi == 0 && io.lo == 0)
        io.hi = 90
        io.lo = 85
        io.flag = 2
        let fresh = FirmwareController(io: io)
        do { try fresh.apply(.off); fatalError() } catch FirmwareLimit.Failure.conflict {}
        precondition(io.hi == 90 && io.lo == 85 && io.flag == 2)
        io.flag = 7
        do { try ctl.apply(pair); fatalError() } catch FirmwareLimit.Failure.conflict {}
        precondition(io.flag == 7)
        do { _ = try FirmwareLimit.request(enabled:false,limit:101,gap:5,percent:95); fatalError() }
        catch FirmwareLimit.Failure.invalid {}
        for limit in stride(from: 50, through: 100, by: 5) {
            for gap in 1...20 {
                let release = try FirmwareLimit.request(enabled: true, limit: limit, gap: gap, percent: 95)
                precondition(release == .off)
                let stop = try FirmwareLimit.request(enabled: false, limit: limit, gap: gap, percent: 100)
                if limit == 100 { precondition(stop == .off) } else {
                    precondition(stop.upper == limit && stop.lower == limit - gap && stop.mode == 2)
                }
            }
        }
        print("PASS: pair, idempotence, verified rollback, change, reset, ownership, bounds")
    }
}
