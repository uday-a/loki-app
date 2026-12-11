import Testing
@testable import Loki

struct PermissionBoundaryTests {
    @Test(arguments: SpeechModel.allCases, 0..<8)
    func changingADeviceGrantUpdatesTheRecordingGateAndThePermissionsPage(model: SpeechModel, grants: Int) {
        let accessibility = grants & 1 != 0
        let microphone = grants & 2 != 0
        let speech = grants & 4 != 0
        let required = PermissionsModel.requiredPermissionIDs(for: model)
        let canRecord = SpeechToTextService.hasRequiredPermissions(for: model, microphoneAuthorized: microphone,
                                                                    speechRecognitionAuthorized: speech)
        #expect(canRecord == (microphone && (model != .apple || speech)))
        let count = PermissionsModel.requiredGrantedCount(for: model, accessibility: accessibility,
                                                          microphone: microphone, speech: speech)
        #expect(count == [accessibility, microphone, model == .apple && speech].filter { $0 }.count)
        #expect((count == required.count) == (accessibility && canRecord))
        #expect(Set(required).isSubset(of: Set(PermissionSpec.catalog.map(\.id))))
    }
}
