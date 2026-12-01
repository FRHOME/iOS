import AVFoundation
import CallKit
@testable import HomeAssistant
@testable import Shared
import WebRTC
import XCTest

final class IncomingCallControllerTests: XCTestCase {
    private var provider: FakeIncomingCallProvider!
    private var controller: IncomingCallController!
    private var sent: [(IncomingCallAction, String)]!
    private var opened: [IncomingCallRequest]!
    private var fallbacks: [IncomingCallRequest]!
    private var scheduled: [(TimeInterval, DispatchWorkItem)]!
    private var isAppActive: Bool!
    private var date: Date!
    private var queuedEnds: [IncomingCallEndRequest]!
    private var transactions: FakeIncomingCallTransactions!
    private var audio: FakeIncomingCallAudioSession!
    private var medias: [FakeIncomingCallMedia]!
    private var hasMediaServer: Bool!
    private var screens: [IncomingCallScreenModel]!
    // Any provider will do as the delegate methods' argument; the controller only talks to `provider`.
    private var cxProvider: CXProvider!

    override func setUp() {
        super.setUp()
        provider = FakeIncomingCallProvider()
        cxProvider = CXProvider(configuration: CXProviderConfiguration())
        sent = []
        opened = []
        fallbacks = []
        scheduled = []
        isAppActive = false
        date = Date(timeIntervalSince1970: 1_000_000)
        queuedEnds = []
        transactions = FakeIncomingCallTransactions()
        audio = FakeIncomingCallAudioSession()
        medias = []
        hasMediaServer = true
        screens = []
        controller = IncomingCallController(
            provider: provider,
            transactions: transactions,
            audio: audio,
            makeMedia: { [unowned self] request in
                guard request.cameraEntityID != nil, hasMediaServer else { return nil }
                let media = FakeIncomingCallMedia()
                medias.append(media)
                return media
            },
            presentScreen: { [unowned self] in screens.append($0) },
            sendAction: { [unowned self] action, request in sent.append((action, request.tag)) },
            open: { [unowned self] in opened.append($0) },
            postFallback: { [unowned self] in fallbacks.append($0) },
            isAppActive: { [unowned self] in isAppActive },
            schedule: { [unowned self] in scheduled.append(($0, $1)) },
            now: { [unowned self] in date },
            drainEndRequests: { [unowned self] in
                defer { queuedEnds = [] }
                return queuedEnds
            }
        )
    }

    override func tearDown() {
        // XCTest keeps test case instances alive: release the controller so its observers go with it.
        controller = nil
        provider = nil
        cxProvider = nil
        scheduled = nil
        transactions = nil
        audio = nil
        medias = nil
        screens = nil
        super.tearDown()
    }

    private func request(
        tag: String = "visio",
        caller: String? = "Papa",
        hasVideo: Bool = true,
        webhookID: String? = "server",
        camera: String? = nil
    ) -> IncomingCallRequest {
        .init(
            tag: tag,
            caller: caller,
            hasVideo: hasVideo,
            url: "/visio",
            timeout: 30,
            webhookID: webhookID,
            cameraEntityID: camera,
            actionData: ["tag": tag, "room": "salon"]
        )
    }

    private func cameraCall(tag: String = "door", hasVideo: Bool = true) -> IncomingCallRequest {
        request(tag: tag, caller: "Front door", hasVideo: hasVideo, camera: "camera.front_door")
    }

    /// Rings a camera call and answers it, returning the call and its media.
    private func answeredCameraCall(hasVideo: Bool = true) throws -> (UUID, FakeIncomingCallMedia) {
        let uuid = try XCTUnwrap(ring(cameraCall(hasVideo: hasVideo)))
        controller.provider(cxProvider, perform: CXAnswerCallAction(call: uuid))
        return (uuid, try XCTUnwrap(medias.last))
    }

    private func end(_ tag: String = "visio", server: String? = "server") -> IncomingCallEndRequest {
        .init(tag: tag, webhookID: server, date: date)
    }

