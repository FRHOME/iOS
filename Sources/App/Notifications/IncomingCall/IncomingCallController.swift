import AVFoundation
import CallKit
import Foundation
import PromiseKit
import SFSafeSymbols
import Shared
import UIKit
import UserNotifications

/// Rings `incoming_call` notifications through CallKit, carries the answered call, and reports what the user did
/// back to Home Assistant.
///
/// What answering does depends on the call:
///
/// - **With `entity_id`** (a camera), the call is a real call. Answering connects that camera's WebRTC stream
///   (`IncomingCallMediaSession`) inside the audio session CallKit activates for the call
///   (`IncomingCallAudioSession`): the camera's audio plays on the earpiece, the speaker, a Bluetooth headset or
///   in CarPlay, and the microphone reaches the camera when it supports two-way audio. Mute and End work from the
///   lock screen, CarPlay, the Apple Watch and headset buttons. When the app is in front, it shows the call screen
///   (`IncomingCallView`) with the camera's video.
/// - **Without**, the call only rings: answering opens the page it names (`url`), then hands the audio over to it
///   by ending the CallKit call once the app is in front.
///
/// What happens to a call, and the `mobile_app_notification_action` event Home Assistant receives for it, with
/// the call's `action_data` (its tag included):
///
/// | The user…                         | Event           | CallKit call                                       |
/// |-----------------------------------|-----------------|----------------------------------------------------|
/// | answers                           | `CALL_ANSWER`   | connected (camera), or handed off to the page      |
/// | hangs up a connected camera call  | `CALL_HANGUP`   | ended                                              |
/// | answers, but the camera fails     | `CALL_FAILED`   | ended as failed                                    |
/// | declines                          | `CALL_DECLINE`  | ended                                              |
/// | lets it ring for `timeout`        | `CALL_MISSED`   | ended as unanswered                                |
/// | is already in a call              | `CALL_BUSY`     | ended right away                                   |
/// | has Focus or blocks it (iOS)      | `CALL_MISSED`   | never shown                                        |
///
/// Home Assistant ends a call with `clear_notification` and the call's tag, ringing or answered (the caller hung
/// up, or the call was answered on another device); no event is sent for that. Only a request from the call's own
/// server, made after the call started ringing, ends it (`IncomingCallEndRequest`).
///
/// When CallKit cannot report a call, it is shown as a time-sensitive notification with the same Answer and
/// Decline actions, which send the same events. Answering a camera call from that notification still connects it
/// through CallKit (`answer(fromNotification:)`).
///
/// Everything here runs on the main queue: CallKit's delegate queue, report completions, media callbacks and
/// timers included.
final class IncomingCallController: NSObject {
    /// How long an answered call stays on the in-call screen while the user has not opened the app.
    static let handOffTimeout: TimeInterval = 60

    typealias Schedule = (_ delay: TimeInterval, _ work: DispatchWorkItem) -> Void

    private struct Call {
        enum State {
            /// Reported to CallKit, which has not answered yet. Ending it now ends it as soon as CallKit answers.
            case reporting
            case ringing
            case answered
        }

        let uuid: UUID
        let request: IncomingCallRequest
        let startedAt: Date
        var state: State
        var timer: DispatchWorkItem?
        /// Answered as soon as CallKit has it: the user already answered the call's notification.
        var answersWhenReported = false
        /// The camera's audio and video, once a call with `entity_id` is answered.
        var media: IncomingCallMedia?
        /// The in-app call screen, while it is shown.
        var screen: IncomingCallScreenModel?
    }

    private let provider: IncomingCallProvider
    private let transactions: IncomingCallTransactions
    private let audio: IncomingCallAudioSession
    private let makeMedia: (IncomingCallRequest) -> IncomingCallMedia?
    private let presentScreen: (IncomingCallScreenModel) -> Void
    private let sendAction: (IncomingCallAction, IncomingCallRequest) -> Void
    private let openPage: (IncomingCallRequest) -> Void
    private let postFallback: (IncomingCallRequest) -> Void
    private let isAppActive: () -> Bool
    private let schedule: Schedule
    private let now: () -> Date
    private let drainEndRequests: () -> [IncomingCallEndRequest]

