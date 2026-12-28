import Foundation

// An inactive controller has all three values zero. Active thresholds are
// little-endian percentages. Never adopt arbitrary settings from another tool.
public struct FirmwareLimit: Equatable, Sendable {
    public let upper: UInt32
    public let lower: UInt32
    public let mode: UInt8
    public static let off = FirmwareLimit(upper: 0, lower: 0, mode: 0)

    public static func request(enabled: Bool, limit: Int, gap: Int, percent: Int, heatPause: Bool = false) throws -> Self {
        guard (50...100).contains(limit), (1...50).contains(gap),
              (1...100).contains(percent) else { throw Failure.invalid }
        // The 0.3.1 client sends a boolean, including for Charge to Full.
        // Allow charging on demand, then enforce the pair at the stop event.
        if !heatPause && (enabled || limit == 100) { return .off }
        if heatPause {
            let ceiling = max(2, min(limit, percent - 2))
            return Self(upper: UInt32(ceiling), lower: UInt32(max(0, ceiling - gap)), mode: 2)
        }
        // A pause below the limit can be heat protection or sailing mode.
        let ceiling = percent >= limit - gap ? limit : max(2, percent)
        return Self(upper: UInt32(ceiling), lower: UInt32(max(0, ceiling - gap)), mode: 2)
    }
    public enum Failure: String, LocalizedError {
        case invalid = "Invalid battery percentage or limits"
        case conflict = "Firmware limits changed outside Stasis"
        case verify = "Firmware limit readback mismatch"
        case rollback = "Firmware limit recovery failed; check charging state"
        public var errorDescription: String? { rawValue }
    }
}

public protocol FirmwareIO {
    func read() throws -> FirmwareLimit
    func mode(_ value: UInt8) throws
    func upper(_ value: UInt32) throws
    func lower(_ value: UInt32) throws
}

public final class FirmwareController {
    private let io: FirmwareIO
    private var owned: FirmwareLimit?
    private let lock = NSLock()
    public init(io: FirmwareIO) { self.io = io }

    private func program(_ target: FirmwareLimit) throws {
        try io.mode(0)
        guard try io.read().mode == 0 else { throw FirmwareLimit.Failure.verify }
        try io.upper(target.upper)
        try io.lower(target.lower)
        let staged = try io.read()
        guard staged.mode == 0, staged.upper == target.upper, staged.lower == target.lower else {
            throw FirmwareLimit.Failure.verify
        }
        if target.mode != 0 { try io.mode(target.mode) }
        guard try io.read() == target else { throw FirmwareLimit.Failure.verify }
    }

    public func apply(_ target: FirmwareLimit) throws {
        lock.lock()
        defer { lock.unlock() }
        let before = try io.read()
        // Never clear a foreign pair, even if it matches a common preset.
        guard before == .off || before == owned || before == target else {
            throw FirmwareLimit.Failure.conflict
        }
        if before != target {
            do { try program(target) } catch {
                do { try program(before) } catch { throw FirmwareLimit.Failure.rollback }
                throw error
            }
        }
        owned = target
    }
}
