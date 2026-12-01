import Foundation
import WebRTC

/// The audio and video of an answered call: its camera's stream, and the user's microphone sent to that camera.
///
/// `IncomingCallMediaSession` is the real one; tests stand in for it. Everything happens on the main queue, the
/// callbacks included.
protocol IncomingCallMedia: AnyObject {
    /// Called once the camera's audio is playing.
    var onConnected: (() -> Void)? { get set }
    /// Called when anything shown on the call screen changed: the microphone became available, was muted…
    var onChange: (() -> Void)? { get set }
    /// Called once if the media ends by itself. Not called after `stop()`.
    var onEnd: ((IncomingCallMediaEnd) -> Void)? { get set }

    var isConnected: Bool { get }
    /// Whether the user's microphone reaches the camera. `false` for a camera without two-way audio, until the
    /// microphone has connected, and when the app may not record the microphone.
    var isMicrophoneAvailable: Bool { get }
    var isMuted: Bool { get }

    func start()
    func setMuted(_ muted: Bool)
    /// Where the camera's video is drawn. Held weakly.
    func attach(renderer: RTCVideoRenderer)
    /// Ends the media for good, without calling `onEnd`.
    func stop()
}