    /// Reports run their completion on the main queue.
    private func settle() {
        let done = expectation(description: "main queue")
        DispatchQueue.main.async { done.fulfill() }
        wait(for: [done], timeout: 1)
    }

    private func ring(_ request: IncomingCallRequest, mustReport: Bool = false) -> UUID? {
        controller.report(request, mustReport: mustReport)
        settle()
        return provider.reports.last?.uuid
    }

    private var sentActions: [IncomingCallAction] { sent.map(\.0) }

    // MARK: - Ringing

    func testReportsTheCall() throws {
        _ = ring(request(hasVideo: false))
        let update = try XCTUnwrap(provider.reports.first?.update)
        XCTAssertEqual(update.localizedCallerName, "Papa")
        XCTAssertEqual(update.remoteHandle?.type, .generic)
        XCTAssertFalse(update.hasVideo)
        XCTAssertFalse(update.supportsHolding)
        XCTAssertFalse(update.supportsDTMF)
        XCTAssertEqual(scheduled.map(\.0), [30])
        XCTAssertTrue(sent.isEmpty)
    }

    func testConfigurationKeepsCallsOutOfRecents() {
        let configuration = IncomingCallController.configuration
        XCTAssertFalse(configuration.includesCallsInRecents)
        XCTAssertTrue(configuration.supportsVideo)
        XCTAssertEqual(configuration.maximumCallGroups, 1)
        XCTAssertEqual(configuration.supportedHandleTypes, [.generic])
        XCTAssertNotNil(configuration.iconTemplateImageData)
    }

    func testTimeoutIsMissed() throws {
        let uuid = try XCTUnwrap(ring(request()))
        scheduled[0].1.perform()
        XCTAssertEqual(provider.ends, [.init(uuid: uuid, reason: .unanswered)])
        XCTAssertEqual(sentActions, [.missed])
    }

    func testSecondCallIsBusy() {
        _ = ring(request(tag: "first"))
        _ = ring(request(tag: "second"))
        XCTAssertEqual(provider.reports.count, 1)
        XCTAssertEqual(sent.map(\.1), ["second"])
        XCTAssertEqual(sentActions, [.busy])
    }

    func testSecondCallFromTheExtensionIsReportedThenEnded() {
        _ = ring(request(tag: "first"))
        let uuid = ring(request(tag: "second"), mustReport: true)
        XCTAssertEqual(provider.reports.count, 2)
        XCTAssertEqual(provider.ends, [.init(uuid: uuid!, reason: .unanswered)])
        XCTAssertEqual(sentActions, [.busy])
    }

    func testSameTagDoesNotRingTwice() {
        _ = ring(request())
        _ = ring(request())
        XCTAssertEqual(provider.reports.count, 1)
        XCTAssertTrue(sent.isEmpty)
    }

    func testFilteredCallIsMissedWithoutNotification() {
        provider.reportError = CXErrorCodeIncomingCallError(.filteredByDoNotDisturb)
        _ = ring(request())
        XCTAssertEqual(sentActions, [.missed])
        XCTAssertTrue(fallbacks.isEmpty)
    }

    func testFailedReportFallsBackToANotification() {
        provider.reportError = CXErrorCodeIncomingCallError(.unknown)
        _ = ring(request())
        XCTAssertEqual(fallbacks.map(\.tag), ["visio"])
        XCTAssertTrue(sent.isEmpty)
        // The failed call is forgotten: the next one rings.
        provider.reportError = nil
        _ = ring(request(tag: "next"))
        XCTAssertEqual(scheduled.count, 1)
    }

    func testInvalidCallIsReportedAndEnded() {
        controller.reportInvalidCall()
        XCTAssertEqual(provider.reports.count, 1)
        XCTAssertEqual(provider.ends.map(\.reason), [.failed])
        XCTAssertTrue(sent.isEmpty)
    }

