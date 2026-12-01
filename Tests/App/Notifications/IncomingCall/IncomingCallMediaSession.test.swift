@testable import HomeAssistant
import WebRTC
import XCTest

final class IncomingCallMediaSessionTests: XCTestCase {
    private var connections: [FakeCameraConnection]!
    private var clients: [WebRTCFakeStreamClient]!
    private var capabilities: CameraCapabilitiesFetchOutcome!
    private var capabilityRequests: Int!
    private var microphoneAllowed: Bool!
    private var session: IncomingCallMediaSession!
    private var events: [String]!

    override func setUp() {
        super.setUp()
        connections = []
        clients = []
        capabilities = .answered(CameraCapabilities(frontendStreamTypes: [.webRTC], twoWayAudio: true))
        capabilityRequests = 0
        microphoneAllowed = true
        events = []
        session = IncomingCallMediaSession(
            cameraEntityID: "camera.front_door",
            makeConnection: { [unowned self] media, didCreateClient in
                let connection = FakeCameraConnection(media: media)
                connections.append(connection)
                let client = WebRTCFakeStreamClient(
                    configuration: .init(iceServers: [], dataChannelLabel: nil)
                )
                clients.append(client)
                didCreateClient(client)
                return connection
            },
            fetchCapabilities: { [unowned self] in
                capabilityRequests += 1
                return capabilities
            },
            hasMicrophonePermission: { [unowned self] in microphoneAllowed }
        )
        session.onConnected = { [unowned self] in events.append("connected") }
        session.onEnd = { [unowned self] in events.append("end \($0)") }
    }

    override func tearDown() {
        session = nil
        connections = nil
        clients = nil
        super.tearDown()
    }

    /// Lets the capabilities request make its round trip: it is fetched off the main actor and comes back to it.
    private func settle() {
        let deadline = Date().addingTimeInterval(2)
        while capabilityRequests == 0, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    private var stream: FakeCameraConnection { connections[0] }

    private func connectStream() {
        session.start()
        stream.connect()
        settle()
    }

    // MARK: - Stream

    func testStartsWithTheCamerasStream() {
        session.start()
        XCTAssertEqual(connections.map(\.media), [.callPlayback])
        XCTAssertFalse(session.isConnected)
        XCTAssertEqual(capabilityRequests, 0, "asked once the socket is known to answer")
    }

    func testStartingTwiceConnectsOnce() {
        session.start()
        session.start()
        XCTAssertEqual(connections.count, 1)
    }

    func testTheCallIsConnectedWithItsStream() {
        connectStream()
        XCTAssertTrue(session.isConnected)
        XCTAssertEqual(events, ["connected"])
    }

    func testAStreamThatCannotConnectEndsTheMedia() {
        session.start()
        stream.fail()
        XCTAssertEqual(events, ["end failedToConnect"])
        XCTAssertFalse(session.isConnected)
        XCTAssertTrue(stream.isStopped)
    }

    func testALostStreamEndsTheMedia() {
        connectStream()
        stream.drop()
        XCTAssertEqual(events, ["connected", "end lost"])
        XCTAssertTrue(connections.allSatisfy(\.isStopped))
    }

    func testTheVideoIsDrawnWhetherTheRendererComesFirstOrLast() {
        let early = RTCMTLVideoView(frame: .zero)
        session.attach(renderer: early)
        session.start()
        XCTAssertEqual(clients[0].rendererCount, 1)

        let late = RTCMTLVideoView(frame: .zero)
        session.attach(renderer: late)
        XCTAssertEqual(clients[0].rendererCount, 2)
    }

    // MARK: - Microphone

    func testATwoWayCameraGetsTheMicrophone() throws {
        connectStream()
        XCTAssertEqual(connections.map(\.media), [.callPlayback, .callMicrophone])
        XCTAssertFalse(session.isMicrophoneAvailable, "not until it connects")

        var changes = 0
        session.onChange = { changes += 1 }
        connections[1].connect()
        XCTAssertTrue(session.isMicrophoneAvailable)
        XCTAssertEqual(connections[1].microphoneEnabled, [true])
        XCTAssertEqual(changes, 1)
    }

    func testACameraWithoutTwoWayAudioIsListenOnly() {
        capabilities = .answered(CameraCapabilities(frontendStreamTypes: [.webRTC], twoWayAudio: false))
        connectStream()
        XCTAssertEqual(connections.count, 1)
        XCTAssertFalse(session.isMicrophoneAvailable)
        XCTAssertTrue(session.isConnected)
    }

    func testUnknownCapabilitiesAreListenOnly() {
        capabilities = .unanswered
        connectStream()
        XCTAssertEqual(connections.count, 1)
        XCTAssertTrue(session.isConnected, "the call goes on")
    }

    func testTheMicrophoneIsNeverOpenedWithoutPermission() {
        microphoneAllowed = false
        connectStream()
        XCTAssertEqual(connections.count, 1)
        XCTAssertTrue(session.isConnected)
    }

    func testAMicrophoneThatFailsKeepsTheCallGoing() {
        connectStream()
        connections[1].fail()
        XCTAssertFalse(session.isMicrophoneAvailable)
        XCTAssertTrue(session.isConnected)
        XCTAssertEqual(events, ["connected"])
    }

    func testAMicrophoneThatDropsKeepsTheCallGoing() {
        connectStream()
        connections[1].connect()
        connections[1].drop()
        XCTAssertFalse(session.isMicrophoneAvailable)
        XCTAssertTrue(connections[1].isStopped)
        XCTAssertFalse(stream.isStopped)
        XCTAssertEqual(events, ["connected"])
    }

    func testMutingPausesTheMicrophone() {
        connectStream()
        connections[1].connect()
        session.setMuted(true)
        session.setMuted(false)
        XCTAssertEqual(connections[1].microphoneEnabled, [true, false, true])
        XCTAssertFalse(session.isMuted)
    }

    func testAMicrophoneConnectingWhileMutedStaysMuted() {
        connectStream()
        session.setMuted(true)
        connections[1].connect()
        XCTAssertFalse(connections[1].microphoneEnabled.isEmpty)
        XCTAssertFalse(connections[1].microphoneEnabled.contains(true), "never sent, not even for a moment")
        XCTAssertTrue(session.isMuted)
    }

    // MARK: - Stopping

    func testStopEndsBothConnectionsWithoutReportingAnEnd() {
        connectStream()
        connections[1].connect()
        session.stop()
        XCTAssertTrue(connections.allSatisfy(\.isStopped))
        XCTAssertFalse(session.isConnected)
        XCTAssertFalse(session.isMicrophoneAvailable)
        XCTAssertEqual(events, ["connected"])
    }

    func testStopWhileConnectingReportsNothing() {
        session.start()
        session.stop()
        XCTAssertTrue(stream.isStopped)
        XCTAssertTrue(events.isEmpty)
    }

    func testStopBeforeTheCapabilitiesArriveOpensNoMicrophone() {
        session.start()
        stream.connect()
        session.stop()
        settle()
        XCTAssertEqual(connections.count, 1)
    }
}
