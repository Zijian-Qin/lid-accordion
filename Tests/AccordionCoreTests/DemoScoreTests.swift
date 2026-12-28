import XCTest
@testable import AccordionCore

/// Timeline tests for the 12-bar demo waltz in `DemoScore`.
///
/// Bar indices are zero-based: `chords[0]` and `melodyByBar[0]` describe the
/// first bar. `melodyByBar` stores every note's beat offset *inside its own
/// bar* (0..<3), so a musical position must be converted with
/// `barIndex * barSeconds + localBeat * beatSeconds`. Adding raw seconds to a
/// bar start silently lands in a later bar — the exact confusion that used to
/// break `testBarTwoTimeline` (1.6 s after bar 1 starts is already bar 2 / F).
final class DemoScoreTests: XCTestCase {
    private let bar = DemoScore.barSeconds
    private let beat = DemoScore.beatSeconds

    private func time(barIndex: Int, beat localBeat: Double) -> Double {
        Double(barIndex) * DemoScore.barSeconds + localBeat * DemoScore.beatSeconds
    }

    private func active(barIndex: Int, beat localBeat: Double) -> Set<Int> {
        DemoScore.activeSemitones(at: time(barIndex: barIndex, beat: localBeat))
    }

    // MARK: - Meter and score constants

    func testWaltzMeterConstants() {
        XCTAssertEqual(DemoScore.bars, 12)
        XCTAssertEqual(DemoScore.bpm, 126, accuracy: 1e-12)
        XCTAssertEqual(DemoScore.beatsPerBar, 3, accuracy: 1e-12)
        XCTAssertEqual(DemoScore.beatSeconds, 60.0 / 126.0, accuracy: 1e-12)
        XCTAssertEqual(DemoScore.barSeconds, 3.0 * 60.0 / 126.0, accuracy: 1e-12)
        XCTAssertEqual(DemoScore.musicSeconds, 12.0 * DemoScore.barSeconds, accuracy: 1e-12)
        XCTAssertEqual(DemoScore.duration, DemoScore.musicSeconds + DemoScore.tailSeconds, accuracy: 1e-12)
        XCTAssertEqual(DemoScore.melodyByBar.count, DemoScore.bars)
        XCTAssertEqual(DemoScore.chords.count, DemoScore.bars)
    }

    // MARK: - Bar timeline (bar 0 is the first bar)

    func testBarOneTimeline() {
        // Bar index 0 (the first bar): E5, E5, D5 over a C major chord.
        XCTAssertEqual(DemoScore.activeSemitones(at: 0.0), [0, 4, 7, 16])
        XCTAssertEqual(DemoScore.activeSemitones(at: 0.5), [0, 4, 7, 16])
        XCTAssertEqual(DemoScore.activeSemitones(at: 0.9), [0, 4, 7, 16])
        XCTAssertEqual(DemoScore.activeSemitones(at: 1.05), [0, 4, 7, 14])
        XCTAssertEqual(active(barIndex: 0, beat: 2.5), [0, 4, 7, 14])
    }

    func testBarTwoTimeline() {
        // Bar index 1 (the second bar), in C major: C5 for 1.5 beats, E5 for
        // 0.5 beat, then D5 for 1 beat. Every offset below is a local *beat*.
        XCTAssertEqual(active(barIndex: 1, beat: 0.2), [0, 4, 7, 12])
        XCTAssertEqual(active(barIndex: 1, beat: 1.4), [0, 4, 7, 12])
        XCTAssertEqual(active(barIndex: 1, beat: 1.6), [0, 4, 7, 16])
        XCTAssertEqual(active(barIndex: 1, beat: 2.2), [0, 4, 7, 14])
        XCTAssertEqual(active(barIndex: 1, beat: 2.99), [0, 4, 7, 14])

        // Regression: 1.6 *seconds* after the start of bar 1 (instead of 1.6
        // beats) is already 0.36 beats into bar 2 — F major with C5 in the
        // melody, not E5 over C major. The old expectation mixed seconds and
        // beats and landed in the wrong bar.
        let rawSecondsPastBarOne = bar + 1.6
        XCTAssertEqual(DemoScore.activeSemitones(at: rawSecondsPastBarOne), [0, 5, 9, 12])
        XCTAssertEqual(
            DemoScore.activeSemitones(at: rawSecondsPastBarOne),
            active(barIndex: 2, beat: (1.6 - bar) / beat),
            "bar + 1.6 s should be the same instant as local beat 0.36 in bar 2"
        )
        // Likewise, 2.2 raw seconds past bar 1 is already 1.62 beats into
        // bar 2: A4 over the F major chord.
        XCTAssertEqual(DemoScore.activeSemitones(at: bar + 2.2), [0, 5, 9])
    }

