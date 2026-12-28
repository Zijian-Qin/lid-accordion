import Foundation

/// Real-time polyphonic accordion synthesizer.
///
/// Each held key drives a small free-reed ensemble: detuned band-limited saw/pulse
/// oscillators per register, a shared nasal body filter, bellows air noise, and a
/// built-in stereo Freeverb-style room. The lid controls bellows pressure and
/// direction:
///   • faster motion -> more pressure -> louder, brighter, more bellows noise
///   • opening (pull) -> a little brighter and panned right
///   • closing (push) -> warmer, with a subtle sub-octave reed and left pan
///
/// Public control methods are safe to call from the main thread. Audio rendering
/// is performed on the real-time audio thread. A single lock guards only the short
/// command queue and scalar controls at block boundaries; no allocation happens
/// while rendering.
public final class AccordionDSP {
    public static let maxVoices = 16
    private static let commandCapacity = 256
    private static let voiceGain = 0.175

    // MARK: Voices & tuning tables

    private struct Voice {
        var active = false
        var gate = false
        var midi = 0
        var level = 1.0
        var inc0 = 0.0
        var inc1 = 0.0
        var inc2 = 0.0
        var inc3 = 0.0
        var subInc = 0.0
        var g0 = 0.0
        var g1 = 0.0
        var g2 = 0.0
        var g3 = 0.0
        var p0 = 0.0
        var p1 = 0.0
        var p2 = 0.0
        var p3 = 0.0
        var subPhase = 0.0
        var env = 0.0
        var age = 0.0
    }

    private struct Tuning {
        let level: Double
        let harmonic: (Double, Double, Double, Double)
        let centsRatio: (Double, Double, Double, Double)
        let gain: (Double, Double, Double, Double)
        let baseCutoff: Double
        let cutoffRange: Double
    }

    private struct Command {
        var kind: Int32 = 0
        var midi: Int32 = 0
        var registerIndex: Int32 = 0
    }

    private enum CommandKind {
        static let noteOn: Int32 = 1
        static let noteOff: Int32 = 2
        static let allNotesOff: Int32 = 3
        static let panic: Int32 = 4
    }

    // MARK: Shared state

    private let lock = NSLock()
    private let tunings: [Tuning]
    private var sampleRate: Double
    private var voices: [Voice]
    private var commandBuffer: [Command]
    private var readIndex = 0
    private var writeIndex = 0

    private var targetPressure = 0.0
    private var targetDirection = 0.0
    private var targetSpeed = 0.0
    private var targetRegisterIndex = 0

    // MARK: Render-thread state

    private var currentPressure = 0.0
    private var currentDirection = 0.0
    private var attackCoeff = 0.0
    private var releaseCoeff = 0.0
    private var pressureAttackCoeff = 0.0
    private var pressureReleaseCoeff = 0.0
    private var directionCoeff = 0.0
    private var hp = Biquad()
    private var lp = Biquad()
    private var peak1 = Biquad()
    private var peak2 = Biquad()
    private var reverb = Freeverb(sampleRate: 48000)
    private var rng: UInt32 = 0x9E3779B9
    private var noteSerial: UInt32 = 0
    private var meterPeak = 0.0
    private var meterRMS = 0.0

    public init(sampleRate: Double = 48000.0) {
        self.sampleRate = sampleRate
        self.tunings = Self.makeTunings()
        self.voices = [Voice](repeating: Voice(), count: Self.maxVoices)
        self.commandBuffer = [Command](repeating: Command(), count: Self.commandCapacity)
        applySampleRate(sampleRate)
    }

