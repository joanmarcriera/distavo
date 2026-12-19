import Foundation
import DistavoCore

// Naming a speaker from the transcript window (right-click on a speaker line): the hooks the viewer model gets.
// What is offered and what a name may be is `SpeakerNaming` (DistavoCore); the rename itself is the same
// `renameSpeakers` as Notes > Rename Speakers (scan lock, previous note kept); a voice is stored only through
// `rememberVoices`, which does nothing unless `voiceProfilesOn`, and only when the owner ticked it.
extension WatcherController {

    func transcriptNamingHooks() -> TranscriptNamingHooks {
        TranscriptNamingHooks(
            noteOwner: { [weak self] in self?.config.noteOwner ?? "" },
            voiceProfilesOn: { [weak self] in self?.voiceProfilesOn ?? false },
            rename: { [weak self] base, mapping in await self?.renameSpeakers(base: base, mapping: mapping) },
            remember: { [weak self] base, names in await self?.rememberVoices(base: base, names: names) },
            enabled: true)
    }
}
