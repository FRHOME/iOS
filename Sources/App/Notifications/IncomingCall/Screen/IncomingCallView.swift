import SFSafeSymbols
import Shared
import SwiftUI

/// The in-app screen of an answered call that carries its camera's audio: the camera's video for a video call,
/// and the controls of the call. It is shown whenever the app is in front during such a call; the system's in-call
/// screen, CarPlay and the Apple Watch keep working without it.
struct IncomingCallView: View {
    @ObservedObject var model: IncomingCallScreenModel

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if model.hasVideo {
                IncomingCallVideoView(onRendererCreated: model.attach(renderer:))
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
            } else {
                Image(systemSymbol: .personCropCircleFill)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 120, height: 120)
                    .foregroundStyle(.white.opacity(0.6))
                    .accessibilityHidden(true)
            }

            VStack(spacing: DesignSystem.Spaces.one) {
                Text(model.callerName)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Group {
                    if model.status == .connecting {
                        Text(L10n.IncomingCall.Screen.connecting)
                    } else if !model.isMicrophoneAvailable {
                        Text(L10n.IncomingCall.Screen.listenOnly)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.8))

                Spacer()

                HStack(spacing: DesignSystem.Spaces.four) {
                    Button(action: model.toggleMuted) {
                        Image(systemSymbol: model.isMuted ? .micSlashFill : .micFill)
                            .font(.title2)
                            .frame(width: 64, height: 64)
                            .background(Circle().fill(.white.opacity(model.isMuted ? 0.9 : 0.2)))
                            .foregroundStyle(model.isMuted ? .black : .white)
                    }
                    .disabled(!model.isMicrophoneAvailable)
                    .opacity(model.isMicrophoneAvailable ? 1 : 0.4)
                    .accessibilityLabel(model.isMuted ? L10n.IncomingCall.Screen.unmute : L10n.IncomingCall.Screen.mute)

                    Button(action: model.toggleSpeaker) {
                        Image(systemSymbol: .speakerWave2Fill)
                            .font(.title2)
                            .frame(width: 64, height: 64)
                            .background(Circle().fill(.white.opacity(model.isSpeakerEnabled ? 0.9 : 0.2)))
                            .foregroundStyle(model.isSpeakerEnabled ? .black : .white)
                    }
                    .accessibilityLabel(L10n.IncomingCall.Screen.speaker)
                    .accessibilityAddTraits(model.isSpeakerEnabled ? .isSelected : [])

                    Button(action: model.hangUp) {
                        Image(systemSymbol: .phoneDownFill)
                            .font(.title2)
                            .frame(width: 64, height: 64)
                            .background(Circle().fill(.red))
                            .foregroundStyle(.white)
                    }
                    .accessibilityLabel(L10n.IncomingCall.Screen.endCall)
                }
            }
            .padding(.top, DesignSystem.Spaces.four)
            .padding(.bottom, DesignSystem.Spaces.six)
            .padding(.horizontal, DesignSystem.Spaces.two)
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(model.hasVideo)
    }
}

#Preview("Audio call, two-way") {
    let model = IncomingCallScreenModel(callerName: "Front door", hasVideo: false)
    model.status = .connected
    model.isMicrophoneAvailable = true
    return IncomingCallView(model: model)
}

#Preview("Video call, listen-only") {
    let model = IncomingCallScreenModel(callerName: "Front door", hasVideo: true)
    model.status = .connected
    return IncomingCallView(model: model)
}

#Preview("Connecting") {
    IncomingCallView(model: IncomingCallScreenModel(callerName: "Front door", hasVideo: false))
}