    private static func makeTunings() -> [Tuning] {
        var result: [Tuning] = []
        for register in Registers.all {
            let reeds = register.reeds
            func harmonic(_ i: Int) -> Double { i < reeds.count ? reeds[i].harmonic : 0 }
            func ratio(_ i: Int) -> Double { i < reeds.count ? pow(2.0, reeds[i].cents / 1200.0) : 0 }
            func gain(_ i: Int) -> Double { i < reeds.count ? reeds[i].gain : 0 }
            let baseCutoff: Double
            let cutoffRange: Double
            switch register.id {
            case .musette:
                baseCutoff = 3300
                cutoffRange = 3000
            case .clarinet:
                baseCutoff = 3900
                cutoffRange = 3200
            case .bandoneon:
                baseCutoff = 2850
                cutoffRange = 2500
            case .bassoon:
                baseCutoff = 2000
                cutoffRange = 1700
            }
            result.append(
                Tuning(
                    level: register.level,
                    harmonic: (harmonic(0), harmonic(1), harmonic(2), harmonic(3)),
                    centsRatio: (ratio(0), ratio(1), ratio(2), ratio(3)),
                    gain: (gain(0), gain(1), gain(2), gain(3)),
                    baseCutoff: baseCutoff,
                    cutoffRange: cutoffRange
                )
            )
        }
        return result
    }

    // MARK: Public control API (main thread)

    /// Changes the rendering sample rate and resets all DSP state.
    /// Call only while rendering is stopped (before engine start, or in offline renders).
    public func setSampleRate(_ newRate: Double) {
        guard newRate.isFinite, newRate > 8000 else { return }
        lock.lock()
        if abs(newRate - sampleRate) > 0.5 {
            sampleRate = newRate
            applySampleRate(newRate)
            resetRenderState()
        }
        lock.unlock()
    }

    public func noteOn(midi: Int, register: RegisterID) {
        enqueue(Command(kind: CommandKind.noteOn, midi: Int32(midi), registerIndex: Int32(register.rawValue)))
    }

    public func noteOff(midi: Int) {
        enqueue(Command(kind: CommandKind.noteOff, midi: Int32(midi), registerIndex: 0))
    }

    public func allNotesOff() {
        enqueue(Command(kind: CommandKind.allNotesOff, midi: 0, registerIndex: 0))
    }

    public func panic() {
        lock.lock()
        targetPressure = 0
        targetDirection = 0
        targetSpeed = 0
        pushCommandLocked(Command(kind: CommandKind.panic, midi: 0, registerIndex: 0))
        lock.unlock()
    }

    public func setBellows(pressure: Double, direction: Double, speed: Double, registerIndex: Int) {
        lock.lock()
        targetPressure = min(1.0, max(0.0, pressure.isFinite ? pressure : 0))
        targetDirection = min(1.0, max(-1.0, direction.isFinite ? direction : 0))
        targetSpeed = speed.isFinite ? speed : 0
        targetRegisterIndex = max(0, min(tunings.count - 1, registerIndex))
        lock.unlock()
    }

    /// Peak and RMS of the most recently rendered stereo block (post limiter).
    /// Intended for diagnostics / VU meters; safe to call from the main thread.
    public func currentLevels() -> (peak: Double, rms: Double) {
        lock.lock()
        defer { lock.unlock() }
        return (meterPeak, meterRMS)
    }

    // MARK: Command queue

    private func enqueue(_ command: Command) {
        lock.lock()
        pushCommandLocked(command)
        lock.unlock()
    }

    private func pushCommandLocked(_ command: Command) {
        let next = (writeIndex + 1) % Self.commandCapacity
        if next != readIndex {
            commandBuffer[writeIndex] = command
            writeIndex = next
        }
    }

    // MARK: Sample rate / state

    private func applySampleRate(_ rate: Double) {
        attackCoeff = exp(-1.0 / (rate * 0.016))
        releaseCoeff = exp(-1.0 / (rate * 0.055))
        pressureAttackCoeff = exp(-1.0 / (rate * 0.016))
        pressureReleaseCoeff = exp(-1.0 / (rate * 0.050))
        directionCoeff = exp(-1.0 / (rate * 0.050))
        hp.setHighpass(freq: 55, q: 0.707, sr: rate)
        lp.setLowpass(freq: 4200, q: 0.75, sr: rate)
        peak1.setPeaking(freq: 1250, q: 0.9, gainDB: 2.4, sr: rate)
        peak2.setPeaking(freq: 2800, q: 1.1, gainDB: 1.8, sr: rate)
        reverb = Freeverb(sampleRate: rate)
    }

