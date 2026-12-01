import Foundation

/// Why an answered call's media ended without being asked to.
enum IncomingCallMediaEnd: Equatable {
    /// The camera's stream never connected: the server was unreachable, refused the stream or timed out.
    case failedToConnect
    /// The stream was connected, then lost.
    case lost
}