    private var calls = [UUID: Call]()
    /// Whether CallKit's activation of the audio session was handed to `audio`, so its deactivation is too.
    private var isMediaAudioActive = false
    private var observers = [NSObjectProtocol]()

    init(
        provider: IncomingCallProvider = CXProvider(configuration: IncomingCallController.configuration),
        transactions: IncomingCallTransactions = CXCallController(),
        audio: IncomingCallAudioSession = IncomingCallWebRTCAudioSession(),
        makeMedia: @escaping (IncomingCallRequest) -> IncomingCallMedia? = IncomingCallController.defaultMakeMedia,
        presentScreen: @escaping (IncomingCallScreenModel) -> Void = IncomingCallScreenPresenter.present,
        sendAction: @escaping (IncomingCallAction, IncomingCallRequest) -> Void = IncomingCallController.defaultSend,
        open: @escaping (IncomingCallRequest) -> Void = IncomingCallController.defaultOpen,
        postFallback: @escaping (IncomingCallRequest) -> Void = IncomingCallController.defaultPostFallback,
        isAppActive: @escaping () -> Bool = { UIApplication.shared.applicationState == .active },
        schedule: @escaping Schedule = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) },
        now: @escaping () -> Date = { Current.date() },
        drainEndRequests: @escaping () -> [IncomingCallEndRequest] = IncomingCallPendingEnd.drainAll
    ) {
        self.provider = provider
        self.transactions = transactions
        self.audio = audio
        self.makeMedia = makeMedia
        self.presentScreen = presentScreen
        self.sendAction = sendAction
        self.openPage = open
        self.postFallback = postFallback
        self.isAppActive = isAppActive
        self.schedule = schedule
        self.now = now
        self.drainEndRequests = drainEndRequests
        super.init()

        provider.setDelegate(self, queue: nil)

        observers.append(NotificationCenter.default.addObserver(
            forName: IncomingCallPendingEnd.didRequestEnd,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let endRequest = note.object as? IncomingCallEndRequest else { return }
            self?.end(endRequest)
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.didBecomeActive()
        })

        let callback: CFNotificationCallback = { _, observer, _, _, _ in
            // A C callback can't capture self; re-derive it (see LiveActivityPendingEndObserver).
            guard let observer else { return }
            let controller = Unmanaged<IncomingCallController>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async { controller.drainPendingEnds() }
        }
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            callback,
            IncomingCallPendingEnd.darwinNotificationName as CFString,
            nil,
            .coalesce
        )
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            nil,
            nil
        )
    }

    static var configuration: CXProviderConfiguration {
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = true
        configuration.maximumCallGroups = 1
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportedHandleTypes = [.generic]
        // These are not phone calls: they have no number to call back, so keep them out of the Phone app.
        configuration.includesCallsInRecents = false
        configuration.iconTemplateImageData = UIImage(systemSymbol: .houseFill).pngData()
        return configuration
    }

    // MARK: - Ringing

    /// Rings a call. Call it on the main queue.
    ///
    /// - Parameter mustReport: set when the app was launched by `NEAppPushProvider.reportIncomingCall`. iOS
    ///   requires such a launch to report a call to CallKit, so even a call that cannot ring is reported and
    ///   ended at once instead of being skipped.
    func report(_ request: IncomingCallRequest, mustReport: Bool = false) {
        report(request, mustReport: mustReport, answersWhenReported: false)
    }

    /// Handles the Answer action of a camera call that was shown as a notification (`fallbackRequest(for:)`), with
    /// the app now in front: the call is reported to CallKit and answered right away, so it is carried exactly as
    /// if it had rung. `CALL_ANSWER` was already sent with the notification action, so it is not sent again.
    ///
    /// - Returns: `false` when the call is not one to connect here (no camera, or another call in progress); the
    ///   caller then opens its page as for any notification.
    func answer(fromNotification request: IncomingCallRequest) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard request.carriesMedia, calls.isEmpty else { return false }
        Current.Log.info("incoming call \(request.tag) answered from its notification, connecting it")
        report(request, mustReport: false, answersWhenReported: true)
        return true
    }

    private func report(_ request: IncomingCallRequest, mustReport: Bool, answersWhenReported: Bool) {
        dispatchPrecondition(condition: .onQueue(.main))

        // A call still being reported counts: it is already on its way to the screen.
        let isAlreadyRinging = calls.values.contains { $0.request.tag == request.tag }
        let isBusy = !calls.isEmpty

        if !mustReport, isAlreadyRinging {
            Current.Log.info("incoming call \(request.tag) is already ringing")
            return
        }
        if !mustReport, isBusy {
            Current.Log.info("busy, not ringing incoming call \(request.tag)")
            sendAction(.busy, request)
            return
        }

        let uuid = UUID()
        if !isBusy {
            // Reserved before CallKit answers, so a second delivery, a clear or a reset in the meantime sees it.
            calls[uuid] = Call(
                uuid: uuid,
                request: request,
                startedAt: now(),
                state: .reporting,
                answersWhenReported: answersWhenReported
            )
        }

        provider.reportNewIncomingCall(with: uuid, update: Self.update(for: request)) { [weak self] error in
            DispatchQueue.main.async {
                self?.didReport(
                    uuid: uuid,
                    request: request,
                    error: error,
                    isBusy: isBusy,
                    answersWhenReported: answersWhenReported
                )
            }
        }
    }

    /// Satisfies a launch by `NEAppPushProvider.reportIncomingCall` whose payload is not a valid call: iOS still
    /// requires a call to be reported, so one is, and ended immediately.
    func reportInvalidCall() {
        let uuid = UUID()
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: "Home Assistant")
        update.localizedCallerName = "Home Assistant"
        provider.reportNewIncomingCall(with: uuid, update: update) { [provider] error in
            guard error == nil else { return }
            provider.reportCall(with: uuid, endedAt: nil, reason: .failed)
        }
    }

    private func didReport(
        uuid: UUID,
        request: IncomingCallRequest,
        error: Error?,
        isBusy: Bool,
        answersWhenReported: Bool
    ) {
        if let error {
            calls[uuid] = nil
            if answersWhenReported {
                // The user answered and is looking at the app: give them the page rather than nothing.
                Current.Log.error("could not report answered call \(request.tag), opening its page: \(error)")
                openPage(request)
                return
            }
            switch (error as? CXErrorCodeIncomingCallError)?.code {
            case .filteredByDoNotDisturb, .filteredByBlockList:
                // The user asked not to be disturbed: no ringing, and no notification around it either.
                Current.Log.info("incoming call \(request.tag) filtered by the system")
                sendAction(.missed, request)
            default:
                Current.Log.error("could not report incoming call \(request.tag): \(error)")
                postFallback(request)
            }
            return
        }

        if isBusy {
            provider.reportCall(with: uuid, endedAt: nil, reason: .unanswered)
            sendAction(.busy, request)
            return
        }

        guard var call = calls[uuid] else {
            // Ended (or reset) while CallKit was still reporting it.
            Current.Log.info("incoming call \(request.tag) ended before it rang")
            provider.reportCall(with: uuid, endedAt: nil, reason: .remoteEnded)
            return
        }

        let timer = DispatchWorkItem { [weak self] in self?.didTimeOut(uuid: uuid) }
        call.state = .ringing
        call.timer = timer
        calls[uuid] = call
        schedule(request.timeout, timer)

        // A clear may have been queued while iOS was still launching the app, before anything listened for it.
        drainPendingEnds()

        if answersWhenReported, calls[uuid] != nil {
            requestAction(CXAnswerCallAction(call: uuid))
        }
    }

    private func didTimeOut(uuid: UUID) {
        guard let call = calls[uuid] else { return }
        calls[uuid] = nil
        let isAnswered = call.state == .answered
        provider.reportCall(with: uuid, endedAt: nil, reason: isAnswered ? .remoteEnded : .unanswered)
        if !isAnswered {
            sendAction(.missed, call.request)
        }
    }

    // MARK: - Ending

    /// Stops the call this request is about, if it is ringing or waiting for the app. Sends no event.
    func end(_ endRequest: IncomingCallEndRequest) {
        for call in calls.values where endRequest.ends(
            tag: call.request.tag,
            webhookID: call.request.webhookID,
            startedAt: call.startedAt
        ) {
            if call.state == .reporting {
                // `didReport` ends it once CallKit has it.
                calls[call.uuid] = nil
            } else {
                finish(call, reason: .remoteEnded)
            }
        }
    }

    func drainPendingEnds() {
        drainEndRequests().forEach(end(_:))
    }

    private func didBecomeActive() {
        drainPendingEnds()
        for call in calls.values where call.state == .answered {
            if call.media != nil {
                showScreen(uuid: call.uuid)
            } else {
                // The page is in front now: hand the audio session over to it.
                finish(call, reason: .remoteEnded)
            }
        }
    }

    /// Ends a call that CallKit still has.
    private func finish(_ call: Call, reason: CXCallEndedReason) {
        tearDown(call)
        provider.reportCall(with: call.uuid, endedAt: nil, reason: reason)
    }

    /// Forgets a call, stopping its timer, its media and its screen.
    private func tearDown(_ call: Call) {
        // `call` may be a copy from before the media or the screen were added.
        let call = calls[call.uuid] ?? call
        call.timer?.cancel()
        calls[call.uuid] = nil
        if let media = call.media {
            media.stop()
            audio.reset()
        }
        if let screen = call.screen {
            MainActor.assumeIsolated { screen.end() }
        }
    }

    // MARK: - Answered calls with a camera

    private func connectMedia(_ media: IncomingCallMedia, for uuid: UUID) {
        media.onConnected = { [weak self] in self?.mediaDidConnect(uuid: uuid) }
        media.onChange = { [weak self] in self?.refreshScreen(uuid: uuid) }
        media.onEnd = { [weak self] reason in self?.mediaDidEnd(uuid: uuid, reason: reason) }
        media.start()
    }

    private func mediaDidConnect(uuid: UUID) {
        guard let call = calls[uuid] else { return }
        Current.Log.info("incoming call \(call.request.tag) is connected")
        refreshScreen(uuid: uuid)
    }

    private func mediaDidEnd(uuid: UUID, reason: IncomingCallMediaEnd) {
        guard let call = calls[uuid] else { return }
        Current.Log.error("incoming call \(call.request.tag) lost its camera: \(reason)")
        sendAction(.failed, call.request)
        finish(call, reason: .failed)
    }

    private func showScreen(uuid: UUID) {
        guard var call = calls[uuid], let media = call.media, call.screen == nil else { return }
        let screen = MainActor.assumeIsolated {
            IncomingCallScreenModel(callerName: Self.displayName(for: call.request), hasVideo: call.request.hasVideo)
        }
        MainActor.assumeIsolated {
            screen.onSetMuted = { [weak self] muted in
                self?.requestAction(CXSetMutedCallAction(call: uuid, muted: muted))
            }
            screen.onSetSpeakerEnabled = { [weak self] enabled in
                self?.audio.setSpeakerEnabled(enabled)
                self?.refreshScreen(uuid: uuid)
            }
            screen.onHangUp = { [weak self] in
                self?.requestAction(CXEndCallAction(call: uuid))
            }
            screen.onAttachRenderer = { [weak media] renderer in
                media?.attach(renderer: renderer)
            }
        }
        call.screen = screen
        calls[uuid] = call
        refreshScreen(uuid: uuid)
        presentScreen(screen)
    }

    private func refreshScreen(uuid: UUID) {
        guard let call = calls[uuid], let media = call.media, let screen = call.screen else { return }
        let isSpeakerEnabled = audio.isSpeakerEnabled
        MainActor.assumeIsolated {
            screen.status = media.isConnected ? .connected : .connecting
            screen.isMicrophoneAvailable = media.isMicrophoneAvailable
            screen.isMuted = media.isMuted
            screen.isSpeakerEnabled = isSpeakerEnabled
        }
    }

    /// Asks CallKit to perform an action the user took in the app, so every screen of the call agrees.
    private func requestAction(_ action: CXCallAction) {
        transactions.request(CXTransaction(action: action)) { [weak self] error in
            guard let error else { return }
            DispatchQueue.main.async {
                self?.actionWasRefused(action, error: error)
            }
        }
    }

    private func actionWasRefused(_ action: CXCallAction, error: Error) {
        Current.Log.error("CallKit refused \(type(of: action)) for an incoming call: \(error)")
        guard let call = calls[action.callUUID] else { return }
        switch action {
        case is CXAnswerCallAction where call.state == .ringing:
            // Answered from its notification, yet CallKit would not answer it: open the page instead.
            finish(call, reason: .failed)
            openPage(call.request)
        case is CXEndCallAction:
            // The user hung up: the call ends, whatever CallKit thinks.
            if call.media != nil, call.state == .answered {
                sendAction(.hangUp, call.request)
            }
            finish(call, reason: .remoteEnded)
        default:
            break
        }
    }

    private static func update(for request: IncomingCallRequest) -> CXCallUpdate {
        let name = displayName(for: request)
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: name)
        update.localizedCallerName = name
        update.hasVideo = request.hasVideo
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        return update
    }
}