    private func resetRenderState() {
        for i in 0..<Self.maxVoices {
            voices[i] = Voice()
        }
        currentPressure = 0
        currentDirection = 0
        hp.reset()
        lp.reset()
        peak1.reset()
        peak2.reset()
        reverb.reset()
    }

    // MARK: Voice allocation (render thread)

    private func handleNoteOn(midi: Int, registerIndex: Int) {
        for i in 0..<Self.maxVoices where voices[i].active && voices[i].gate && voices[i].midi == midi {
            return
        }
        let index = pickVoiceIndex()
        let regIndex = max(0, min(tunings.count - 1, registerIndex))
        let tuning = tunings[regIndex]
        let baseFrequency = 440.0 * pow(2.0, Double(midi - 69) / 12.0)
        let invRate = 1.0 / sampleRate
        var voice = Voice()
        voice.active = true
        voice.gate = true
        voice.midi = midi
        voice.level = tuning.level
        voice.inc0 = baseFrequency * tuning.harmonic.0 * tuning.centsRatio.0 * invRate
        voice.inc1 = baseFrequency * tuning.harmonic.1 * tuning.centsRatio.1 * invRate
        voice.inc2 = baseFrequency * tuning.harmonic.2 * tuning.centsRatio.2 * invRate
        voice.inc3 = baseFrequency * tuning.harmonic.3 * tuning.centsRatio.3 * invRate
        voice.subInc = baseFrequency * 0.5 * invRate
        voice.g0 = tuning.gain.0
        voice.g1 = tuning.gain.1
        voice.g2 = tuning.gain.2
        voice.g3 = tuning.gain.3
        voice.env = 0
        voice.age = 0
        // Start every reed at a different deterministic phase so chord tones and
        // retriggers do not all line up into a loud, phasey peak.
        noteSerial &+= 1
        let seed = UInt32(truncatingIfNeeded: midi) &* 2_654_435_761 &+ noteSerial &* 2_246_822_519
        func randomPhase(_ salt: UInt32) -> Double {
            var x = seed &+ salt &* 0x9E37_79B9
            x ^= x >> 16
            x &*= 0x7FEB_352D
            x ^= x >> 15
            x &*= 0x846C_A68B
            x ^= x >> 16
            return Double(x & 0xFF_FFFF) / Double(0x100_0000)
        }
        voice.p0 = randomPhase(1)
        voice.p1 = randomPhase(2)
        voice.p2 = randomPhase(3)
        voice.p3 = randomPhase(4)
        voice.subPhase = randomPhase(5)
        voices[index] = voice
    }

    private func pickVoiceIndex() -> Int {
        var inactive = -1
        var quietestReleasing = -1
        var quietestEnv = Double.greatestFiniteMagnitude
        var oldest = 0
        var oldestAge = -1.0
        for i in 0..<Self.maxVoices {
            let v = voices[i]
            if !v.active {
                if inactive == -1 { inactive = i }
                continue
            }
            if !v.gate && v.env < quietestEnv {
                quietestEnv = v.env
                quietestReleasing = i
            }
            if v.age > oldestAge {
                oldestAge = v.age
                oldest = i
            }
        }
        if inactive != -1 { return inactive }
        if quietestReleasing != -1 { return quietestReleasing }
        return oldest
    }

    private func handleNoteOff(midi: Int) {
        for i in 0..<Self.maxVoices where voices[i].active && voices[i].gate && voices[i].midi == midi {
            voices[i].gate = false
        }
    }

