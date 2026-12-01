@testable import HomeAssistant
import SharedTesting
import SnapshotTesting
import SwiftUI
import Testing

/// Audio calls only: a video call draws the camera through Metal, which snapshots cannot capture.
struct IncomingCallViewSnapshotTests {
    @MainActor
    @Test func connectingAudioCall() {
        let model = IncomingCallScreenModel(callerName: "Front door", hasVideo: false)
        assertLightDarkSnapshots(of: IncomingCallView(model: model))
    }

    @MainActor
    @Test func twoWayAudioCallMutedOnTheSpeaker() {
        let model = IncomingCallScreenModel(callerName: "Front door", hasVideo: false)
        model.status = .connected
        model.isMicrophoneAvailable = true
        model.isMuted = true
        model.isSpeakerEnabled = true
        assertLightDarkSnapshots(of: IncomingCallView(model: model))
    }

    @MainActor
    @Test func listenOnlyAudioCall() {
        let model = IncomingCallScreenModel(callerName: "Front door", hasVideo: false)
        model.status = .connected
        assertLightDarkSnapshots(of: IncomingCallView(model: model))
    }
}