// MARK: - CXProviderDelegate

extension IncomingCallController: CXProviderDelegate {
    func providerDidReset(_ provider: CXProvider) {
        Current.Log.info("CallKit reset, dropping \(calls.count) incoming call(s)")
        calls.values.forEach(tearDown(_:))
        calls.removeAll()
        isMediaAudioActive = false
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        let uuid = action.callUUID
        guard var call = calls[uuid], call.state == .ringing else {
            action.fail()
            return
        }

        call.timer?.cancel()
        call.timer = nil
        call.state = .answered
        // Answered from its notification: that action already sent `CALL_ANSWER`.
        let sendsAnswer = !call.answersWhenReported

        if let media = makeMedia(call.request) {
            Current.Log.info("incoming call \(call.request.tag) answered, connecting its camera")
            // Before fulfilling: CallKit activates the audio session right after, and WebRTC must be waiting for it.
            audio.prepare(hasVideo: call.request.hasVideo)
            call.media = media
            calls[uuid] = call
            action.fulfill()
            if sendsAnswer {
                sendAction(.answer, call.request)
            }
            connectMedia(media, for: uuid)
            if isAppActive() {
                showScreen(uuid: uuid)
            }
            return
        }

        // Captures the id only: the call is a value, and the work item is stored back into it.
        let handOff = DispatchWorkItem { [weak self] in self?.didTimeOut(uuid: uuid) }
        call.timer = handOff
        calls[uuid] = call
        action.fulfill()

        if sendsAnswer {
            sendAction(.answer, call.request)
        }
        openPage(call.request)

        if isAppActive() {
            finish(call, reason: .remoteEnded)
        } else {
            schedule(Self.handOffTimeout, handOff)
        }
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        guard let call = calls[action.callUUID] else {
            action.fulfill()
            return
        }

        tearDown(call)
        action.fulfill()

        if call.state != .answered {
            sendAction(.decline, call.request)
        } else if call.media != nil {
            Current.Log.info("incoming call \(call.request.tag) hung up")
            sendAction(.hangUp, call.request)
        }
        // Hanging up a call without a camera only leaves the in-call screen; the page keeps the conversation.
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        // A call without a camera has no audio to mute; it is still accepted, so the in-call screen shows no error.
        calls[action.callUUID]?.media?.setMuted(action.isMuted)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        guard calls.values.contains(where: { $0.media != nil }) else { return }
        isMediaAudioActive = true
        audio.didActivate(audioSession)
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        guard isMediaAudioActive else { return }
        isMediaAudioActive = false
        audio.didDeactivate(audioSession)
    }

    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        action.fail()
    }

    func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) {
        action.fail()
    }
}

