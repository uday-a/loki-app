import Foundation
import ServiceManagement
import Testing
@testable import Loki

@MainActor private final class LoginItemFixture: LoginItemRegistering {
    var status: SMAppService.Status
    var statusAfterRegistration: SMAppService.Status = .enabled
    var registerError: Error?
    var unregisterError: Error?
    var registerCount = 0
    var unregisterCount = 0

    init(status: SMAppService.Status) { self.status = status }

    func register() throws {
        registerCount += 1
        if let registerError { throw registerError }
        status = statusAfterRegistration
    }

    func unregister() throws {
        unregisterCount += 1
        if let unregisterError { throw unregisterError }
        status = .notRegistered
    }
}

@MainActor struct LoginItemTests {
    @Test func freshDefaultDoesNotPretendAnUnregisteredLoginItemIsEnabled() {
        let fixture = LoginItemFixture(status: .notRegistered)
        let settings = LoginItemSettings(registrar: fixture)

        #expect(!settings.isEnabled)
        #expect(settings.status == .notRegistered)
        #expect(fixture.registerCount == 0 && fixture.unregisterCount == 0)
    }

    @Test func approvalPendingIsOnButClearlyNeedsUserApproval() async {
        let fixture = LoginItemFixture(status: .notRegistered)
        fixture.statusAfterRegistration = .requiresApproval
        let settings = LoginItemSettings(registrar: fixture)

        await settings.setEnabled(true)

        #expect(settings.isEnabled)
        #expect(settings.status == .requiresApproval)
        #expect(settings.statusMessage == "Allow Loki in System Settings → General → Login Items.")
        #expect(settings.errorMessage == nil)
    }

    @Test func failedEnableLeavesActualUnregisteredStateAndShowsError() async {
        let fixture = LoginItemFixture(status: .notRegistered)
        fixture.registerError = CocoaError(.fileWriteNoPermission)
        let settings = LoginItemSettings(registrar: fixture)

        await settings.setEnabled(true)

        #expect(!settings.isEnabled)
        #expect(settings.status == .notRegistered)
        #expect(settings.errorMessage != nil)
        #expect(fixture.registerCount == 1)
    }

    @Test func failedDisableLeavesActualEnabledStateAndShowsError() async {
        let fixture = LoginItemFixture(status: .enabled)
        fixture.unregisterError = CocoaError(.fileWriteNoPermission)
        let settings = LoginItemSettings(registrar: fixture)

        await settings.setEnabled(false)

        #expect(settings.isEnabled)
        #expect(settings.status == .enabled)
        #expect(settings.errorMessage != nil)
        #expect(fixture.unregisterCount == 1)
    }

    @Test func alreadyRegisteredStateIsReadWithoutRegisteringAgain() {
        let fixture = LoginItemFixture(status: .enabled)
        let settings = LoginItemSettings(registrar: fixture)

        #expect(settings.isEnabled)
        #expect(settings.errorMessage == nil)
        #expect(fixture.registerCount == 0 && fixture.unregisterCount == 0)
    }

    @Test func refreshKeepsAnErrorUntilTheObservedStatusChanges() async {
        let fixture = LoginItemFixture(status: .notRegistered)
        fixture.registerError = CocoaError(.fileWriteNoPermission)
        let settings = LoginItemSettings(registrar: fixture)

        await settings.setEnabled(true)
        let registrationError = settings.errorMessage
        settings.refresh()
        #expect(settings.errorMessage == registrationError)

        fixture.status = .requiresApproval
        settings.refresh()
        #expect(settings.status == .requiresApproval)
        #expect(settings.errorMessage == nil)
    }

    @Test func separateLoginItemPreventsDuplicateRegistrationAndRefreshesWhenRemoved() async {
        let fixture = LoginItemFixture(status: .notRegistered)
        var separateItem = true
        let settings = LoginItemSettings(registrar: fixture) { separateItem }

        #expect(settings.isManagedInSystemSettings)
        #expect(settings.statusMessage == "A separate Login Items entry opens Loki when you sign in.")
        await settings.setEnabled(true)
        #expect(fixture.registerCount == 0)

        separateItem = false
        settings.refresh()
        #expect(!settings.isManagedInSystemSettings)
        await settings.setEnabled(true)
        #expect(fixture.registerCount == 1 && settings.isEnabled)
    }

    @Test func turningOffAppRegistrationStillShowsTheSeparateLoginItem() async {
        let fixture = LoginItemFixture(status: .enabled)
        let settings = LoginItemSettings(registrar: fixture) { true }

        #expect(!settings.hasSeparateLoginItem)
        #expect(!settings.isManagedInSystemSettings)
        await settings.setEnabled(false)

        #expect(fixture.unregisterCount == 1)
        #expect(settings.isManagedInSystemSettings)
        #expect(settings.hasSeparateLoginItem)
    }
}