    // MARK: - While CallKit is still reporting

    func testASecondDeliveryWhileReportingDoesNotRingTwice() {
        provider.defersReports = true
        controller.report(request())
        controller.report(request())
        controller.report(request(tag: "other"))
        XCTAssertEqual(provider.reports.count, 1)
        XCTAssertEqual(sentActions, [.busy])
    }

    func testAClearWhileReportingEndsTheCallOnceReported() throws {
        provider.defersReports = true
        controller.report(request())
        let uuid = try XCTUnwrap(provider.reports.first?.uuid)

        controller.end(end())
        provider.completeReports()
        settle()

        XCTAssertEqual(provider.ends, [.init(uuid: uuid, reason: .remoteEnded)])
        XCTAssertTrue(scheduled.isEmpty, "never rang, so no timeout")
        XCTAssertTrue(sent.isEmpty)
    }

    func testAResetWhileReportingEndsTheCallOnceReported() throws {
        provider.defersReports = true
        controller.report(request())
        let uuid = try XCTUnwrap(provider.reports.first?.uuid)

        controller.providerDidReset(cxProvider)
        provider.completeReports()
        settle()

        XCTAssertEqual(provider.ends, [.init(uuid: uuid, reason: .remoteEnded)])
        XCTAssertTrue(scheduled.isEmpty)
    }

    func testAClearQueuedBeforeTheReportEndsTheCall() throws {
        // Queued by the extension while iOS was still launching the app, before anything listened.
        queuedEnds = [end()]
        let uuid = try XCTUnwrap(ring(request()))
        XCTAssertEqual(provider.ends, [.init(uuid: uuid, reason: .remoteEnded)])
        XCTAssertTrue(scheduled[0].1.isCancelled)
    }

    // MARK: - User actions

    func testAnswerInTheBackgroundHandsOffOnceActive() throws {
        let uuid = try XCTUnwrap(ring(request()))
        controller.provider(cxProvider, perform: CXAnswerCallAction(call: uuid))

        XCTAssertEqual(sentActions, [.answer])
        XCTAssertEqual(opened.map(\.tag), ["visio"])
        XCTAssertTrue(scheduled[0].1.isCancelled, "the ring timeout is cancelled")
        XCTAssertEqual(scheduled.last?.0, IncomingCallController.handOffTimeout)
        XCTAssertTrue(provider.ends.isEmpty)

        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertEqual(provider.ends, [.init(uuid: uuid, reason: .remoteEnded)])
        XCTAssertEqual(sentActions, [.answer])
    }

    func testAnswerInTheForegroundHandsOffAtOnce() throws {
        isAppActive = true
        let uuid = try XCTUnwrap(ring(request()))
        controller.provider(cxProvider, perform: CXAnswerCallAction(call: uuid))
        XCTAssertEqual(provider.ends, [.init(uuid: uuid, reason: .remoteEnded)])
    }

    func testAnsweredCallEndsAfterTheHandOffTimeout() throws {
        let uuid = try XCTUnwrap(ring(request()))
        controller.provider(cxProvider, perform: CXAnswerCallAction(call: uuid))
        scheduled.last?.1.perform()
        XCTAssertEqual(provider.ends, [.init(uuid: uuid, reason: .remoteEnded)])
        XCTAssertEqual(sentActions, [.answer], "no missed event for an answered call")
    }

    func testAnsweringTwiceIsRefused() throws {
        let uuid = try XCTUnwrap(ring(request()))
        controller.provider(cxProvider, perform: CXAnswerCallAction(call: uuid))
        controller.provider(cxProvider, perform: CXAnswerCallAction(call: uuid))
        XCTAssertEqual(sentActions, [.answer])
        XCTAssertEqual(opened.count, 1)
    }

    func testDecline() throws {
        let uuid = try XCTUnwrap(ring(request()))
        controller.provider(cxProvider, perform: CXEndCallAction(call: uuid))
        XCTAssertEqual(sentActions, [.decline])
        XCTAssertTrue(scheduled[0].1.isCancelled)
    }