// MARK: - Default dependencies

extension IncomingCallController {
    static func server(for request: IncomingCallRequest) -> Server? {
        request.webhookID.flatMap { Current.servers.server(forWebhookID: $0) }
    }

    /// The camera stream of a call with `entity_id`, on the server that sent the call.
    static func defaultMakeMedia(_ request: IncomingCallRequest) -> IncomingCallMedia? {
        guard let cameraEntityID = request.cameraEntityID, let server = server(for: request) else { return nil }
        return IncomingCallMediaSession(server: server, cameraEntityID: cameraEntityID)
    }

    static func displayName(for request: IncomingCallRequest) -> String {
        request.caller ?? server(for: request)?.info.name ?? "Home Assistant"
    }

    /// The event for an action, as `defaultSend` sends it.
    static func actionInfo(
        _ action: IncomingCallAction,
        for request: IncomingCallRequest
    ) -> HomeAssistantAPI.PushActionInfo {
        HomeAssistantAPI.PushActionInfo(identifier: action.rawValue, actionData: request.actionData)
    }

    static func defaultSend(_ action: IncomingCallAction, for request: IncomingCallRequest) {
        guard let server = server(for: request), let api = Current.api(for: server) else {
            Current.Log.error("no server to send \(action.rawValue) for incoming call \(request.tag)")
            return
        }
        let info = actionInfo(action, for: request)
        Current.backgroundTask(withName: BackgroundTask.handlePushAction.rawValue) { _ in
            api.handlePushAction(for: info)
        }.catch { error in
            Current.Log.error("failed to send \(action.rawValue) for incoming call \(request.tag): \(error)")
        }
    }

