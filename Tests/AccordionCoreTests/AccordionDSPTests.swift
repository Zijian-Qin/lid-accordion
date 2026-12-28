import XCTest
@testable import AccordionCore

/// Offline tests for `AccordionDSP`. No AVAudioEngine is started: the tests
/// drive `render(frameCount:left:right:)` directly in 1024-frame blocks, the
/// same block size the app's source node uses. The default rate is 48 kHz; one
/// test explicitly switches to 44.1 kHz.
final class AccordionDSPTests: XCTestCase {
    private let defaultSampleRate = 48000.0
    private let chunkSize = 1024

    private struct RenderResult {
        let left: [Float]
        let right: [Float]

        var frameCount: Int { left.count }

        var mono: [Float] {
            zip(left, right).map { 0.5 * ($0 + $1) }
        }

        /// Largest absolute sample across both channels.
        var peak: Double {
            var result = 0.0
            for sample in left { result = max(result, Double(abs(sample))) }
            for sample in right { result = max(result, Double(abs(sample))) }
            return result
        }

        var allFinite: Bool {
            left.allSatisfy { $0.isFinite } && right.allSatisfy { $0.isFinite }
        }
    }

    // MARK: - Helpers

    private func render(
        _ dsp: AccordionDSP,
        seconds: Double,
        sampleRate: Double? = nil
    ) -> RenderResult {
        let rate = sampleRate ?? defaultSampleRate
        let total = Int((seconds * rate).rounded())
        var left = [Float](repeating: 0, count: total)
        var right = [Float](repeating: 0, count: total)

        var offset = 0
        while offset < total {
            let count = min(chunkSize, total - offset)
            left.withUnsafeMutableBufferPointer { leftBuffer in
                right.withUnsafeMutableBufferPointer { rightBuffer in
                    dsp.render(
                        frameCount: count,
                        left: leftBuffer.baseAddress!.advanced(by: offset),
                        right: rightBuffer.baseAddress!.advanced(by: offset)
                    )
                }
            }
            offset += count
        }
        return RenderResult(left: left, right: right)
    }

    private func rms(_ samples: [Float], range: Range<Int>? = nil) -> Double {
        let window = range ?? 0..<samples.count
        guard !window.isEmpty else { return 0 }
        var sum = 0.0
        for index in window {
            let value = Double(samples[index])
            sum += value * value
        }
        return sqrt(sum / Double(window.count))
    }

    private func peak(_ samples: [Float], range: Range<Int>? = nil) -> Double {
        let window = range ?? 0..<samples.count
        var result = 0.0
        for index in window {
            result = max(result, Double(abs(samples[index])))
        }
        return result
    }

    /// Normalised zero-lag correlation of two signals after dropping `prefix` frames.
    /// Identical waveforms return 1.0; independent or differently shaped
    /// waveforms return values well below 1.
    private func correlation(_ a: [Float], _ b: [Float], droppingPrefix prefix: Int = 0) -> Double {
        let count = min(a.count, b.count)
        let start = min(prefix, count)
        let n = count - start
        guard n > 1 else { return 0 }

        var meanA = 0.0
        var meanB = 0.0
        for index in start..<count {
            meanA += Double(a[index])
            meanB += Double(b[index])
        }
        meanA /= Double(n)
        meanB /= Double(n)

        var numerator = 0.0
        var sumAA = 0.0
        var sumBB = 0.0
        for index in start..<count {
            let x = Double(a[index]) - meanA
            let y = Double(b[index]) - meanB
            numerator += x * y
            sumAA += x * x
            sumBB += y * y
        }
        guard sumAA > 1e-18, sumBB > 1e-18 else { return 0 }
        return numerator / sqrt(sumAA * sumBB)
    }

    /// Hann-windowed single-bin DFT magnitude, normalised by the frame count.
    /// Used to compare the energy at specific harmonic frequencies (C3 vs C4).
    private func toneMagnitude(
        _ samples: [Float],
        frequency: Double,
        sampleRate: Double? = nil,
        range: Range<Int>
    ) -> Double {
        let rate = sampleRate ?? defaultSampleRate
        let count = range.count
        guard count > 1 else { return 0 }
        let omega = 2.0 * Double.pi * frequency / rate
        let start = range.lowerBound
        let denominator = Double(count - 1)
        var real = 0.0
        var imaginary = 0.0
        for index in 0..<count {
            let window = 0.5 - 0.5 * cos(2.0 * Double.pi * Double(index) / denominator)
            let x = Double(samples[start + index]) * window
            let phase = omega * Double(index)
            real += x * cos(phase)
            imaginary -= x * sin(phase)
        }
        return sqrt(real * real + imaginary * imaginary) / Double(count)
    }

