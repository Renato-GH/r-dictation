import AppKit
import Foundation

enum SoundCue: String {
    case startDictation
    case stopDictation
}

@MainActor
final class SoundEffects {
    static func play(_ cue: SoundCue) {
        guard isEnabled else { return }
        guard let sound = resolveSound(for: cue) else { return }
        sound.volume = 1.0
        sound.stop()
        sound.currentTime = 0
        sound.play()
    }

    private static var cached: [SoundCue: NSSound] = [:]
    private static var isEnabled: Bool {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "soundEffectsEnabled") == nil { return true }
        return defaults.bool(forKey: "soundEffectsEnabled")
    }

    private static func resolveSound(for cue: SoundCue) -> NSSound? {
        if let cached = cached[cue] { return cached }

        let candidates = candidateURLs(for: cue)
        for url in candidates {
            if FileManager.default.fileExists(atPath: url.path),
               let sound = NSSound(contentsOf: url, byReference: true) {
                cached[cue] = sound
                return sound
            }
        }

        let fallbackName: NSSound.Name = (cue == .startDictation) ? .init("Funk") : .init("Pop")
        if let sound = NSSound(named: fallbackName) {
            cached[cue] = sound
            return sound
        }

        return nil
    }

    /// 提示音由 scripts/generate-sounds.py 合成
    private static func candidateURLs(for cue: SoundCue) -> [URL] {
        switch cue {
        case .startDictation:
            return ((LocalDefaults.shared.startSounds ?? []) + ["dictation_start.wav"]).compactMap(bundleURL)
        case .stopDictation:
            return ((LocalDefaults.shared.stopSounds ?? []) + ["dictation_stop.wav"]).compactMap(bundleURL)
        }
    }

    private static func bundleURL(_ filename: String) -> URL? {
        Bundle.main.url(forResource: filename, withExtension: nil)
    }
}
