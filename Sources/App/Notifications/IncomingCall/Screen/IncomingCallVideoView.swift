import SwiftUI
import WebRTC

/// Draws an answered call's camera video, handing its renderer over once created.
struct IncomingCallVideoView: UIViewRepresentable {
    let onRendererCreated: @MainActor (RTCVideoRenderer) -> Void

    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView(frame: .zero)
        view.videoContentMode = .scaleAspectFit
        view.backgroundColor = .black
        onRendererCreated(view)
        return view
    }

    func updateUIView(_ uiView: RTCMTLVideoView, context: Context) {}
}

#Preview {
    IncomingCallVideoView(onRendererCreated: { _ in })
        .ignoresSafeArea()
}
