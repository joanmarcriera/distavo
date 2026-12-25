// StorageConfig.swift — the `storage` section of the config: what Distavo may remove from its OWN work folder.
//
// `remove_work_wavs`: after a processing pass, remove the transcription copies (`<workDir>/<base>.wav`) that
// `WorkWavCleanup` says are safe to remove. It deletes files on its own, so it is inert until switched on: off for
// a config predating the section, for a wrong-typed value AND for fresh installs (`recommendedForThisMac()`
// leaves it alone). The Settings button runs the same cleanup once whatever this says.

import Foundation

public struct StorageConfig: Codable, Equatable, Sendable {
    public var removeWorkWavs: Bool

    enum CodingKeys: String, CodingKey {
        case removeWorkWavs = "remove_work_wavs"
    }

    public init(removeWorkWavs: Bool = false) { self.removeWorkWavs = removeWorkWavs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        removeWorkWavs = (try? c.decodeIfPresent(Bool.self, forKey: .removeWorkWavs)).flatMap { $0 } ?? false
    }
}