    private func db(_ value: Double) -> Double {
        20.0 * log10(max(value, 1e-12))
    }

    private func configure(
        _ dsp: AccordionDSP,
        direction: Double,
        register: RegisterID,
        pressure: Double = 1.0
    ) {
        dsp.setBellows(
            pressure: pressure,
            direction: direction,
            speed: 150,
            registerIndex: register.rawValue
        )
    }

    // MARK: - Silence and basic tone

    func testSilenceWithoutKeysOrPressure() {
        // No keys, no bellows: digital silence.
        let idle = AccordionDSP(sampleRate: defaultSampleRate)
        let idleAudio = render(idle, seconds: 0.5)
        XCTAssertEqual(idleAudio.frameCount, 24000)
        XCTAssertTrue(idleAudio.allFinite)
        XCTAssertLessThan(idleAudio.peak, 1e-6, "idle DSP must be silent")
        XCTAssertLessThan(rms(idleAudio.mono), 1e-7)

        // A held key with zero pressure must also stay silent: without bellows
        // air there is nothing to excite the reeds.
        let keyed = AccordionDSP(sampleRate: defaultSampleRate)
        keyed.noteOn(midi: 60, register: .musette)
        keyed.setBellows(pressure: 0, direction: 1, speed: 0, registerIndex: RegisterID.musette.rawValue)
        let keyedAudio = render(keyed, seconds: 0.5)
        XCTAssertTrue(keyedAudio.allFinite)
        XCTAssertLessThan(keyedAudio.peak, 1e-6, "a held key without bellows pressure must be silent")
    }

    func testHeldNoteWithPressureProducesFiniteNonClippingAudio() {
        let dsp = AccordionDSP(sampleRate: defaultSampleRate)
        dsp.noteOn(midi: 60, register: .musette) // C4
        configure(dsp, direction: 1, register: .musette)
        let audio = render(dsp, seconds: 1.0)

        XCTAssertEqual(audio.frameCount, 48000)
        XCTAssertTrue(audio.allFinite, "render must never produce NaN or Infinity")
        let mono = audio.mono
        let monoRMS = rms(mono)
        let lastQuarterRMS = rms(mono, range: 36000..<48000)

        XCTAssertGreaterThan(audio.peak, 0.1, "C4 at full pressure should be clearly audible")
        XCTAssertLessThan(audio.peak, 0.985, "a single note must stay below the 0.985 output clamp")
        XCTAssertGreaterThan(monoRMS, 0.02, "steady note should have healthy RMS level")
        XCTAssertLessThan(monoRMS, 0.5)
        XCTAssertGreaterThan(rms(audio.left), 0.02)
        XCTAssertGreaterThan(rms(audio.right), 0.02)
        XCTAssertGreaterThan(lastQuarterRMS, 0.02, "the note should still be sounding at the end of the second, not just a blip")
        XCTAssertLessThanOrEqual(lastQuarterRMS, monoRMS * 1.5)
    }

    // MARK: - Release and retrigger

    func testReleasingNoteAndBellowsDecaysToSilence() {
        let dsp = AccordionDSP(sampleRate: defaultSampleRate)
        dsp.noteOn(midi: 60, register: .musette)
        configure(dsp, direction: 1, register: .musette)
        let held = render(dsp, seconds: 1.0)
        let heldMonoRMS = rms(held.mono, range: 4800..<48000)
        XCTAssertGreaterThan(heldMonoRMS, 0.03, "note should be sounding before release")

        dsp.noteOff(midi: 60)
        dsp.setBellows(pressure: 0, direction: 1, speed: 0, registerIndex: RegisterID.musette.rawValue)
        let tail = render(dsp, seconds: 2.0)
        let tailMono = tail.mono
        XCTAssertEqual(tail.frameCount, 96000)
        XCTAssertTrue(tail.allFinite)

        // Windows measured from the moment of release.
        let midTail = rms(tailMono, range: 36000..<48000)          // 0.75–1.0 s
        let firstSecondTail = rms(tailMono, range: 48000..<60000)  // 1.0–1.25 s
        let finalHalfSecond = rms(tailMono, range: 72000..<96000)  // 1.5–2.0 s
        let lateTail = rms(tailMono, range: 84000..<96000)         // 1.75–2.0 s
        let latePeak = max(
            peak(tail.left, range: 84000..<96000),
            peak(tail.right, range: 84000..<96000)
        )

        XCTAssertLessThan(lateTail, 0.002, "tail RMS should drop below −54 dBFS within 2 s")
        XCTAssertLessThan(finalHalfSecond, 0.002)
        XCTAssertLessThan(latePeak, 0.005, "no audible reed or reverb residue should remain")
        XCTAssertLessThan(firstSecondTail, 0.005, "the release should be essentially over by 1 s")
        XCTAssertLessThan(lateTail, midTail, "the tail must keep decaying, not re-swell")
        XCTAssertLessThan(lateTail, heldMonoRMS * 0.05, "tail should be well below the held note")
    }

