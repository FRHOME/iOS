import Foundation
import Shared
import SwiftUI
import UIKit

/// Puts the call screen in front of whatever the app shows, and takes it down when the call ends.
enum IncomingCallScreenPresenter {
    /// Call on the main queue.
    static func present(_ model: IncomingCallScreenModel) {
        Current.sceneManager.appCoordinator.done { coordinator in
            // Anything already in front (settings, a camera) is cleared first, so the call is never hidden.
            coordinator.dismissPresentedContent {
                // Both callbacks run on the main queue.
                MainActor.assumeIsolated {
                    show(model, on: coordinator)
                }
            }
        }
    }

    @MainActor
    private static func show(_ model: IncomingCallScreenModel, on coordinator: AppCoordinator) {
        guard model.status != .ended else { return }
        let controller = UIHostingController(rootView: IncomingCallView(model: model))
        controller.modalPresentationStyle = .fullScreen
        controller.modalTransitionStyle = .crossDissolve
        model.onDismiss = { [weak controller] in
            controller?.presentingViewController?.dismiss(animated: true)
        }
        coordinator.present(controller, animated: true, completion: nil)
    }
}