    private func handleAllNotesOff() {
        for i in 0..<Self.maxVoices where voices[i].active {
            voices[i].gate = false
        }
    }

    private func handlePanic() {
        for i in 0..<Self.maxVoices {
            voices[i] = Voice()
        }
        currentPressure = 0
        currentDirection = 0
        targetPressure = 0
        targetDirection = 0
        targetSpeed = 0
        hp.reset()
        lp.reset()
        peak1.reset()
        peak2.reset()
        reverb.reset()
    }

    // MARK: Rendering

    /// Renders `frameCount` stereo frames. Both pointers must be valid for `frameCount` Floats.
    public func render(
        frameCount: Int,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>
    ) {
        guard frameCount > 0 else { return }
        let sr = sampleRate

        lock.lock()
        while readIndex != writeIndex {
            let command = commandBuffer[readIndex]
            readIndex = (readIndex + 1) % Self.commandCapacity
            switch command.kind {
            case CommandKind.noteOn:
                handleNoteOn(midi: Int(command.midi), registerIndex: Int(command.registerIndex))
            case CommandKind.noteOff:
                handleNoteOff(midi: Int(command.midi))
            case CommandKind.allNotesOff:
                handleAllNotesOff()
            case CommandKind.panic:
                handlePanic()
            default:
                break
            }
        }
        let tPressure = targetPressure
        let tDirection = targetDirection
        let regIndex = max(0, min(tunings.count - 1, targetRegisterIndex))
        lock.unlock()

        let tuning = tunings[regIndex]
        let cutoff = min(
            9000.0,
            max(700.0, tuning.baseCutoff + tuning.cutoffRange * currentPressure + currentDirection * 340.0)
        )
        lp.setLowpass(freq: cutoff, q: 0.78, sr: sr)
        let pitchFactor = pow(2.0, currentDirection * 2.4 / 1200.0)
        let pAmp = tPressure > currentPressure ? pressureAttackCoeff : pressureReleaseCoeff
        let pushAmount = max(0.0, -currentDirection)
        let panAngle = (currentDirection * 0.14 + 1.0) * 0.25 * Double.pi
        let leftPan = cos(panAngle) * 1.4142135623730951
        let rightPan = sin(panAngle) * 1.4142135623730951
        let dryGain = 0.95
        let wetGain = 0.75
        let dt = 1.0 / sr
        var blockPeak = 0.0
        var blockSumSquares = 0.0

        for frame in 0..<frameCount {
            currentPressure = tPressure + (currentPressure - tPressure) * pAmp
            if currentPressure < 0.00002 { currentPressure = 0 }
            currentDirection = tDirection + (currentDirection - tDirection) * directionCoeff

            let pressure = currentPressure
            let amp = pressure * Self.voiceGain
            var mix = 0.0

            if !voices.isEmpty {
                for vi in 0..<Self.maxVoices where voices[vi].active {
                    let targetEnv = voices[vi].gate ? 1.0 : 0.0
                    let env = targetEnv + (voices[vi].env - targetEnv) * (voices[vi].gate ? attackCoeff : releaseCoeff)
                    voices[vi].env = env
                    voices[vi].age += dt
                    if !voices[vi].gate && env < 0.00035 {
                        voices[vi].active = false
                        continue
                    }
                    guard amp > 0.00001 else { continue }

                    let activeLevel = env * voices[vi].level
                    var voiceMix = 0.0

                    if voices[vi].g0 > 0 {
                        let inc = voices[vi].inc0 * pitchFactor
                        var phase = voices[vi].p0 + inc
                        if phase >= 1 { phase -= 1 }
                        voices[vi].p0 = phase
                        voiceMix += Self.oscillator(phase, inc) * voices[vi].g0
                    }
                    if voices[vi].g1 > 0 {
                        let inc = voices[vi].inc1 * pitchFactor
                        var phase = voices[vi].p1 + inc
                        if phase >= 1 { phase -= 1 }
                        voices[vi].p1 = phase
                        voiceMix += Self.oscillator(phase, inc) * voices[vi].g1
                    }
                    if voices[vi].g2 > 0 {
                        let inc = voices[vi].inc2 * pitchFactor
                        var phase = voices[vi].p2 + inc
                        if phase >= 1 { phase -= 1 }
                        voices[vi].p2 = phase
                        voiceMix += Self.oscillator(phase, inc) * voices[vi].g2
                    }
                    if voices[vi].g3 > 0 {
                        let inc = voices[vi].inc3 * pitchFactor
                        var phase = voices[vi].p3 + inc
                        if phase >= 1 { phase -= 1 }
                        voices[vi].p3 = phase
                        voiceMix += Self.oscillator(phase, inc) * voices[vi].g3
                    }

                    // Pushing the bellows warms the tone with a quiet sub-octave reed.
                    if pushAmount > 0.001 {
                        let inc = voices[vi].subInc * pitchFactor
                        var phase = voices[vi].subPhase + inc
                        if phase >= 1 { phase -= 1 }
                        voices[vi].subPhase = phase
                        voiceMix += Self.oscillator(phase, inc) * 0.17 * pushAmount
                    }

                    mix += voiceMix * activeLevel
                }
            }

            if amp > 0.00001 {
                mix *= amp
                let noiseAmount = pressure * pressure * 0.030
                if noiseAmount > 0.000001 {
                    rng ^= rng << 13
                    rng ^= rng >> 17
                    rng ^= rng << 5
                    mix += (Double(Int32(bitPattern: rng)) / 2147483648.0) * noiseAmount
                }
            }

            // Shared accordion body: DC/rumble filter, two nasal resonances, pressure-linked low-pass.
            var filtered = hp.process(mix)
            filtered = peak1.process(filtered)
            filtered = peak2.process(filtered)
            filtered = lp.process(filtered)

            let saturated = tanh(filtered * 1.15) * 0.86
            let wet = reverb.process(saturated)
            let outL = saturated * leftPan * dryGain + wet.0 * wetGain
            let outR = saturated * rightPan * dryGain + wet.1 * wetGain
            let sampleL = Double(Float(max(-0.985, min(0.985, outL))))
            let sampleR = Double(Float(max(-0.985, min(0.985, outR))))
            left[frame] = Float(sampleL)
            right[frame] = Float(sampleR)
            blockPeak = max(blockPeak, abs(sampleL), abs(sampleR))
            blockSumSquares += sampleL * sampleL + sampleR * sampleR
        }

        lock.lock()
        meterPeak = blockPeak
        meterRMS = sqrt(blockSumSquares / Double(max(1, frameCount * 2)))
        lock.unlock()
    }