    func testNoteCanBeRetriggeredAfterRelease() {
        let dsp = AccordionDSP(sampleRate: defaultSampleRate)
        dsp.noteOn(midi: 60, register: .musette)
        configure(dsp, direction: 1, register: .musette)
        let first = render(dsp, seconds: 0.6)
        let firstRMS = rms(first.mono, range: 4800..<28800)
        XCTAssertTrue(first.allFinite)
        XCTAssertGreaterThan(firstRMS, 0.03, "first press should sound")

        // Release and let the voice plus the room decay before pressing again.
        dsp.noteOff(midi: 60)
        dsp.setBellows(pressure: 0, direction: 0, speed: 0, registerIndex: RegisterID.musette.rawValue)
        let tail = render(dsp, seconds: 1.5)
        let tailRMS = rms(tail.mono, range: 60000..<72000) // last 0.25 s of the tail
        XCTAssertTrue(tail.allFinite)
        XCTAssertLessThan(tailRMS, 0.002, "voice and room should have decayed before the re-press")

        // Press the same key again. It must sound with roughly the same energy:
        // neither silent (stuck voice) nor doubled (leaked voice).
        dsp.noteOn(midi: 60, register: .musette)
        configure(dsp, direction: 1, register: .musette)
        let second = render(dsp, seconds: 0.6)
        let secondRMS = rms(second.mono, range: 4800..<28800)

        XCTAssertTrue(second.allFinite)
        XCTAssertGreaterThan(secondRMS, 0.03, "re-pressed note must sound again")
        XCTAssertGreaterThan(second.peak, 0.15)
        XCTAssertLessThan(second.peak, 0.985)
        XCTAssertGreaterThan(
            secondRMS,
            firstRMS * 0.7,
            "re-press should match the first press (first=\(firstRMS), second=\(secondRMS))"
        )
        XCTAssertLessThan(
            secondRMS,
            firstRMS * 1.3,
            "re-press should not stack an extra voice (first=\(firstRMS), second=\(secondRMS))"
        )
    }

    // MARK: - Chords and polyphony headroom

    func testSixNoteChordAtFullPressureDoesNotClip() {
        // C4 E4 G4 C5 E5 F5 — six adjacent chord tones inside the C4–F5 keyboard.
        let notes = [60, 64, 67, 72, 76, 77]
        let dsp = AccordionDSP(sampleRate: defaultSampleRate)
        for note in notes {
            dsp.noteOn(midi: note, register: .musette)
        }
        configure(dsp, direction: 1, register: .musette)
        let audio = render(dsp, seconds: 1.0)

        XCTAssertTrue(audio.allFinite)
        let mono = audio.mono
        let monoRMS = rms(mono, range: 4800..<48000)
        let peakLeft = peak(audio.left)
        let peakRight = peak(audio.right)
        let clampedSamples =
            audio.left.filter { abs($0) >= 0.9849 }.count +
            audio.right.filter { abs($0) >= 0.9849 }.count

        XCTAssertLessThan(audio.peak, 0.985, "a 6-note full-pressure chord should stay strictly below the 0.985 hard clamp")
        XCTAssertEqual(clampedSamples, 0, "no sample should sit on the 0.985 limiter plateau")
        XCTAssertLessThanOrEqual(peakLeft, 0.985)
        XCTAssertLessThanOrEqual(peakRight, 0.985)
        XCTAssertGreaterThan(audio.peak, 0.3, "chord should be loud")
        XCTAssertGreaterThan(monoRMS, 0.05, "chord should carry real energy")
        XCTAssertLessThan(monoRMS, 0.5, "chord RMS should stay in a sane range")
    }

