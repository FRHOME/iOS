import Foundation
import Shared
import WebRTC

/// Connects an answered call to its camera, through the same Home Assistant WebRTC signaling the camera player
/// uses (`camera/webrtc/get_client_config`, `camera/webrtc/offer`, `camera/webrtc/candidate`).
///
/// Like the player, it opens two connections: one receives the camera's audio and video, the other sends the
/// microphone, because a single connection carrying both directions reaches ICE connected but delivers no audio
/// to the camera (see `WebRTCViewPlayerViewModel`). Both are `CameraMicrophoneSession`s — the app's one-connection
/// signaling flow, with its server gate, timeouts and candidate handling — set up for a call
/// (`WebRTCClientMedia.callPlayback` and `.callMicrophone`), so both run inside the call's audio session.
///
/// 1. The stream connection starts as soon as the call is answered. The call is connected once it is; if it
///    cannot connect, the media ends with `.failedToConnect`.
/// 2. Once it is up, the server's socket is known to answer, and the camera's `camera/capabilities` are fetched.
/// 3. Only a camera that reports `two_way_audio` gets the microphone, and only when the user already allowed the
///    app to record it: a call answered on the lock screen cannot show a permission prompt. Otherwise the call
///    stays listen-only. The microphone failing or dropping never ends the call either.
final class IncomingCallMediaSession: IncomingCallMedia {
    typealias MakeConnection = (
        _ media: WebRTCClientMedia,
        _ didCreateClient: @escaping (WebRTCStreamClient) -> Void
    ) -> CameraMicrophoneSessionProtocol

    private enum State {
        case idle
        case connecting
        case connected
        case ended
    }

    let cameraEntityID: String

    var onConnected: (() -> Void)?
    var onChange: (() -> Void)?
    var onEnd: ((IncomingCallMediaEnd) -> Void)?

    var isConnected: Bool { state == .connected }
    private(set) var isMicrophoneAvailable = false
    private(set) var isMuted = false

    private let makeConnection: MakeConnection
    private let fetchCapabilities: () async -> CameraCapabilitiesFetchOutcome
    private let hasMicrophonePermission: () -> Bool

    private var state: State = .idle
    private var stream: CameraMicrophoneSessionProtocol?
    private var microphone: CameraMicrophoneSessionProtocol?
    private var streamClient: WebRTCStreamClient?
    private weak var renderer: RTCVideoRenderer?

    init(
        cameraEntityID: String,
        makeConnection: @escaping MakeConnection,
        fetchCapabilities: @escaping () async -> CameraCapabilitiesFetchOutcome,
        hasMicrophonePermission: @escaping () -> Bool
    ) {
        self.cameraEntityID = cameraEntityID
        self.makeConnection = makeConnection
        self.fetchCapabilities = fetchCapabilities
        self.hasMicrophonePermission = hasMicrophonePermission
    }

    /// The media of a call on `server`'s camera.
    convenience init(server: Server, cameraEntityID: String) {
        self.init(
            cameraEntityID: cameraEntityID,
            makeConnection: { media, didCreateClient in
                CameraMicrophoneSession(
                    server: server,
                    cameraEntityId: cameraEntityID,
                    makeClient: { configuration in
                        let client = WebRTCClient(configuration: configuration, media: media)
                        didCreateClient(client)
                        return client
                    },
                    // Checked before the microphone connection is made; never asked during a call.
                    requestMicrophonePermission: { true }
                )
            },
            fetchCapabilities: {
                await CameraCapabilities.fetch(server: server, cameraEntityId: cameraEntityID)
            },
            hasMicrophonePermission: { WebRTCMicrophonePermission.isGranted }
        )
    }

    deinit {
        stream?.stop()
        microphone?.stop()
    }

    func start() {
        guard state == .idle else { return }
        state = .connecting
        Current.Log.info("incoming call: connecting to \(cameraEntityID)")

        let stream = makeConnection(.callPlayback) { [weak self] client in
            self?.didCreateStreamClient(client)
        }
        self.stream = stream
        stream.onEnd = { [weak self] error in
            guard let self else { return }
            Current.Log.error("incoming call: stream of \(cameraEntityID) lost (\(error.code.rawValue))")
            finish(.lost)
        }
        stream.start { [weak self] result in
            guard let self, state == .connecting else { return }
            switch result {
            case .success:
                didConnect()
            case let .failure(error):
                Current.Log.error("incoming call: stream of \(cameraEntityID) did not connect (\(error.code.rawValue))")
                finish(.failedToConnect)
            }
        }
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        microphone?.setMicrophoneEnabled(!muted)
        onChange?()
    }

    func attach(renderer: RTCVideoRenderer) {
        self.renderer = renderer
        streamClient?.renderRemoteVideo(to: renderer)
    }

    func stop() {
        guard state != .ended else { return }
        state = .ended
        tearDown()
        Current.Log.info("incoming call: media of \(cameraEntityID) stopped")
    }

    // MARK: - Stream

    private func didCreateStreamClient(_ client: WebRTCStreamClient) {
        streamClient = client
        if let renderer {
            client.renderRemoteVideo(to: renderer)
        }
    }

    private func didConnect() {
        state = .connected
        Current.Log.info("incoming call: stream of \(cameraEntityID) connected")
        onConnected?()
        onChange?()

        Task { @MainActor [weak self] in
            guard let self else { return }
            let capabilities = await fetchCapabilities().capabilities
            guard state == .connected else { return }
            guard capabilities?.twoWayAudio == true else {
                Current.Log.info("incoming call: \(cameraEntityID) has no two-way audio, the call is listen-only")
                return
            }
            guard hasMicrophonePermission() else {
                Current.Log.info("incoming call: the microphone is not allowed, the call is listen-only")
                return
            }
            startMicrophone()
        }
    }

    // MARK: - Microphone

    private func startMicrophone() {
        let microphone = makeConnection(.callMicrophone) { _ in }
        self.microphone = microphone
        microphone.onEnd = { [weak self, weak microphone] error in
            Current.Log.error("incoming call: microphone lost (\(error.code.rawValue)), the call goes on listen-only")
            guard let self, let microphone, microphone === self.microphone else { return }
            dropMicrophone()
        }
        microphone.start { [weak self, weak microphone] result in
            guard let self, let microphone, microphone === self.microphone, state == .connected else { return }
            switch result {
            case .success:
                microphone.setMicrophoneEnabled(!isMuted)
                isMicrophoneAvailable = true
                Current.Log.info("incoming call: microphone connected to \(cameraEntityID)")
                onChange?()
            case let .failure(error):
                Current.Log.error("incoming call: microphone did not connect (\(error.code.rawValue)), listen-only")
                dropMicrophone()
            }
        }
    }

    private func dropMicrophone() {
        microphone?.stop()
        microphone = nil
        isMicrophoneAvailable = false
        onChange?()
    }

    // MARK: - Ending

    private func finish(_ reason: IncomingCallMediaEnd) {
        guard state != .ended else { return }
        state = .ended
        tearDown()
        onEnd?(reason)
    }

    /// Stopping a connection that is still starting fails its start with `.interrupted`; `state` is already
    /// `.ended` by then, so that completion does nothing.
    private func tearDown() {
        let stream = stream
        let microphone = microphone
        self.stream = nil
        self.microphone = nil
        streamClient = nil
        isMicrophoneAvailable = false
        microphone?.stop()
        stream?.stop()
    }
}