    func testBarThreeAndBoundaries() {
        // Bar index 2 (the third bar) is F/C: chord [0, 5, 9] with C5–A4–C5.
        XCTAssertEqual(active(barIndex: 2, beat: 0.2), [0, 5, 9, 12])
        XCTAssertEqual(active(barIndex: 2, beat: 1.2), [0, 5, 9])
        XCTAssertEqual(active(barIndex: 2, beat: 2.2), [0, 5, 9, 12])
        XCTAssertFalse(active(barIndex: 2, beat: 0.2).contains(16), "E5 belongs to bar 3 (C), not bar 2 (F)")

        // Bar index 3 (the fourth bar) returns to C major: E5 for 2 beats, then C5.
        XCTAssertEqual(active(barIndex: 3, beat: 0.2), [0, 4, 7, 16])
        XCTAssertEqual(active(barIndex: 3, beat: 1.5), [0, 4, 7, 16])
        XCTAssertEqual(active(barIndex: 3, beat: 2.2), [0, 4, 7, 12])

        // Crossing from bar 2 (F) into bar 3 (C) switches chord and melody together.
        XCTAssertEqual(DemoScore.activeSemitones(at: bar * 3 - 0.001), [0, 5, 9, 12])
        XCTAssertEqual(DemoScore.activeSemitones(at: bar * 3 + 0.001), [0, 4, 7, 16])

        // End of the music, the tail, and negative times produce no notes.
        XCTAssertEqual(DemoScore.activeSemitones(at: DemoScore.musicSeconds - 0.001), [0, 4, 7, 12])
        XCTAssertEqual(DemoScore.activeSemitones(at: DemoScore.musicSeconds), [])
        XCTAssertEqual(DemoScore.activeSemitones(at: DemoScore.duration), [])
        XCTAssertEqual(DemoScore.activeSemitones(at: -1), [])
    }

    // MARK: - Full-form checks

    func testChordProgressionByBarIndex() {
        // One chord per bar, starting at index 0: C C F C | G G C C | Am F G C.
        let expected: [[Int]] = [
            [0, 4, 7],   // bar 0  C
            [0, 4, 7],   // bar 1  C
            [0, 5, 9],   // bar 2  F/C
            [0, 4, 7],   // bar 3  C
            [2, 7, 11],  // bar 4  G/D
            [2, 7, 11],  // bar 5  G/D
            [0, 4, 7],   // bar 6  C
            [0, 4, 7],   // bar 7  C
            [0, 4, 9],   // bar 8  Am/C
            [0, 5, 9],   // bar 9  F/C
            [2, 7, 11],  // bar 10 G/D
            [0, 4, 7],   // bar 11 C
        ]
        XCTAssertEqual(DemoScore.chords.count, expected.count)
        for (barIndex, chord) in expected.enumerated() {
            XCTAssertEqual(DemoScore.chords[barIndex], chord, "unexpected chord in bar \(barIndex)")
        }
    }

    func testBarStartsAcrossTheForm() {
        // At local beat 0.5 the chord and the first melody note sound together
        // in every bar. Bar indices are zero-based; this doubles as a guard
        // against off-by-one chord/melody pairing.
        let expected: [Set<Int>] = [
            [0, 4, 7, 16],   // bar 0  C  + E5
            [0, 4, 7, 12],   // bar 1  C  + C5
            [0, 5, 9, 12],   // bar 2  F  + C5
            [0, 4, 7, 16],   // bar 3  C  + E5
            [2, 7, 11, 14],  // bar 4  G  + D5
            [2, 7, 11, 14],  // bar 5  G  + D5
            [0, 4, 7, 12],   // bar 6  C  + C5
            [0, 4, 7, 12],   // bar 7  C  + C5
            [0, 4, 9],       // bar 8  Am + A4 (the melody doubles the chord's A)
            [0, 5, 9, 17],   // bar 9  F  + F5
            [2, 7, 11, 12],  // bar 10 G  + C5
            [0, 4, 7, 12],   // bar 11 C  + C5
        ]
        XCTAssertEqual(expected.count, DemoScore.bars)
        for (barIndex, notes) in expected.enumerated() {
            XCTAssertEqual(active(barIndex: barIndex, beat: 0.5), notes, "unexpected notes at the start of bar \(barIndex)")
        }
    }

