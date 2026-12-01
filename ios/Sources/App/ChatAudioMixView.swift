#if os(iOS)
import SwiftUI

struct ChatAudioMixCard: View {
    @ObservedObject var audio: ChatAudioMix
    let localizer: AppLocalizer
    let colors: ChatAttachmentColors
    let share: (ChatAudioMix.Share) -> Void

    var body: some View {
        if audio.state == .mixing || audio.result != nil || audio.error != nil {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: localizer.text(.chatAudioMixResult)).font(.headline)
                Text(verbatim: localizer.text(.chatAudioMixPrivacy)).font(.footnote).foregroundStyle(colors.secondaryInk)
                if audio.state == .mixing {
                    ProgressView(localizer.text(.audioMixWorking))
                    Button(localizer.text(.audioSpeechCancel)) { audio.cancel() }
                        .accessibilityIdentifier("chat.audioMix.cancel")
                }
                if audio.result != nil {
                    VStack(alignment: .leading) {
                        HStack {
                            Button(localizer.text(.audioSpeechPlay)) { audio.play() }
                                .accessibilityIdentifier("chat.audioMix.play")
                            Button(localizer.text(.audioSpeechStop)) { audio.stopPlayback() }
                                .accessibilityIdentifier("chat.audioMix.stop")
                        }
                        HStack {
                            Button(localizer.text(.audioSpeechShare)) {
                                if let target = audio.beginShare() { share(target) }
                            }.accessibilityIdentifier("chat.audioMix.share")
                            Button(localizer.text(.chatFileRemove)) { audio.cancel() }
                                .accessibilityIdentifier("chat.audioMix.remove")
                        }
                    }.buttonStyle(.bordered)
                }
                if let error = audio.error { Text(verbatim: localizer.text(error)).foregroundStyle(.red) }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(colors.surface, in: RoundedRectangle(cornerRadius: 14))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("chat.audioMix.card")
        }
    }
}
#endif
