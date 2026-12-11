import Testing
@testable import Loki

@MainActor struct FanAvailabilityTests {
    private func sample(_ fans: [FanTelemetry]) -> ThermalTelemetry {
        ThermalTelemetry(level: .cool, thermalState: .nominal, socTemperatureCelsius: 55,
                         fanRPMs: fans.map(\.currentRPM), fans: fans)
    }

    private func fan(_ id: Int, low: Int? = 1350, high: Int? = 5349) -> FanTelemetry {
        FanTelemetry(id: id, currentRPM: 0, minRPM: low, maxRPM: high)
    }

    @Test func onlyOfferControlForBothExpectedFansWithUsableLimits() {
        #expect(fanControlUnavailable(sample([fan(1), fan(0)]), supported: true) == nil)
        for incomplete in [[], [fan(0)], [fan(1), fan(1)], [fan(0), fan(2)], [fan(0), fan(1), fan(2)],
                           [fan(0, low: nil), fan(1)], [fan(0), fan(1, high: nil)], [fan(0, low: 0), fan(1)],
                           [fan(0), fan(1, high: 1350)], [fan(0), fan(1, high: 1000)]] {
            #expect(fanControlUnavailable(sample(incomplete), supported: true) != nil)
        }
    }

    @Test func unsupportedAndLoadingMacsCanStillShowTheThermalPanel() {
        #expect(fanControlUnavailable(sample([fan(0), fan(1)]), supported: false) != nil)
        #expect(fanControlUnavailable(nil, supported: true) != nil)
    }
}
