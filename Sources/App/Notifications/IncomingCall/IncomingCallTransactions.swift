import CallKit
import Foundation

/// The part of `CXCallController` that `IncomingCallController` uses, so tests can stand in for CallKit.
///
/// The app asks CallKit for an action rather than acting itself whenever the user acts in the app (mute, hang up
/// on the call screen, Answer on a notification): CallKit then performs it through the same `CXProviderDelegate`
/// methods as the system's in-call screen, CarPlay and a headset do.
protocol IncomingCallTransactions: AnyObject {
    func request(_ transaction: CXTransaction, completion: @escaping (Error?) -> Void)
}

extension CXCallController: IncomingCallTransactions {}