    func testFullPolyphonyNeverExceedsOutputClamp() {
        // 16 simultaneous notes = maxVoices, at full pressure. The 6-note chord
        // stays well under the ceiling; at 16 voices the final hard clamp may
        // engage for a handful of samples, but output must never leave
        // [-0.985, 0.985] and must remain finite and bounded.
        let dsp = AccordionDSP(sampleRate: defaultSampleRate)
        for note in 60..<76 { // C4..D♯5, 16 distinct voices
            dsp.noteOn(midi: note, register: .musette)
        }
        configure(dsp, direction: 1, register: .musette)
        let audio = render(dsp, seconds: 1.0)

        XCTAssertTrue(audio.allFinite)
        XCTAssertLessThanOrEqual(audio.peak, 0.985 + 1e-6, "the output limiter ceiling is ±0.985")
        XCTAssertGreaterThan(audio.peak, 0.3)
        let level = rms(audio.mono, range: 4800..<48000)
        XCTAssertGreaterThan(level, 0.05)
        XCTAssertLessThan(level, 0.6)
    }

    // MARK: - Registers

    func testAllFourRegistersSoundAndDifferInWaveform() {
        var renders: [(register: RegisterID, audio: RenderResult, level: Double)] = []

        for register in RegisterID.allCases {
            let dsp = AccordionDSP(sampleRate: defaultSampleRate)
            dsp.noteOn(midi: 60, register: register)
            configure(dsp, direction: 1, register: register)
            let audio = render(dsp, seconds: 1.0)
            let level = rms(audio.mono, range: 4800..<48000)

            XCTAssertTrue(audio.allFinite, "\(register) produced non-finite audio")
            XCTAssertLessThan(audio.peak, 0.985, "\(register) must stay below the clamp")
            XCTAssertGreaterThan(audio.peak, 0.15, "\(register) should have a healthy peak")
            XCTAssertGreaterThan(level, 0.03, "\(register) should be clearly audible")
            XCTAssertLessThan(level, 0.5)
            renders.append((register, audio, level))
        }
        XCTAssertEqual(renders.count, 4)

        // Every pair of registers must differ audibly. Zero-lag correlation on
        // the steady segment is a robust discriminator: with identical phases
        // and pitch the same register reproduces exactly (checked below), while
        // different reed banks, detunings and body filters decorrelate strongly.
        for i in 0..<renders.count {
            for j in (i + 1)..<renders.count {
                let corr = correlation(renders[i].audio.mono, renders[j].audio.mono, droppingPrefix: 4800)
                XCTAssertTrue(corr.isFinite)
                XCTAssertLessThan(
                    abs(corr),
                    0.95,
                    "\(renders[i].register) and \(renders[j].register) sound too similar (correlation \(corr))"
                )
            }
        }

        // The set also spans a measurable loudness range (> 0.5 dB between the
        // loudest and softest register in the current voicing).
        let levels = renders.map(\.level)
        let spreadDB = abs(db(levels.max()!) - db(levels.min()!))
        XCTAssertGreaterThan(spreadDB, 0.5, "register RMS spread should exceed 0.5 dB (got \(spreadDB) dB)")

        // Sanity check of the correlation metric itself: two fresh DSPs given
        // the same note, register and bellows must render identical waveforms.
        let reference = AccordionDSP(sampleRate: defaultSampleRate)
        reference.noteOn(midi: 60, register: .musette)
        configure(reference, direction: 1, register: .musette)
        let referenceAudio = render(reference, seconds: 1.0)
        let sameRegisterCorr = correlation(renders[0].audio.mono, referenceAudio.mono, droppingPrefix: 4800)
        XCTAssertGreaterThan(sameRegisterCorr, 0.999, "the same register on fresh DSPs should reproduce deterministically")
    }

    // MARK: - Sample rate

