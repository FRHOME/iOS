import Foundation

/// What happened to an incoming call, sent back to Home Assistant as a `mobile_app_notification_action` event.
///
/// The same identifiers name the Answer and Decline actions of the notification shown when a call does not ring
/// through CallKit, so an automation handles both the same way, reading the call from `action_data.tag`.
public enum IncomingCallAction: String, CaseIterable {
    /// The call was answered.
    case answer = "CALL_ANSWER"
    /// The call was declined.
    case decline = "CALL_DECLINE"
    /// Nobody answered before the timeout.
    case missed = "CALL_MISSED"
    /// Another call was already ringing or in progress.
    case busy = "CALL_BUSY"
    /// The user hung up a call that was carrying its camera's audio. Sent only for calls with an `entity_id`: a
    /// call without one hands over to its page when answered, and the page decides when the conversation ends.
    case hangUp = "CALL_HANGUP"
    /// The call was answered, but its camera's audio could not be connected, or the connection was lost.
    case failed = "CALL_FAILED"
}