    // MARK: Oscillator

    @inline(__always)
    private static func polyBlep(_ t: Double, _ dt: Double) -> Double {
        if t < dt {
            let x = t / dt
            return x + x - x * x - 1.0
        } else if t > 1.0 - dt {
            let x = (t - 1.0) / dt
            return x * x + x + x + 1.0
        }
        return 0.0
    }

    /// A slightly hollow free-reed waveform: 78% band-limited saw + 22% band-limited square.
    @inline(__always)
    private static func oscillator(_ phase: Double, _ inc: Double) -> Double {
        let saw = 2.0 * phase - 1.0 - polyBlep(phase, inc)
        var shifted = phase + 0.5
        if shifted >= 1.0 { shifted -= 1.0 }
        let shiftedSaw = 2.0 * shifted - 1.0 - polyBlep(shifted, inc)
        let square = saw - shiftedSaw
        return saw * 0.78 + square * 0.22
    }
}

// MARK: - Biquad filter

private struct Biquad {
    private var b0 = 1.0
    private var b1 = 0.0
    private var b2 = 0.0
    private var a1 = 0.0
    private var a2 = 0.0
    private var z1 = 0.0
    private var z2 = 0.0

    @inline(__always)
    mutating func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    mutating func reset() {
        z1 = 0
        z2 = 0
    }