    func testSampleRate44100StillRendersFiniteNonZeroAudio() {
        let dsp = AccordionDSP(sampleRate: defaultSampleRate)
        // Must be set before noteOn: reconfiguring the sample rate resets all
        // voices and render state.
        dsp.setSampleRate(44100.0)
        dsp.noteOn(midi: 60, register: .musette)
        configure(dsp, direction: 1, register: .musette)
        let audio = render(dsp, seconds: 0.5, sampleRate: 44100.0)

        XCTAssertEqual(audio.frameCount, 22050)
        XCTAssertTrue(audio.allFinite)
        XCTAssertGreaterThan(audio.peak, 0.1)
        XCTAssertLessThan(audio.peak, 0.985)
        let steady = 4410..<22050 // skip the first 0.1 s
        let monoRMS = rms(audio.mono, range: steady)
        XCTAssertGreaterThan(monoRMS, 0.02)
        XCTAssertLessThan(monoRMS, 0.5)
        XCTAssertGreaterThan(rms(audio.left, range: steady), 0.02)
        XCTAssertGreaterThan(rms(audio.right, range: steady), 0.02)
    }

    // MARK: - Bellows direction

    func testBellowsDirectionControlsStereoBalanceAndSubOctaveReed() {
        // Clarinet has no sub-octave reed of its own, so any energy at C3
        // (130.81 Hz) while holding C4 comes from the push-only sub-octave reed.
        let opening = AccordionDSP(sampleRate: defaultSampleRate)
        opening.noteOn(midi: 60, register: .clarinet)
        configure(opening, direction: 1, register: .clarinet)
        let opened = render(opening, seconds: 1.2)

        let closing = AccordionDSP(sampleRate: defaultSampleRate)
        closing.noteOn(midi: 60, register: .clarinet)
        configure(closing, direction: -1, register: .clarinet)
        let closed = render(closing, seconds: 1.2)

        XCTAssertTrue(opened.allFinite)
        XCTAssertTrue(closed.allFinite)
        XCTAssertLessThan(opened.peak, 0.985)
        XCTAssertLessThan(closed.peak, 0.985)

        // Direction smoothing has a ~50 ms time constant; skip the first 0.2 s
        // so both renders have settled before measuring energy.
        let steady = 9600..<57600
        let openLeft = rms(opened.left, range: steady)
        let openRight = rms(opened.right, range: steady)
        let closeLeft = rms(closed.left, range: steady)
        let closeRight = rms(closed.right, range: steady)
        XCTAssertGreaterThan(openLeft, 0.02)
        XCTAssertGreaterThan(openRight, 0.02)
        XCTAssertGreaterThan(closeLeft, 0.02)
        XCTAssertGreaterThan(closeRight, 0.02)

        // Pulling (opening, +1) leans right; pushing (closing, -1) leans left.
        XCTAssertGreaterThan(openRight, openLeft * 1.1, "opening bellows should pan right (L=\(openLeft), R=\(openRight))")
        XCTAssertGreaterThan(closeLeft, closeRight * 1.1, "closing bellows should pan left (L=\(closeLeft), R=\(closeRight))")
        // The two directions produce genuinely different stereo images.
        XCTAssertGreaterThan(openRight, closeRight * 1.3, "right channel should be much stronger when opening")
        XCTAssertGreaterThan(closeLeft, openLeft * 1.05, "left channel should be stronger when closing")

        // Push-only sub-octave reed at C3: absent when opening, clearly present
        // when closing. Analysis window is 0.4–0.9 s, fully after the direction
        // smoothing transient.
        let analysis = 19200..<43200
        let openSub = toneMagnitude(opened.left, frequency: 130.81, range: analysis)
        let openFundamental = toneMagnitude(opened.left, frequency: 261.63, range: analysis)
        let closeSub = toneMagnitude(closed.left, frequency: 130.81, range: analysis)
        let closeFundamental = toneMagnitude(closed.left, frequency: 261.63, range: analysis)
        XCTAssertGreaterThan(openFundamental, 1e-4, "C4 fundamental should dominate while opening")
        XCTAssertGreaterThan(closeFundamental, 1e-4, "C4 fundamental should dominate while closing")
        let openSubRatio = openSub / openFundamental
        let closeSubRatio = closeSub / closeFundamental
        XCTAssertLessThan(openSubRatio, 0.02, "opening should not add a sub-octave reed (ratio \(openSubRatio))")
        XCTAssertGreaterThan(closeSubRatio, 0.05, "closing should add a sub-octave reed (ratio \(closeSubRatio))")
        XCTAssertGreaterThan(
            closeSubRatio,
            openSubRatio * 5,
            "sub-octave energy should rise clearly when closing (open=\(openSubRatio), close=\(closeSubRatio))"
        )
    }
}
