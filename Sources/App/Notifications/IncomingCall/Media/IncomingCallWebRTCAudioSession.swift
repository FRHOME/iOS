import AVFoundation
import Foundation
import Shared
import WebRTC

/// Runs WebRTC's audio inside the session CallKit activates for a call.
///
/// WebRTC normally activates the shared audio session itself as soon as a connection needs audio. During a call
/// that is CallKit's job, so WebRTC is switched to manual audio for as long as the call lasts: it sets the session
/// up but only starts playing and recording once CallKit has activated it, which is what lets the call keep its
/// audio on the lock screen, in CarPlay and on a Bluetooth headset, and go quiet when the user takes a phone call
/// on top of it.
///
/// The session is `playAndRecord` in `voiceChat` mode (`videoChat` for a video call), which turns on the system's
/// echo cancellation: the camera does not hear itself through the phone's speaker.
final class IncomingCallWebRTCAudioSession: IncomingCallAudioSession {
    private let session: RTCAudioSession
    /// What WebRTC used before the call, put back by `reset()` for the camera player's talkback.
    private var savedConfiguration: RTCAudioSessionConfiguration?

    init(session: RTCAudioSession = .sharedInstance()) {
        self.session = session
    }

    func prepare(hasVideo: Bool) {
        if savedConfiguration == nil {
            savedConfiguration = Self.copy(of: RTCAudioSessionConfiguration.webRTC())
        }

        let configuration = RTCAudioSessionConfiguration()
        configuration.category = AVAudioSession.Category.playAndRecord.rawValue
        configuration.mode = (hasVideo ? AVAudioSession.Mode.videoChat : AVAudioSession.Mode.voiceChat).rawValue
        // No `mixWithOthers`: a call interrupts music, like any call.
        configuration.categoryOptions = [.allowBluetoothHFP]
        // Read by WebRTC's audio device whenever it sets the session up, so it never puts back anything else.
        RTCAudioSessionConfiguration.setWebRTC(configuration)

        session.useManualAudio = true
        session.isAudioEnabled = false

        session.lockForConfiguration()
        defer { session.unlockForConfiguration() }
        do {
            try session.setConfiguration(configuration)
        } catch {
            Current.Log.error("incoming call: could not set up the audio session: \(error)")
        }
        Current.Log.info("incoming call: audio session prepared (\(configuration.mode))")
    }

    func didActivate(_ audioSession: AVAudioSession) {
        Current.Log.info("incoming call: CallKit activated the audio session")
        session.audioSessionDidActivate(audioSession)
        session.isAudioEnabled = true
    }

    func didDeactivate(_ audioSession: AVAudioSession) {
        Current.Log.info("incoming call: CallKit deactivated the audio session")
        session.isAudioEnabled = false
        session.audioSessionDidDeactivate(audioSession)
    }

    func reset() {
        session.isAudioEnabled = false
        session.useManualAudio = false
        if let savedConfiguration {
            RTCAudioSessionConfiguration.setWebRTC(savedConfiguration)
        }
        savedConfiguration = nil
        Current.Log.info("incoming call: audio session handed back")
    }

    var isSpeakerEnabled: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
    }

    func setSpeakerEnabled(_ enabled: Bool) {
        session.lockForConfiguration()
        defer { session.unlockForConfiguration() }
        do {
            try session.overrideOutputAudioPort(enabled ? .speaker : .none)
        } catch {
            Current.Log.error("incoming call: could not switch the speaker \(enabled ? "on" : "off"): \(error)")
        }
    }

    /// `webRTC()` hands out the shared configuration itself, which the next `setWebRTC` replaces; keeping its
    /// values in a configuration of our own is what lets `reset()` put them back.
    private static func copy(of configuration: RTCAudioSessionConfiguration) -> RTCAudioSessionConfiguration {
        let copy = RTCAudioSessionConfiguration()
        copy.category = configuration.category
        copy.categoryOptions = configuration.categoryOptions
        copy.mode = configuration.mode
        return copy
    }
}