    mutating func setLowpass(freq: Double, q: Double, sr: Double) {
        let f = min(max(freq, 20.0), sr * 0.45)
        let w0 = 2.0 * Double.pi * f / sr
        let cs = cos(w0)
        let sn = sin(w0)
        let alpha = sn / (2.0 * q)
        let a0 = 1.0 + alpha
        b0 = ((1.0 - cs) * 0.5) / a0
        b1 = (1.0 - cs) / a0
        b2 = b0
        a1 = (-2.0 * cs) / a0
        a2 = (1.0 - alpha) / a0
    }

    mutating func setHighpass(freq: Double, q: Double, sr: Double) {
        let f = min(max(freq, 10.0), sr * 0.45)
        let w0 = 2.0 * Double.pi * f / sr
        let cs = cos(w0)
        let sn = sin(w0)
        let alpha = sn / (2.0 * q)
        let a0 = 1.0 + alpha
        b0 = ((1.0 + cs) * 0.5) / a0
        b1 = -(1.0 + cs) / a0
        b2 = b0
        a1 = (-2.0 * cs) / a0
        a2 = (1.0 - alpha) / a0
    }

    mutating func setPeaking(freq: Double, q: Double, gainDB: Double, sr: Double) {
        let f = min(max(freq, 20.0), sr * 0.45)
        let w0 = 2.0 * Double.pi * f / sr
        let cs = cos(w0)
        let sn = sin(w0)
        let alpha = sn / (2.0 * q)
        let a = pow(10.0, gainDB / 40.0)
        let a0 = 1.0 + alpha / a
        b0 = (1.0 + alpha * a) / a0
        b1 = (-2.0 * cs) / a0
        b2 = (1.0 - alpha * a) / a0
        a1 = (-2.0 * cs) / a0
        a2 = (1.0 - alpha / a) / a0
    }
}

// MARK: - Freeverb-style stereo room

/// A compact Freeverb-inspired reverb (8 damped comb filters + 4 all-pass filters
/// per channel, with a small stereo delay offset). Runs on the audio thread and
/// matches the offline renderer exactly, so the preview WAV sounds like the app.
private final class Freeverb {
    private let combCount = 8
    private let allpassCount = 4

    private var combBufL: [Double]
    private var combBufR: [Double]
    private var combOffL: [Int]
    private var combOffR: [Int]
    private var combLenL: [Int]
    private var combLenR: [Int]
    private var combPosL: [Int]
    private var combPosR: [Int]
    private var filterL: [Double]
    private var filterR: [Double]

    private var apBufL: [Double]
    private var apBufR: [Double]
    private var apOffL: [Int]
    private var apOffR: [Int]
    private var apLenL: [Int]
    private var apLenR: [Int]
    private var apPosL: [Int]
    private var apPosR: [Int]

    private let feedback: Double
    private let damp1: Double
    private let damp2: Double
    private let inputGain: Double

    init(sampleRate: Double, feedback: Double = 0.885, damp: Double = 0.27, inputGain: Double = 0.018) {
        let scale = sampleRate / 44100.0
        let combTunings = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617]
        let allpassTunings = [556, 441, 341, 225]
        let spread = max(1, Int((23.0 * scale).rounded()))