    // MARK: - Score data integrity

    func testMelodyByBarMatchesScore() {
        // (semitone relative to C4, local beat, duration in beats), per bar.
        let expected: [[(semitone: Int, beat: Double, duration: Double)]] = [
            [(16, 0, 1), (16, 1, 1), (14, 2, 1)],                   // bar 0  C
            [(12, 0, 1.5), (16, 1.5, 0.5), (14, 2, 1)],             // bar 1  C
            [(12, 0, 1), (9, 1, 1), (12, 2, 1)],                    // bar 2  F
            [(16, 0, 2), (12, 2, 1)],                               // bar 3  C
            [(14, 0, 1), (14, 1, 1), (11, 2, 1)],                   // bar 4  G
            [(14, 0, 1.5), (16, 1.5, 0.5), (14, 2, 1)],             // bar 5  G
            [(12, 0, 1), (16, 1, 1), (14, 2, 0.5), (12, 2.5, 0.5)], // bar 6  C
            [(12, 0, 2)],                                           // bar 7  C
            [(9, 0, 1), (12, 1, 1), (16, 2, 1)],                    // bar 8  Am
            [(17, 0, 1), (16, 1, 1), (14, 2, 1)],                   // bar 9  F
            [(12, 0, 1), (14, 1, 1), (11, 2, 1)],                   // bar 10 G
            [(12, 0, 3)],                                           // bar 11 C
        ]
        XCTAssertEqual(DemoScore.melodyByBar.count, expected.count)

        for (barIndex, notes) in expected.enumerated() {
            let actualNotes = DemoScore.melodyByBar[barIndex]
            XCTAssertEqual(actualNotes.count, notes.count, "unexpected note count in bar \(barIndex)")
            for (noteIndex, note) in notes.enumerated() where noteIndex < actualNotes.count {
                let actual = actualNotes[noteIndex]
                XCTAssertEqual(actual.semitone, note.semitone, "bar \(barIndex) note \(noteIndex) semitone")
                XCTAssertEqual(actual.beat, note.beat, accuracy: 1e-12, "bar \(barIndex) note \(noteIndex) beat")
                XCTAssertEqual(actual.duration, note.duration, accuracy: 1e-12, "bar \(barIndex) note \(noteIndex) duration")
            }
        }
    }

    func testFlattenedMelodyAndBarBounds() {
        var expectedFlatCount = 0

        for (barIndex, notes) in DemoScore.melodyByBar.enumerated() {
            XCTAssertFalse(notes.isEmpty, "bar \(barIndex) has no melody")
            XCTAssertEqual(notes.first?.beat, 0, "bar \(barIndex) should start on its downbeat")

            var previousEnd = 0.0
            for note in notes {
                XCTAssertGreaterThan(note.duration, 0, "bar \(barIndex) has a non-positive note duration")
                XCTAssertGreaterThanOrEqual(note.beat, previousEnd - 1e-9, "bar \(barIndex) notes overlap or are out of order")
                XCTAssertLessThanOrEqual(
                    note.beat + note.duration,
                    DemoScore.beatsPerBar + 1e-9,
                    "bar \(barIndex) has a note that spills past the bar line"
                )
                previousEnd = note.beat + note.duration
                expectedFlatCount += 1
            }
        }

        // `melody` is the same notes flattened onto a global beat timeline:
        // global beat = barIndex * 3 + local beat.
        XCTAssertEqual(DemoScore.melody.count, expectedFlatCount)
        var flatIndex = 0
        for (barIndex, notes) in DemoScore.melodyByBar.enumerated() {
            for note in notes {
                let flat = DemoScore.melody[flatIndex]
                flatIndex += 1
                XCTAssertEqual(flat.semitone, note.semitone)
                XCTAssertEqual(flat.duration, note.duration, accuracy: 1e-12)
                XCTAssertEqual(
                    flat.beat,
                    Double(barIndex) * DemoScore.beatsPerBar + note.beat,
                    accuracy: 1e-12,
                    "flattened beat for bar \(barIndex)"
                )
            }
        }

        XCTAssertEqual(DemoScore.melody.first?.beat, 0)
        let last = DemoScore.melody.last!
        XCTAssertEqual(
            last.beat + last.duration,
            Double(DemoScore.bars) * DemoScore.beatsPerBar,
            accuracy: 1e-9,
            "the last note should fill out the 12-bar form"
        )
        // One bar = 3 beats at 126 BPM.
        XCTAssertEqual(DemoScore.musicSeconds, Double(DemoScore.bars) * DemoScore.barSeconds, accuracy: 1e-12)
        XCTAssertEqual(
            DemoScore.musicSeconds,
            Double(DemoScore.bars) * DemoScore.beatsPerBar * DemoScore.beatSeconds,
            accuracy: 1e-12
        )
    }

