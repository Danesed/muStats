import Testing
import Foundation
@testable import MuStatsKit
@testable import MuStatsUI

@Suite("Battery consumption out and adapter input in")
struct PowerFlowTests {

    @Test("telemetry milliwatts parse into watts and reject out-of-range values")
    func telemetryParsing() {
        #expect(PowerCollector.telemetryWatts(["SystemPowerIn": NSNumber(value: 62_753)], key: "SystemPowerIn") == 62.753)
        #expect(PowerCollector.telemetryWatts(["SystemLoad": NSNumber(value: 0)], key: "SystemLoad") == 0)
        #expect(PowerCollector.telemetryWatts(["SystemLoad": NSNumber(value: -500)], key: "SystemLoad") == nil)
        #expect(PowerCollector.telemetryWatts(["SystemLoad": NSNumber(value: 999_999)], key: "SystemLoad") == nil)
        #expect(PowerCollector.telemetryWatts(nil, key: "SystemLoad") == nil)
    }

    @Test("plugged in separates adapter input from system consumption; on battery uses pack draw")
    func powerResolution() {
        let onAC = PowerCollector.resolvePower(
            isPluggedIn: true,
            batteryWatts: 48.0,
            telemetryPowerIn: 62.8,
            telemetrySystemLoad: 14.8
        )
        #expect(onAC.inputWatts == 62.8)
        #expect(onAC.systemWatts == 14.8)

        let onBattery = PowerCollector.resolvePower(
            isPluggedIn: false,
            batteryWatts: -11.7,
            telemetryPowerIn: 0,
            telemetrySystemLoad: 14.0
        )
        #expect(onBattery.inputWatts == nil)
        #expect(onBattery.systemWatts == 11.7)

        let noTelemetryOnAC = PowerCollector.resolvePower(
            isPluggedIn: true,
            batteryWatts: 23.4,
            telemetryPowerIn: nil,
            telemetrySystemLoad: nil
        )
        #expect(noTelemetryOnAC.inputWatts == nil)
        #expect(noTelemetryOnAC.systemWatts == nil)
    }

    @MainActor
    @Test("battery row caption shows consumption out, falling back cleanly without telemetry")
    func batteryRowCaption() {
        let f = MetricFormatter()
        let charging = SnapshotFixtures.power(percent: 34, charging: true)
        #expect(PanelSummary.batteryCaption(for: charging, formatter: f)
                == String(localized: "\(f.watts(12.8)) out"))

        let onBattery = SnapshotFixtures.power(percent: 76, charging: false)
        #expect(PanelSummary.batteryCaption(for: onBattery, formatter: f)
                == String(localized: "\(f.watts(11.7)) out"))

        let charged = SnapshotFixtures.charged.power.value!
        #expect(PanelSummary.batteryCaption(for: charged, formatter: f)
                == String(localized: "\(f.watts(12.4)) out"))

        var noTelemetry = PowerSnapshot(hasBattery: true, percentage: 80, isCharging: false,
                                        isPluggedIn: true, batteryWatts: 0,
                                        isOptimizedChargingPaused: true)
        #expect(PanelSummary.batteryCaption(for: noTelemetry, formatter: f) == String(localized: "on hold"))
        noTelemetry.isOptimizedChargingPaused = false
        noTelemetry.batteryWatts = 20.5
        #expect(PanelSummary.batteryCaption(for: noTelemetry, formatter: f) == f.watts(20.5))
    }

    @MainActor
    @Test("charging outlook shows live input watts beside the state")
    func outlookTrailing() {
        let f = MetricFormatter()
        let charging = SnapshotFixtures.power(percent: 34, charging: true)
        let in36 = String(localized: "\(f.watts(36.2)) in")
        #expect(PanelBatteryOutlook.trailing(outlook: "Full in 47m", state: "Charging",
                                             power: charging, formatter: f)
                == "Charging · \(in36)")

        #expect(PanelBatteryOutlook.trailing(outlook: "Charging", state: "Charging",
                                             power: charging, formatter: f)
                == in36)

        let charged = SnapshotFixtures.charged.power.value!
        let in12 = String(localized: "\(f.watts(12.4)) in")
        #expect(PanelBatteryOutlook.trailing(outlook: "Charged", state: "Charged",
                                             power: charged, formatter: f)
                == in12)

        let onBattery = SnapshotFixtures.power(percent: 76, charging: false)
        #expect(PanelBatteryOutlook.trailing(outlook: "5:57 left", state: "On battery",
                                             power: onBattery, formatter: f)
                == "On battery")

        let noTelemetry = PowerSnapshot(hasBattery: true, percentage: 50,
                                        isCharging: true, isPluggedIn: true)
        #expect(PanelBatteryOutlook.trailing(outlook: "Full in 1:00", state: "Charging",
                                             power: noTelemetry, formatter: f)
                == "Charging")
    }
}
