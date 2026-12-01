import Foundation
@testable import HomeAssistant
import WebRTC

/// Stands in for `IncomingCallMediaSession`: records what the controller asks, and lets the test play the camera.
final class FakeIncomingCallMedia: IncomingCallMedia {
    var onConnected: (() -> Void)?
    var onChange: (() -> Void)?
    var onEnd: ((IncomingCallMediaEnd) -> Void)?

    private(set) var isConnected = false
    var isMicrophoneAvailable = false
    private(set) var isMuted = false
    private(set) var startCount = 0
    private(set) var isStopped = false
    private(set) weak var renderer: RTCVideoRenderer?

    func start() {
        startCount += 1
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        onChange?()
    }

    func attach(renderer: RTCVideoRenderer) {
        self.renderer = renderer
    }

    func stop() {
        isStopped = true
    }

    // MARK: - Driven by the test

    func connect(microphone: Bool = true) {
        isConnected = true
        isMicrophoneAvailable = microphone
        onConnected?()
    }

    func end(_ reason: IncomingCallMediaEnd) {
        onEnd?(reason)
    }
}
