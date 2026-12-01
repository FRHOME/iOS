import AVFoundation
import Foundation
@testable import HomeAssistant

/// Stands in for `IncomingCallWebRTCAudioSession`, recording the order of what the controller asked.
final class FakeIncomingCallAudioSession: IncomingCallAudioSession {
    enum Event: Equatable {
        case prepare(hasVideo: Bool)
        case activate
        case deactivate
        case reset
        case speaker(Bool)
    }

    private(set) var events = [Event]()
    private(set) var isSpeakerEnabled = false

    func prepare(hasVideo: Bool) {
        events.append(.prepare(hasVideo: hasVideo))
    }

    func didActivate(_ session: AVAudioSession) {
        events.append(.activate)
    }

    func didDeactivate(_ session: AVAudioSession) {
        events.append(.deactivate)
    }

    func reset() {
        events.append(.reset)
    }

    func setSpeakerEnabled(_ enabled: Bool) {
        isSpeakerEnabled = enabled
        events.append(.speaker(enabled))
    }
}