    /// Opens the call's page in the app. Answering from the lock screen leaves the user on the in-call screen
    /// until they unlock and open the app, as for any CallKit app; the page is waiting for them then.
    static func defaultOpen(_ request: IncomingCallRequest) {
        guard let server = server(for: request) else { return }
        Current.sceneManager.appCoordinator.done { coordinator in
            if let url = request.url {
                // A path on this server, checked by `IncomingCallRequest`.
                coordinator.open(from: .notification, server: server, urlString: url, isComingFromAppIntent: false)
            } else {
                coordinator.open(server: server)
            }
        }
    }

    /// The notification shown when CallKit cannot report a call: the same Answer and Decline actions, marked as
    /// an incoming call so the app validates its page before opening it, and identified by the tag so
    /// `clear_notification` removes it.
    static func fallbackRequest(for request: IncomingCallRequest) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = displayName(for: request)
        content.body = request.hasVideo ? L10n.IncomingCall.video : L10n.IncomingCall.audio
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        // Shows the actions below through the notification content extension, like any notification's own.
        content.categoryIdentifier = "DYNAMIC"

        var homeassistant = request.actionData
        homeassistant[IncomingCallRequest.notificationMarker] = true
        if let url = request.url {
            homeassistant["url"] = url
        }
        if let cameraEntityID = request.cameraEntityID {
            // Read back by `answer(fromNotification:)` when the user answers.
            homeassistant["entity_id"] = cameraEntityID
        }

        var userInfo: [AnyHashable: Any] = [
            "homeassistant": homeassistant,
            "actions": [
                [
                    "action": IncomingCallAction.answer.rawValue,
                    "title": L10n.IncomingCall.Action.answer,
                    "activationMode": "foreground",
                    "icon": "sfsymbols:phone.fill",
                ],
                [
                    "action": IncomingCallAction.decline.rawValue,
                    "title": L10n.IncomingCall.Action.decline,
                    "destructive": true,
                    "icon": "sfsymbols:phone.down.fill",
                ],
            ],
        ]
        if let webhookID = request.webhookID {
            userInfo["webhook_id"] = webhookID
        }
        if let cameraEntityID = request.cameraEntityID {
            // Shows the camera live when the notification is expanded, like any notification with `entity_id`.
            userInfo["entity_id"] = cameraEntityID
        }
        content.userInfo = userInfo

        return UNNotificationRequest(identifier: request.tag, content: content, trigger: nil)
    }

    static func defaultPostFallback(_ request: IncomingCallRequest) {
        UNUserNotificationCenter.current().add(fallbackRequest(for: request)) { error in
            if let error {
                Current.Log.error("failed to show incoming call \(request.tag) as a notification: \(error)")
            }
        }
    }
}
