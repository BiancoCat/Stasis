import Foundation
import IOKit
import os.log
import smc_power
import smc_types

private enum Constants {
    static let subsystem = "com.srimanachanta.stasis.charging-helper"
}

final class ChargingHelper: NSObject, ChargingHelperProtocol {
    private let firmwareQueue = DispatchQueue(label: "stasis.firmware")
    private var refresh: DispatchWorkItem?
    private let firmware: FirmwareController?
    private let battery: SMCBattery
    private let adapter: SMCAdapter
    private let logger = Logger(
        subsystem: Constants.subsystem,
        category: "ChargingHelper"
    )

    init(battery: SMCBattery, adapter: SMCAdapter) {
        firmware = battery.supportsFirmwareLimits ? FirmwareController(io: SMCFirmwareIO()) : nil
        self.battery = battery
        self.adapter = adapter
        super.init()
        logger.info(
            "Initialized (firmware=\(self.firmware != nil), legacy=\(battery.capabilities.inhibitChargeControl), discharge=\(battery.capabilities.forceDischargeControl), magSafe=\(adapter.capabilities.magSafeControl))"
        )
    }

    func manageBatteryCharging(enabled: Bool, reply: @escaping @Sendable (Bool, String?) -> Void) {
        do {
            if let firmware {
                guard let uid = NSXPCConnection.current()?.effectiveUserIdentifier, uid != 0 else {
                    throw FirmwareLimit.Failure.invalid
                }
                try firmwareQueue.sync {
                    refresh?.cancel()
                    refresh = nil
                    if !enabled {
                        // The UI can send a command before cfprefsd has flushed the slider.
                        let item = DispatchWorkItem { [weak self] in
                            do { try self?.update(firmware, enabled: false, uid: uid) }
                            catch { self?.logger.error("Delayed limit refresh failed: \(error.localizedDescription, privacy: .public)") }
                        }
                        refresh = item
                        firmwareQueue.asyncAfter(deadline: .now() + 2, execute: item)
                    }
                    try update(firmware, enabled: enabled, uid: uid)
                }
                reply(true, nil)
                return
            }
            guard battery.capabilities.inhibitChargeControl else {
                reply(false, "Charging control is not supported on this device")
                return
            }
            let currentlyInhibited = try battery.getChargingInhibited()
            if currentlyInhibited != !enabled {
                try battery.setChargingInhibited(!enabled)
                logger.debug("SMC set charging inhibited to: \(!enabled)")
            }
            reply(true, nil)
        } catch {
            logger.error("manageBatteryCharging failed: \(error.localizedDescription)")
            reply(false, error.localizedDescription)
        }
    }

    private func update(_ firmware: FirmwareController, enabled: Bool, uid: uid_t) throws {
        let target: FirmwareLimit = enabled ? .off : try pauseTarget(uid: uid)
        try firmware.apply(target)
        logger.info("Firmware verified upper=\(target.upper, privacy: .public) lower=\(target.lower, privacy: .public) mode=\(target.mode, privacy: .public)")
    }

    private func pauseTarget(uid: uid_t) throws -> FirmwareLimit {
        let prefs = try LimitPreferences(uid: uid)
        let service = IOServiceGetMatchingService(0, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { throw FirmwareLimit.Failure.invalid }
        defer { IOObjectRelease(service) }
        guard let percent = IORegistryEntryCreateCFProperty(service, "CurrentCapacity" as CFString,
              kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int else { throw FirmwareLimit.Failure.invalid }
        var hot = false
        if let threshold = prefs.heatLimit {
            let t = try SMCBattery.getTemperature()
            guard t.isFinite, (0...100).contains(t) else { throw FirmwareLimit.Failure.invalid }
            hot = t > Double(threshold)
        }
        return try .request(enabled: false, limit: prefs.limit, gap: prefs.gap, percent: percent, heatPause: hot)
    }

    func manageExternalPower(enabled: Bool, reply: @escaping @Sendable (Bool, String?) -> Void) {
        do {
            guard battery.capabilities.forceDischargeControl else {
                reply(false, "Adapter control is not supported on this device")
                return
            }
            let currentlyDischarging = try battery.getForceDischarging()
            if currentlyDischarging != !enabled {
                try battery.setForceDischarging(!enabled)
                logger.debug("SMC set force discharging to: \(!enabled)")
            }
            reply(true, nil)
        } catch {
            logger.error("manageExternalPower failed: \(error.localizedDescription)")
            reply(false, error.localizedDescription)
        }
    }

    func manageMagsafeLED(target: UInt8, reply: @escaping @Sendable (Bool, String?) -> Void) {
        do {
            guard adapter.capabilities.magSafeControl else {
                reply(false, "MagSafe LED control is not supported on this device")
                return
            }
            guard let ledState = MagSafeLEDState(rawValue: target) else {
                reply(false, "Invalid MagSafe LED state: \(target)")
                return
            }
            let currentState = try adapter.getMagSafeLEDState()
            if currentState != ledState {
                try adapter.setMagSafeLEDState(ledState)
                logger.debug("SMC MagSafe LED set to: \(ledState.rawValue)")
            }
            reply(true, nil)
        } catch {
            logger.error("manageMagsafeLED failed: \(error.localizedDescription)")
            reply(false, error.localizedDescription)
        }
    }

    func setEnergyMode(mode: Int, powerSource: String, reply: @escaping @Sendable (Bool, String?) -> Void) {
        do {
            guard let energyMode = EnergyMode(rawValue: mode) else {
                reply(false, "Invalid energy mode: \(mode)")
                return
            }
            try EnergyModePreferences.setMode(energyMode, for: powerSource)
            logger.debug("Energy mode for \(powerSource) set to: \(mode)")
            reply(true, nil)
        } catch {
            logger.error("setEnergyMode failed: \(error.localizedDescription)")
            reply(false, error.localizedDescription)
        }
    }

    func resetToDefaults() {
        do { try firmwareQueue.sync { refresh?.cancel(); try firmware?.apply(.off) } } catch {
            logger.error("Unable to restore firmware state: \(error.localizedDescription, privacy: .public)")
        }
        do {
            if battery.capabilities.inhibitChargeControl {
                try battery.setChargingInhibited(false)
            }
            if battery.capabilities.forceDischargeControl {
                try battery.setForceDischarging(false)
            }
            if adapter.capabilities.magSafeControl {
                try adapter.setMagSafeLEDState(.reset)
            }
            logger.info("SMC keys reset to defaults")
        } catch {
            logger.error("resetToDefaults failed: \(error.localizedDescription)")
        }
    }
}
