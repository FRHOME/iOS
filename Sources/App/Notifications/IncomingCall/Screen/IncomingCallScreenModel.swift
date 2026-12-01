import Foundation
import WebRTC

/// What the in-app call screen shows, and what its buttons do.
///
/// `IncomingCallController` owns the call and keeps this up to date. The buttons go back through it, and from
/// there through CallKit, so the screen, the system's in-call screen, CarPlay and a headset's buttons always agree.
@MainActor
final class IncomingCallScreenModel: ObservableObject {
    enum Status: Equatable {
        case connecting
        case connected
        case ended
    }

    let callerName: String
    let hasVideo: Bool

    @Published var status: Status = .connecting
    @Published var isMicrophoneAvailable = false
    @Published var isMuted = false
    @Published var isSpeakerEnabled = false

    var onSetMuted: (Bool) -> Void = { _ in }
    var onSetSpeakerEnabled: (Bool) -> Void = { _ in }
    var onHangUp: () -> Void = {}
    var onAttachRenderer: (RTCVideoRenderer) -> Void = { _ in }
    /// Set by whoever presents the screen, to take it down once the call has ended.
    var onDismiss: () -> Void = {}

    init(callerName: String, hasVideo: Bool) {
        self.callerName = callerName
        self.hasVideo = hasVideo
    }

    func toggleMuted() {
        onSetMuted(!isMuted)
    }

    func toggleSpeaker() {
        onSetSpeakerEnabled(!isSpeakerEnabled)
    }

    func hangUp() {
        onHangUp()
    }

    func attach(renderer: RTCVideoRenderer) {
        onAttachRenderer(renderer)
    }

    func end() {
        guard status != .ended else { return }
        status = .ended
        onDismiss()
    }
}