        var cOffL: [Int] = []
        var cOffR: [Int] = []
        var cLenL: [Int] = []
        var cLenR: [Int] = []
        var totalL = 0
        var totalR = 0
        for tuning in combTunings {
            let lenL = max(8, Int((Double(tuning) * scale).rounded()))
            let lenR = lenL + spread
            cOffL.append(totalL)
            cOffR.append(totalR)
            cLenL.append(lenL)
            cLenR.append(lenR)
            totalL += lenL
            totalR += lenR
        }
        self.combBufL = [Double](repeating: 0, count: totalL)
        self.combBufR = [Double](repeating: 0, count: totalR)
        self.combOffL = cOffL
        self.combOffR = cOffR
        self.combLenL = cLenL
        self.combLenR = cLenR
        self.combPosL = [Int](repeating: 0, count: combTunings.count)
        self.combPosR = [Int](repeating: 0, count: combTunings.count)
        self.filterL = [Double](repeating: 0, count: combTunings.count)
        self.filterR = [Double](repeating: 0, count: combTunings.count)

        var aOffL: [Int] = []
        var aOffR: [Int] = []
        var aLenL: [Int] = []
        var aLenR: [Int] = []
        var aTotalL = 0
        var aTotalR = 0
        for tuning in allpassTunings {
            let lenL = max(8, Int((Double(tuning) * scale).rounded()))
            let lenR = lenL + spread
            aOffL.append(aTotalL)
            aOffR.append(aTotalR)
            aLenL.append(lenL)
            aLenR.append(lenR)
            aTotalL += lenL
            aTotalR += lenR
        }
        self.apBufL = [Double](repeating: 0, count: aTotalL)
        self.apBufR = [Double](repeating: 0, count: aTotalR)
        self.apOffL = aOffL
        self.apOffR = aOffR
        self.apLenL = aLenL
        self.apLenR = aLenR
        self.apPosL = [Int](repeating: 0, count: allpassTunings.count)
        self.apPosR = [Int](repeating: 0, count: allpassTunings.count)

        self.feedback = feedback
        self.damp1 = damp
        self.damp2 = 1.0 - damp
        self.inputGain = inputGain
    }

    func reset() {
        for i in combBufL.indices { combBufL[i] = 0 }
        for i in combBufR.indices { combBufR[i] = 0 }
        for i in combPosL.indices { combPosL[i] = 0 }
        for i in combPosR.indices { combPosR[i] = 0 }
        for i in filterL.indices { filterL[i] = 0; filterR[i] = 0 }
        for i in apBufL.indices { apBufL[i] = 0 }
        for i in apBufR.indices { apBufR[i] = 0 }
        for i in apPosL.indices { apPosL[i] = 0 }
        for i in apPosR.indices { apPosR[i] = 0 }
    }

    @inline(__always)
    func process(_ input: Double) -> (Double, Double) {
        let x = input * inputGain
        var outL = 0.0
        var outR = 0.0

        for i in 0..<combCount {
            let posL = combPosL[i]
            let idxL = combOffL[i] + posL
            let bL = combBufL[idxL]
            let filteredL = bL * damp2 + filterL[i] * damp1
            filterL[i] = filteredL
            combBufL[idxL] = x + filteredL * feedback
            combPosL[i] = posL + 1 == combLenL[i] ? 0 : posL + 1
            outL += bL

            let posR = combPosR[i]
            let idxR = combOffR[i] + posR
            let bR = combBufR[idxR]
            let filteredR = bR * damp2 + filterR[i] * damp1
            filterR[i] = filteredR
            combBufR[idxR] = x + filteredR * feedback
            combPosR[i] = posR + 1 == combLenR[i] ? 0 : posR + 1
            outR += bR
        }

        for i in 0..<allpassCount {
            let posL = apPosL[i]
            let idxL = apOffL[i] + posL
            let bL = apBufL[idxL]
            apBufL[idxL] = outL + bL * 0.5
            outL = bL - outL
            apPosL[i] = posL + 1 == apLenL[i] ? 0 : posL + 1

            let posR = apPosR[i]
            let idxR = apOffR[i] + posR
            let bR = apBufR[idxR]
            apBufR[idxR] = outR + bR * 0.5
            outR = bR - outR
            apPosR[i] = posR + 1 == apLenR[i] ? 0 : posR + 1
        }

        return (outL, outR)
    }
}
