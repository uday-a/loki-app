import Foundation
import Testing
@testable import Loki

struct PowerHealthReportTests {
    @Test(arguments: ["", "null", "[]", "{}", #"{"SPPowerDataType": []}"#,
                      #"{"SPPowerDataType":[{"sppower_battery_health_info":false}]}"#])
    func absentBatteryAndUnreadableReportsLeaveHealthUnknown(report: String) {
        let health = PowerHealthReport.parse(Data(report.utf8))
        #expect(health.maximumPercent == nil)
        #expect(health.condition == nil)
    }

    @Test(arguments: [("0%", 0), (" 87% ", 87), ("100%", 100), ("-1%", nil), ("101%", nil), ("Unknown", nil)])
    func partialReportsKeepConditionEvenWhenCapacityIsUnavailable(capacity: String, expected: Int?) throws {
        let items = [[:], ["sppower_battery_health_info": ["sppower_battery_health": "Service Recommended",
                                                            "sppower_battery_health_maximum_capacity": capacity]]]
        let data = try JSONSerialization.data(withJSONObject: ["SPPowerDataType": items])
        let health = PowerHealthReport.parse(data)
        #expect(health.condition == "Service Recommended")
        #expect(health.maximumPercent == expected)
    }
}
