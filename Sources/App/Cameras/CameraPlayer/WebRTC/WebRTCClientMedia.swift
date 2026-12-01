import Foundation

/// What a `WebRTCClient` carries, and which audio path it runs on.
///
/// The camera player keeps its two connections apart: playback goes through `PlaybackOnlyRTCAudioDevice`, which
/// never opens the microphone and mixes with other audio, while talkback runs on its own send-only connection.
/// An incoming call (`IncomingCallMediaSession`) has the same two connections, but both run on WebRTC's regular
/// audio device, inside the audio session CallKit activates for the call — the one that gives it the earpiece,
/// Bluetooth headsets, CarPlay and the system's echo cancellation.
enum WebRTCClientMedia {
    /// The camera player's stream: receives audio and video, plays audio only.
    case playback
    /// The camera player's talkback: sends the microphone only.
    case microphone
    /// An answered call's stream: receives the camera's audio and video.
    case callPlayback
    /// An answered call's microphone: sends it to the camera.
    case callMicrophone

    /// Whether this client sends the microphone.
    var recordsMicrophone: Bool {
        self == .microphone || self == .callMicrophone
    }

    /// Whether this client receives the camera's audio and video.
    var receivesMedia: Bool {
        self == .playback || self == .callPlayback
    }

    /// Whether this client runs on WebRTC's regular audio device, which plays and records, rather than
    /// `PlaybackOnlyRTCAudioDevice`.
    var usesVoiceAudioDevice: Bool {
        self != .playback
    }

    /// Whether this client sets up the shared audio session itself. A call's session belongs to CallKit and is
    /// set up by `IncomingCallAudioSession` for as long as the call lasts.
    var managesAudioSession: Bool {
        self == .microphone
    }

    /// Whether the camera's audio plays as soon as it arrives. The player starts muted and lets the user turn
    /// the sound on; a call is answered to be heard.
    var playsRemoteAudioImmediately: Bool {
        self == .callPlayback
    }
}
