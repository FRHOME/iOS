import CallKit
import Foundation
@testable import HomeAssistant

/// Stands in for `CXCallController`: records the actions the controller asks CallKit for, and answers them with
/// `error`.
final class FakeIncomingCallTransactions: IncomingCallTransactions {
    var error: Error?
    private(set) var actions = [CXAction]()

    func request(_ transaction: CXTransaction, completion: @escaping (Error?) -> Void) {
        actions.append(contentsOf: transaction.actions)
        completion(error)
    }
}
