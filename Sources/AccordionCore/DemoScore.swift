import Foundation

public struct DemoNote: Sendable {
    public let semitone: Int
    public let beat: Double
    public let duration: Double
}

/// An original 12-bar musette waltz written for this little instrument.
/// Every pitch lies inside the default on-screen keyboard (C4–F5), so the
/// demo can highlight the exact keys it is playing.
public enum DemoScore {
    public static let title = "风箱圆舞曲"
    public static let subtitle = "Valse du Lid"
    public static let bpm = 126.0
    public static let beatsPerBar = 3.0
    public static let beatSeconds = 60.0 / bpm
    public static let barSeconds = beatsPerBar * beatSeconds
    public static let bars = 12
    public static let musicSeconds = Double(bars) * barSeconds
    public static let tailSeconds = 0.38
    public static let duration = musicSeconds + tailSeconds

    public static let pumpMinAngle = 52.0
    public static let pumpMaxAngle = 124.0

    /// Chords are written relative to C4 (semitone 0). Each chord lasts one bar.
    public static let chords: [[Int]] = [
        [0, 4, 7],    // C
        [0, 4, 7],    // C
        [0, 5, 9],    // F/C
        [0, 4, 7],    // C
        [2, 7, 11],   // G/D
        [2, 7, 11],   // G/D
        [0, 4, 7],    // C
        [0, 4, 7],    // C
        [0, 4, 9],    // Am/C
        [0, 5, 9],    // F/C
        [2, 7, 11],   // G/D
        [0, 4, 7],    // C
    ]

    /// Melody notes are stored per bar, with beats relative to the start of that bar.
    public static let melodyByBar: [[DemoNote]] = [
        // Bar 1 — C
        [
            DemoNote(semitone: 16, beat: 0.0, duration: 1.0),
            DemoNote(semitone: 16, beat: 1.0, duration: 1.0),
            DemoNote(semitone: 14, beat: 2.0, duration: 1.0),
        ],
        // Bar 2 — C
        [
            DemoNote(semitone: 12, beat: 0.0, duration: 1.5),
            DemoNote(semitone: 16, beat: 1.5, duration: 0.5),
            DemoNote(semitone: 14, beat: 2.0, duration: 1.0),
        ],
        // Bar 3 — F
        [
            DemoNote(semitone: 12, beat: 0.0, duration: 1.0),
            DemoNote(semitone: 9, beat: 1.0, duration: 1.0),
            DemoNote(semitone: 12, beat: 2.0, duration: 1.0),
        ],
        // Bar 4 — C
        [
            DemoNote(semitone: 16, beat: 0.0, duration: 2.0),
            DemoNote(semitone: 12, beat: 2.0, duration: 1.0),
        ],
        // Bar 5 — G
        [
            DemoNote(semitone: 14, beat: 0.0, duration: 1.0),
            DemoNote(semitone: 14, beat: 1.0, duration: 1.0),
            DemoNote(semitone: 11, beat: 2.0, duration: 1.0),
        ],
        // Bar 6 — G
        [
            DemoNote(semitone: 14, beat: 0.0, duration: 1.5),
            DemoNote(semitone: 16, beat: 1.5, duration: 0.5),
            DemoNote(semitone: 14, beat: 2.0, duration: 1.0),
        ],
        // Bar 7 — C
        [
            DemoNote(semitone: 12, beat: 0.0, duration: 1.0),
            DemoNote(semitone: 16, beat: 1.0, duration: 1.0),
            DemoNote(semitone: 14, beat: 2.0, duration: 0.5),
            DemoNote(semitone: 12, beat: 2.5, duration: 0.5),
        ],
        // Bar 8 — C
        [
            DemoNote(semitone: 12, beat: 0.0, duration: 2.0),
        ],
        // Bar 9 — Am
        [
            DemoNote(semitone: 9, beat: 0.0, duration: 1.0),
            DemoNote(semitone: 12, beat: 1.0, duration: 1.0),
            DemoNote(semitone: 16, beat: 2.0, duration: 1.0),
        ],
        // Bar 10 — F
        [
            DemoNote(semitone: 17, beat: 0.0, duration: 1.0),
            DemoNote(semitone: 16, beat: 1.0, duration: 1.0),
            DemoNote(semitone: 14, beat: 2.0, duration: 1.0),
        ],
        // Bar 11 — G
        [
            DemoNote(semitone: 12, beat: 0.0, duration: 1.0),
            DemoNote(semitone: 14, beat: 1.0, duration: 1.0),
            DemoNote(semitone: 11, beat: 2.0, duration: 1.0),
        ],
        // Bar 12 — C
        [
            DemoNote(semitone: 12, beat: 0.0, duration: 3.0),
        ],
    ]

    /// Melody flattened onto a global beat timeline (bar * 3 + local beat).
    public static let melody: [DemoNote] = {
        var flattened: [DemoNote] = []
        for (bar, notes) in melodyByBar.enumerated() {
            for note in notes {
                flattened.append(
                    DemoNote(
                        semitone: note.semitone,
                        beat: Double(bar) * beatsPerBar + note.beat,
                        duration: note.duration
                    )
                )
            }
        }
        return flattened
    }()

    /// Semitone offsets (relative to C4) sounding at `time` seconds into the demo.
    public static func activeSemitones(at time: Double) -> Set<Int> {
        guard time >= 0, time < musicSeconds else { return [] }
        // Nudge exact musical boundaries (3×barSeconds, 6×barSeconds, …) so
        // binary floating-point rounding cannot leave us in the previous bar.
        let bar = min(bars - 1, Int((time / barSeconds) + 1e-9))
        let localBeat = (time - Double(bar) * barSeconds) / beatSeconds

        var result = Set(chords[bar])
        for note in melodyByBar[bar] {
            let end = min(beatsPerBar, note.beat + note.duration)
            if localBeat >= note.beat - 0.0001 && localBeat < end - 0.0001 {
                result.insert(note.semitone)
            }
        }
        return result
    }

    /// The virtual lid sweeps from 52° to 124° and back once per bar.
    /// The little pause at each turnaround makes the waltz breathe naturally.
    public static func bellowsAngle(at time: Double) -> Double {
        let clamped = min(max(time, 0), musicSeconds)
        let midpoint = (pumpMaxAngle + pumpMinAngle) * 0.5
        let amplitude = (pumpMaxAngle - pumpMinAngle) * 0.5
        let phase = 2.0 * Double.pi * (clamped / barSeconds)
        return midpoint - amplitude * cos(phase)
    }
}