    func testHangingUpAfterAnsweringSendsNothingMore() throws {
        let uuid = try XCTUnwrap(ring(request()))
        controller.provider(cxProvider, perform: CXAnswerCallAction(call: uuid))
        controller.provider(cxProvider, perform: CXEndCallAction(call: uuid))
        XCTAssertEqual(sentActions, [.answer])
    }

    func testUnknownCallActions() {
        controller.provider(cxProvider, perform: CXAnswerCallAction(call: UUID()))
        controller.provider(cxProvider, perform: CXEndCallAction(call: UUID()))
        XCTAssertTrue(sent.isEmpty)
        XCTAssertTrue(opened.isEmpty)
    }

    // MARK: - Ended by Home Assistant

    func testClearNotificationEndsTheCall() throws {
        let uuid = try XCTUnwrap(ring(request()))
        controller.end(end("other"))
        XCTAssertTrue(provider.ends.isEmpty)

        NotificationCenter.default.post(name: IncomingCallPendingEnd.didRequestEnd, object: end())
        XCTAssertEqual(provider.ends, [.init(uuid: uuid, reason: .remoteEnded)])
        XCTAssertTrue(sent.isEmpty, "Home Assistant ended it: no event back")
        XCTAssertTrue(scheduled[0].1.isCancelled)
    }

    func testAClearFromAnotherServerDoesNotEndTheCall() throws {
        _ = try XCTUnwrap(ring(request()))
        controller.end(end(server: "another-server"))
        XCTAssertTrue(provider.ends.isEmpty)
    }

    func testAnOlderClearDoesNotEndANewerCallWithTheSameTag() throws {
        let olderClear = end()
        date += 5
        _ = try XCTUnwrap(ring(request()))
        controller.end(olderClear)
        XCTAssertTrue(provider.ends.isEmpty)
    }

    func testResetForgetsCalls() throws {
        _ = try XCTUnwrap(ring(request()))
        controller.providerDidReset(cxProvider)
        XCTAssertTrue(scheduled[0].1.isCancelled)
        // A new call with the same tag rings again.
        _ = ring(request())
        XCTAssertEqual(provider.reports.count, 2)
    }

    // MARK: - Calls with a camera

    func testAnsweringACameraCallConnectsItsCamera() throws {
        let (uuid, media) = try answeredCameraCall()

        XCTAssertEqual(audio.events, [.prepare(hasVideo: true)], "set up before CallKit activates it")
        XCTAssertEqual(media.startCount, 1)
        XCTAssertEqual(sentActions, [.answer])
        XCTAssertTrue(opened.isEmpty, "the call is carried, not handed to a page")
        XCTAssertEqual(scheduled.count, 1, "no hand-off timer")
        XCTAssertTrue(scheduled[0].1.isCancelled, "the ring timeout is cancelled")
        XCTAssertTrue(provider.ends.isEmpty)
        XCTAssertTrue(screens.isEmpty, "answered on the lock screen: no app screen yet")

        media.connect()
        XCTAssertTrue(provider.ends.isEmpty)
        _ = uuid
    }

    func testAnAudioCallStartsOnTheEarpiece() throws {
        _ = try answeredCameraCall(hasVideo: false)
        XCTAssertEqual(audio.events, [.prepare(hasVideo: false)])
    }

    func testACameraCallIsNotHandedOffWhenTheAppComesToTheFront() throws {
        let (uuid, _) = try answeredCameraCall()

        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertTrue(provider.ends.isEmpty)
        XCTAssertEqual(screens.count, 1, "the call screen is shown instead")

        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertEqual(screens.count, 1, "and only once")
        _ = uuid
    }

