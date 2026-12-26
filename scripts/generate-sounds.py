#!/usr/bin/env python3
"""Synthesizes the start/stop cues in R_ASR-Dictation/Resources/Sounds.

Standard library only. The output is deterministic, so re-running this script
reproduces the committed files exactly.
"""

import math
import struct
import wave
from pathlib import Path

SAMPLE_RATE = 44_100
PEAK = 0.5
NOTE_SPACING = 0.09
NOTE_LENGTH = 0.22
ATTACK = 0.006
RELEASE = 0.03
DECAY = 0.07

# Rising fourth to start, falling fourth to stop (Hz).
CUES = {
    "dictation_start.wav": (587.33, 783.99),
    "dictation_stop.wav": (783.99, 587.33),
}


def note(frequency: float, t: float) -> float:
    if not 0 <= t < NOTE_LENGTH:
        return 0.0
    envelope = min(t / ATTACK, 1.0) * math.exp(-t / DECAY) * min((NOTE_LENGTH - t) / RELEASE, 1.0)
    phase = 2 * math.pi * frequency * t
    return envelope * (math.sin(phase) + 0.2 * math.sin(2 * phase))


def render(frequencies: tuple[float, ...]) -> bytes:
    duration = NOTE_SPACING * (len(frequencies) - 1) + NOTE_LENGTH
    samples = [
        sum(note(f, i / SAMPLE_RATE - NOTE_SPACING * n) for n, f in enumerate(frequencies))
        for i in range(round(duration * SAMPLE_RATE))
    ]
    scale = PEAK * 32_767 / max(abs(s) for s in samples)
    return b"".join(struct.pack("<h", round(s * scale)) for s in samples)


def main() -> None:
    output = Path(__file__).resolve().parent.parent / "R_ASR-Dictation/Resources/Sounds"
    output.mkdir(parents=True, exist_ok=True)
    for name, frequencies in CUES.items():
        with wave.open(str(output / name), "wb") as f:
            f.setnchannels(1)
            f.setsampwidth(2)
            f.setframerate(SAMPLE_RATE)
            f.writeframes(render(frequencies))
        print(output / name)


if __name__ == "__main__":
    main()
