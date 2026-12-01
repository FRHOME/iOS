import Foundation
@testable import HomeAssistant

/// Stands in for one `CameraMicrophoneSession` of an incoming call: the test decides when it connects, fails or
/// drops.
final class FakeCameraConnection: CameraMicrophoneSessionProtocol {
    let media: WebRTCClientMedia
    let cameraEntityId = "camera.front_door"
    var sessionId: String?
    var onEnd: ((CameraMicrophoneError) -> Void)?

    private(set) var isConnected = false
    private(set) var isStopped = false
    private(set) var microphoneEnabled: [Bool] = []
    private var completion: ((Result<String, CameraMicrophoneError>) -> Void)?

    init(media: WebRTCClientMedia) {
        self.media = media
    }

    func start(completion: @escaping (Result<String, CameraMicrophoneError>) -> Void) {
        self.completion = completion
    }

    func stop() {
        isStopped = true
        // As the real one does: a start still pending fails.
        finishStart(.failure(.interrupted))
    }

    func setMicrophoneEnabled(_ enabled: Bool) {
        microphoneEnabled.append(enabled)
    }

    // MARK: - Driven by the test

    func connect() {
        isConnected = true
        sessionId = "session"
        finishStart(.success("session"))
    }

    func fail(_ error: CameraMicrophoneError = .timedOut) {
        finishStart(.failure(error))
    }

    func drop(_ error: CameraMicrophoneError = .connectionFailed) {
        isConnected = false
        onEnd?(error)
    }

    private func finishStart(_ result: Result<String, CameraMicrophoneError>) {
        let completion = completion
        self.completion = nil
        completion?(result)
    }
}