    func testACameraCallAnsweredInTheForegroundShowsItsScreenAtOnce() throws {
        isAppActive = true
        _ = try answeredCameraCall()
        XCTAssertEqual(screens.count, 1)
        XCTAssertTrue(provider.ends.isEmpty)
    }

    func testMutingReachesTheCamera() throws {
        let (uuid, media) = try answeredCameraCall()
        controller.provider(cxProvider, perform: CXSetMutedCallAction(call: uuid, muted: true))
        XCTAssertTrue(media.isMuted)
        controller.provider(cxProvider, perform: CXSetMutedCallAction(call: uuid, muted: false))
        XCTAssertFalse(media.isMuted)
    }

    func testHangingUpACameraCall() throws {
        let (uuid, media) = try answeredCameraCall()
        media.connect()

        controller.provider(cxProvider, perform: CXEndCallAction(call: uuid))

        XCTAssertEqual(sentActions, [.answer, .hangUp])
        XCTAssertTrue(media.isStopped)
        XCTAssertEqual(audio.events.last, .reset)
        XCTAssertTrue(provider.ends.isEmpty, "CallKit ended it itself")
    }

    func testALostCameraEndsTheCallAsFailed() throws {
        let (uuid, media) = try answeredCameraCall()
        media.connect()

        media.end(.lost)

        XCTAssertEqual(provider.ends, [.init(uuid: uuid, reason: .failed)])
        XCTAssertEqual(sentActions, [.answer, .failed])
        XCTAssertTrue(media.isStopped)
        XCTAssertEqual(audio.events.last, .reset)
    }

    func testACameraThatNeverConnectsEndsTheCallAsFailed() throws {
        let (uuid, media) = try answeredCameraCall()
        media.end(.failedToConnect)
        XCTAssertEqual(provider.ends, [.init(uuid: uuid, reason: .failed)])
        XCTAssertEqual(sentActions, [.answer, .failed])
    }

    func testClearNotificationEndsAnAnsweredCameraCall() throws {
        let (uuid, media) = try answeredCameraCall()
        media.connect()

        controller.end(end("door"))

        XCTAssertEqual(provider.ends, [.init(uuid: uuid, reason: .remoteEnded)])
        XCTAssertTrue(media.isStopped)
        XCTAssertEqual(sentActions, [.answer], "Home Assistant ended it: no event back")
    }

    func testANewCallIsBusyDuringACameraCall() throws {
        _ = try answeredCameraCall()
        _ = ring(request(tag: "other"))
        XCTAssertEqual(sentActions, [.answer, .busy])
        XCTAssertEqual(provider.reports.count, 1)
    }

    func testResetStopsTheCamera() throws {
        let (_, media) = try answeredCameraCall()
        controller.providerDidReset(cxProvider)
        XCTAssertTrue(media.isStopped)
        XCTAssertEqual(audio.events.last, .reset)
    }

    func testACameraCallWhoseServerIsGoneOpensItsPage() throws {
        hasMediaServer = false
        let uuid = try XCTUnwrap(ring(cameraCall()))
        controller.provider(cxProvider, perform: CXAnswerCallAction(call: uuid))
        XCTAssertEqual(opened.map(\.tag), ["door"])
        XCTAssertTrue(audio.events.isEmpty)
    }

    // MARK: - Audio session

    func testTheAudioSessionIsHandedToWebRTCOnlyForCameraCalls() throws {
        let session = AVAudioSession.sharedInstance()
        let ringOnly = try XCTUnwrap(ring(request()))
        controller.provider(cxProvider, perform: CXAnswerCallAction(call: ringOnly))
        controller.provider(cxProvider, didActivate: session)
        controller.provider(cxProvider, didDeactivate: session)
        XCTAssertTrue(audio.events.isEmpty)
        controller.provider(cxProvider, perform: CXEndCallAction(call: ringOnly))

        let (uuid, _) = try answeredCameraCall()
        controller.provider(cxProvider, didActivate: session)
        controller.provider(cxProvider, perform: CXEndCallAction(call: uuid))
        // CallKit deactivates the session after the call is gone.
        controller.provider(cxProvider, didDeactivate: session)
        XCTAssertEqual(audio.events, [.prepare(hasVideo: true), .activate, .reset, .deactivate])
    }

