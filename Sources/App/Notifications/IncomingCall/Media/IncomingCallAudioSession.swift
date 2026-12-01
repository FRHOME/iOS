import AVFoundation
import Foundation

/// The audio session of an answered call that carries its camera's audio.
///
/// CallKit owns the session of a call: it activates it once the call is answered and deactivates it when the call
/// ends, and the app must not do either itself. `IncomingCallController` forwards those moments here, so that
/// WebRTC only plays and records while CallKit has given the call its audio. Called on the main queue.
protocol IncomingCallAudioSession: AnyObject {
    /// Sets the session up for a call, before CallKit activates it. `hasVideo` picks the speaker as the default
    /// route, as FaceTime does; an audio call starts on the earpiece, like a phone call.
    func prepare(hasVideo: Bool)
    /// CallKit activated the session (`CXProviderDelegate.provider(_:didActivate:)`).
    func didActivate(_ session: AVAudioSession)
    /// CallKit deactivated the session (`CXProviderDelegate.provider(_:didDeactivate:)`).
    func didDeactivate(_ session: AVAudioSession)
    /// The call is over: gives the session back to the rest of the app.
    func reset()
    /// Whether the call is playing through the built-in speaker.
    var isSpeakerEnabled: Bool { get }
    func setSpeakerEnabled(_ enabled: Bool)
}