    func testDemoNotesStayInsideDefaultKeyboard() {
        let keyboardSemitones = Set(PianoNote.all.map(\.semitone))
        XCTAssertEqual(keyboardSemitones, Set(0...17))

        for note in DemoScore.melody {
            XCTAssertTrue(
                keyboardSemitones.contains(note.semitone),
                "melody note \(note.semitone) is outside the default C4–F5 keyboard"
            )
        }
        for chord in DemoScore.chords {
            for semitone in chord {
                XCTAssertTrue(
                    keyboardSemitones.contains(semitone),
                    "chord note \(semitone) is outside the default C4–F5 keyboard"
                )
            }
        }
        XCTAssertEqual(DemoScore.chords.count, DemoScore.bars)
        XCTAssertEqual(DemoScore.melodyByBar.count, DemoScore.bars)
    }

    // MARK: - Bellows animation

    func testBellowsPump() {
        XCTAssertEqual(DemoScore.bellowsAngle(at: 0), DemoScore.pumpMinAngle, accuracy: 1e-9)
        XCTAssertEqual(DemoScore.bellowsAngle(at: DemoScore.barSeconds * 0.5), DemoScore.pumpMaxAngle, accuracy: 1e-6)
        XCTAssertEqual(DemoScore.bellowsAngle(at: DemoScore.barSeconds), DemoScore.pumpMinAngle, accuracy: 1e-6)
        XCTAssertEqual(DemoScore.bellowsAngle(at: DemoScore.duration), DemoScore.pumpMinAngle, accuracy: 1e-9)
        XCTAssertEqual(DemoScore.bellowsAngle(at: -1), DemoScore.pumpMinAngle, accuracy: 1e-9)

        // One breath per bar: smoothly out to the maximum, then back to the minimum.
        let samplesPerBar = 24
        var previous = DemoScore.bellowsAngle(at: 0)
        for step in 1...samplesPerBar {
            let t = Double(step) / Double(samplesPerBar) * DemoScore.barSeconds
            let angle = DemoScore.bellowsAngle(at: t)
            XCTAssertGreaterThanOrEqual(angle, DemoScore.pumpMinAngle - 1e-9)
            XCTAssertLessThanOrEqual(angle, DemoScore.pumpMaxAngle + 1e-9)
            if step <= samplesPerBar / 2 {
                XCTAssertGreaterThanOrEqual(angle, previous - 1e-9, "opening half of the pump should not move backwards")
            } else {
                XCTAssertLessThanOrEqual(angle, previous + 1e-9, "closing half of the pump should not move forwards")
            }
            previous = angle
        }

        // The pump repeats identically every bar.
        for barIndex in 1..<DemoScore.bars {
            let t = Double(barIndex) * DemoScore.barSeconds + 0.37 * DemoScore.barSeconds
            XCTAssertEqual(
                DemoScore.bellowsAngle(at: t),
                DemoScore.bellowsAngle(at: 0.37 * DemoScore.barSeconds),
                accuracy: 1e-9,
                "pump should be periodic across the 12 bars (bar \(barIndex))"
            )
        }
    }
}