    // MARK: - Answered from the notification

    func testAnsweringACameraCallFromItsNotificationConnectsIt() throws {
        isAppActive = true
        XCTAssertTrue(controller.answer(fromNotification: cameraCall()))
        settle()

        let uuid = try XCTUnwrap(provider.reports.last?.uuid)
        let answer = try XCTUnwrap(transactions.actions.first as? CXAnswerCallAction)
        XCTAssertEqual(answer.callUUID, uuid)

        // CallKit performs the answer it was asked for.
        controller.provider(cxProvider, perform: CXAnswerCallAction(call: uuid))
        XCTAssertEqual(medias.count, 1)
        XCTAssertEqual(medias[0].startCount, 1)
        XCTAssertEqual(screens.count, 1)
        XCTAssertTrue(sent.isEmpty, "the notification action already sent CALL_ANSWER")
    }

    func testOnlyCameraCallsAreConnectedFromTheirNotification() {
        XCTAssertFalse(controller.answer(fromNotification: request()))
        XCTAssertTrue(provider.reports.isEmpty)
    }

    func testAnsweringFromTheNotificationDuringAnotherCallOpensThePage() {
        _ = ring(request(tag: "first"))
        XCTAssertFalse(controller.answer(fromNotification: cameraCall()))
        XCTAssertEqual(provider.reports.count, 1)
    }

    func testWhenCallKitWillNotAnswerThePageOpens() throws {
        transactions.error = NSError(domain: "test", code: 1)
        XCTAssertTrue(controller.answer(fromNotification: cameraCall()))
        settle()
        settle()

        let uuid = try XCTUnwrap(provider.reports.last?.uuid)
        XCTAssertEqual(provider.ends, [.init(uuid: uuid, reason: .failed)])
        XCTAssertEqual(opened.map(\.tag), ["door"])
        XCTAssertTrue(sent.isEmpty)
    }

    func testWhenCallKitCannotReportAnAnsweredCallThePageOpens() {
        provider.reportError = CXErrorCodeIncomingCallError(.unknown)
        XCTAssertTrue(controller.answer(fromNotification: cameraCall()))
        settle()
        XCTAssertEqual(opened.map(\.tag), ["door"])
        XCTAssertTrue(fallbacks.isEmpty, "no second notification for a call the user answered")
    }

    // MARK: - Call screen

    @MainActor
    func testTheScreenButtonsGoThroughCallKit() throws {
        isAppActive = true
        let (uuid, _) = try answeredCameraCall()
        let screen = try XCTUnwrap(screens.first)

        screen.toggleMuted()
        let mute = try XCTUnwrap(transactions.actions.last as? CXSetMutedCallAction)
        XCTAssertEqual(mute.callUUID, uuid)
        XCTAssertTrue(mute.isMuted)

        screen.hangUp()
        let hangUp = try XCTUnwrap(transactions.actions.last as? CXEndCallAction)
        XCTAssertEqual(hangUp.callUUID, uuid)
    }

    @MainActor
    func testTheSpeakerButtonSwitchesTheRoute() throws {
        isAppActive = true
        _ = try answeredCameraCall()
        let screen = try XCTUnwrap(screens.first)

        screen.toggleSpeaker()

        XCTAssertEqual(audio.events.last, .speaker(true))
        XCTAssertTrue(screen.isSpeakerEnabled)
    }

    @MainActor
    func testTheScreenFollowsTheCall() throws {
        isAppActive = true
        let (_, media) = try answeredCameraCall()
        let screen = try XCTUnwrap(screens.first)
        XCTAssertEqual(screen.callerName, "Front door")
        XCTAssertTrue(screen.hasVideo)
        XCTAssertEqual(screen.status, .connecting)

        media.connect(microphone: false)
        XCTAssertEqual(screen.status, .connected)
        XCTAssertFalse(screen.isMicrophoneAvailable, "listen-only")

        media.isMicrophoneAvailable = true
        media.setMuted(true)
        XCTAssertTrue(screen.isMicrophoneAvailable)
        XCTAssertTrue(screen.isMuted)

        var dismissed = false
        screen.onDismiss = { dismissed = true }
        media.end(.lost)
        XCTAssertEqual(screen.status, .ended)
        XCTAssertTrue(dismissed)
    }

    @MainActor
    func testTheScreenDrawsTheCamerasVideo() throws {
        isAppActive = true
        let (_, media) = try answeredCameraCall()
        let renderer = RTCMTLVideoView(frame: .zero)
        try XCTUnwrap(screens.first).attach(renderer: renderer)
        XCTAssertTrue(media.renderer === renderer)
    }

    func testFallbackNotificationOfACameraCallShowsTheCamera() {
        let content = IncomingCallController.fallbackRequest(for: cameraCall()).content
        XCTAssertEqual(content.userInfo["entity_id"] as? String, "camera.front_door")
        let homeassistant = content.userInfo["homeassistant"] as? [String: Any]
        XCTAssertEqual(homeassistant?["entity_id"] as? String, "camera.front_door", "read back on Answer")
        let answered = try? IncomingCallRequest.parse(userInfo: content.userInfo, allowNotification: true).get()
        XCTAssertEqual(answered?.cameraEntityID, "camera.front_door", "answering the notification connects it")
    }

    // MARK: - Default dependencies

    func testActionInfoSendsTheCallsActionData() {
        let info = IncomingCallController.actionInfo(.answer, for: request())
        XCTAssertEqual(info.identifier, "CALL_ANSWER")
        XCTAssertNil(info.category)
        XCTAssertEqual(info.actionData as? NSDictionary, ["tag": "visio", "room": "salon"] as NSDictionary)
    }

    func testFallbackNotification() throws {
        let fallback = IncomingCallController.fallbackRequest(for: request())
        XCTAssertEqual(fallback.identifier, "visio", "identified by the tag, so clear_notification removes it")
        XCTAssertNil(fallback.trigger)

        let content = fallback.content
        XCTAssertEqual(content.title, "Papa")
        XCTAssertEqual(content.body, L10n.IncomingCall.video)
        XCTAssertEqual(content.interruptionLevel, .timeSensitive)
        XCTAssertEqual(content.categoryIdentifier, "DYNAMIC")
        XCTAssertNotNil(content.sound)
        XCTAssertEqual(content.userInfo["webhook_id"] as? String, "server")

        let actions = try XCTUnwrap(content.userInfo["actions"] as? [[String: Any]])
        XCTAssertEqual(actions.compactMap { $0["action"] as? String }, ["CALL_ANSWER", "CALL_DECLINE"])
        XCTAssertTrue(actions.allSatisfy { $0["uri"] == nil }, "the app opens the validated page itself")

        let homeassistant = try XCTUnwrap(content.userInfo["homeassistant"] as? [String: Any])
        XCTAssertEqual(homeassistant[IncomingCallRequest.notificationMarker] as? Bool, true)
        XCTAssertEqual(homeassistant["url"] as? String, "/visio")
        XCTAssertEqual(homeassistant["room"] as? String, "salon")
        XCTAssertTrue(IncomingCallRequest.isIncomingCallNotification(userInfo: content.userInfo))
        XCTAssertFalse(IncomingCallRequest.isIncomingCall(userInfo: content.userInfo), "never rings again")
    }

    func testFallbackNotificationForAnAudioCall() {
        let content = IncomingCallController.fallbackRequest(for: request(hasVideo: false)).content
        XCTAssertEqual(content.body, L10n.IncomingCall.audio)
    }
}
