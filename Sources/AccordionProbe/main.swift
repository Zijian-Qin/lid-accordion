import AccordionCore
import Foundation

// A tiny developer utility:
//   accordion-probe --lid                 live-test the hinge sensor
//   accordion-probe --render-demo out.wav render the built-in demo offline
//   accordion-probe --help

func printHelp() {
    print(
        """
        accordion-probe — developer helper for 手风琴 (Lid Accordion)

        USAGE
          accordion-probe --lid
              Read the lid-angle sensor for 4 seconds and report what it sees.

          accordion-probe --render-demo <output.wav>
              Render the built-in "Valse du Lid" demo offline at 48 kHz / 16-bit stereo,
              using the exact same DSP, bellows model and score as the app.

          accordion-probe --analyze
              Print steady-state loudness for every note and register (DSP tuning aid).

          accordion-probe --help
        """
    )
}

func runLidProbe() {
    let sensor = LidSensor()
    let lock = NSLock()
    var readings: [Double] = []
    var lastReported = Date()
    var statusSeen = false

    sensor.onStatus = { status in
        switch status {
        case .connected(let precise):
            print("sensor connected — precision: \(precise ? "0.01° (report 7)" : "1° (report 1)")")
        case .unavailable(let reason):
            print("sensor unavailable — \(reason)")
        }
        statusSeen = true
    }
    sensor.onReading = { reading in
        lock.lock()
        readings.append(reading.angle)
        lock.unlock()
    }

    let start = Date()
    sensor.start()
    while Date().timeIntervalSince(start) < 4.0 {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        if readings.count > 0, Date().timeIntervalSince(lastReported) > 1.0 {
            lastReported = Date()
            lock.lock()
            let latest = readings.last ?? 0
            lock.unlock()
            print(String(format: "  reading: %.2f°", latest))
        }
    }
    sensor.stop()

    lock.lock()
    let snapshot = readings
    lock.unlock()
    guard let minValue = snapshot.min(), let maxValue = snapshot.max(), let last = snapshot.last else {
        print(statusSeen ? "No readings received." : "Sensor did not report a status.")
        exit(1)
    }
    print(String(format: "readings: %d over 4 s (%.1f Hz emitted) | min %.2f° | max %.2f° | last %.2f°",
                 snapshot.count, Double(snapshot.count) / 4.0, minValue, maxValue, last))
}

// MARK: - Offline rendering

func renderDemo(to path: String) {
    let sampleRate = 48000
    let controlRate = 60
    let blockFrames = sampleRate / controlRate
    let totalFrames = Int((DemoScore.duration + 1.1) * Double(sampleRate))
    var left = [Float](repeating: 0, count: totalFrames)
    var right = [Float](repeating: 0, count: totalFrames)

    let dsp = AccordionDSP(sampleRate: Double(sampleRate))
    var hinge = HingeEngine()
    hinge.reset(angle: DemoScore.bellowsAngle(at: 0), at: 0)

    var active = Set<Int>()
    var frame = 0
    while frame < totalFrames {
        let frames = min(blockFrames, totalFrames - frame)
        let time = Double(frame) / Double(sampleRate)
        let insideDemo = time < DemoScore.duration
        let demoTime = min(time, DemoScore.duration)

        if insideDemo {
            let desired = DemoScore.activeSemitones(at: demoTime)
            for semitone in active.subtracting(desired).sorted() {
                dsp.noteOff(midi: 60 + semitone)
            }
            for semitone in desired.subtracting(active).sorted() {
                dsp.noteOn(midi: 60 + semitone, register: .musette)
            }
            active = desired
            let snapshot = hinge.update(angle: DemoScore.bellowsAngle(at: demoTime), at: time)
            dsp.setBellows(
                pressure: snapshot.pressure,
                direction: snapshot.direction,
                speed: snapshot.speed,
                registerIndex: RegisterID.musette.rawValue
            )
        } else {
            if !active.isEmpty {
                for semitone in active.sorted() {
                    dsp.noteOff(midi: 60 + semitone)
                }
                active.removeAll()
            }
            dsp.setBellows(pressure: 0, direction: 0, speed: 0, registerIndex: RegisterID.musette.rawValue)
        }

        left.withUnsafeMutableBufferPointer { lp in
            right.withUnsafeMutableBufferPointer { rp in
                dsp.render(
                    frameCount: frames,
                    left: lp.baseAddress!.advanced(by: frame),
                    right: rp.baseAddress!.advanced(by: frame)
                )
            }
        }
        frame += frames
    }

    var peak = 0.0
    var sumSquares = 0.0
    for i in 0..<totalFrames {
        let l = Double(left[i])
        let r = Double(right[i])
        peak = max(peak, abs(l), abs(r))
        sumSquares += l * l + r * r
    }
    let rms = sqrt(sumSquares / Double(totalFrames * 2))

    let wav = makeWAV(left: left, right: right, sampleRate: sampleRate)
    do {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try wav.write(to: url)
    } catch {
        fputs("Failed to write \(path): \(error)\n", stderr)
        exit(1)
    }
    print(String(format: "rendered %.2f s → %@", Double(totalFrames) / Double(sampleRate), path))
    print(String(format: "peak: %.3f (%.2f dBFS) | RMS: %.4f (%.2f dBFS) | samples near limit: %d",
                 peak, 20 * log10(max(peak, 1e-9)), rms, 20 * log10(max(rms, 1e-9)),
                 left.filter { abs($0) >= 0.98 }.count + right.filter { abs($0) >= 0.98 }.count))
}

func analyzeDSP() {
    let sr = 48000
    let seconds = 1.2
    let frames = Int(Double(sr) * seconds)
    let skip = Int(Double(sr) * 0.45)
    print("register   midi name   dir    RMS     peak   L/R rms")
    for register in Registers.all {
        for midi in [60, 67, 76] {
            var line = String(format: "%-10@ %3d  %-4@", register.frenchName as NSString, midi, PianoNote.displayName(midi: midi) as NSString)
            var rmsValues: [Double] = []
            for direction in [1.0, -1.0] {
                let dsp = AccordionDSP(sampleRate: Double(sr))
                dsp.noteOn(midi: midi, register: register.id)
                dsp.setBellows(pressure: 1.0, direction: direction, speed: 150, registerIndex: register.id.rawValue)
                var left = [Float](repeating: 0, count: frames)
                var right = [Float](repeating: 0, count: frames)
                var frame = 0
                while frame < frames {
                    let n = min(1024, frames - frame)
                    left.withUnsafeMutableBufferPointer { lp in
                        right.withUnsafeMutableBufferPointer { rp in
                            dsp.render(frameCount: n, left: lp.baseAddress!.advanced(by: frame), right: rp.baseAddress!.advanced(by: frame))
                        }
                    }
                    frame += n
                }
                var peak = 0.0
                var l2 = 0.0
                var r2 = 0.0
                for i in skip..<frames {
                    peak = max(peak, Double(abs(left[i])), Double(abs(right[i])))
                    l2 += Double(left[i] * left[i])
                    r2 += Double(right[i] * right[i])
                }
                let count = Double(frames - skip)
                let rmsL = sqrt(l2 / count)
                let rmsR = sqrt(r2 / count)
                let rms = sqrt((l2 + r2) / (2 * count))
                rmsValues.append(20 * log10(max(rms, 1e-9)))
                line += String(format: "  %+.0f   %5.1f  %5.2f   %.2f/%.2f", direction, 20 * log10(max(rms, 1e-9)), peak, rmsL, rmsR)
            }
            print(line)
        }
    }
}

func makeWAV(left: [Float], right: [Float], sampleRate: Int) -> Data {
    let frames = min(left.count, right.count)
    let dataSize = frames * 4
    var data = Data()
    data.append(contentsOf: Array("RIFF".utf8))
    appendLE(UInt32(36 + dataSize), to: &data)
    data.append(contentsOf: Array("WAVEfmt ".utf8))
    appendLE(UInt32(16), to: &data)
    appendLE(UInt16(1), to: &data) // PCM
    appendLE(UInt16(2), to: &data) // stereo
    appendLE(UInt32(sampleRate), to: &data)
    appendLE(UInt32(sampleRate * 4), to: &data) // byte rate
    appendLE(UInt16(4), to: &data) // block align
    appendLE(UInt16(16), to: &data) // bits per sample
    data.append(contentsOf: Array("data".utf8))
    appendLE(UInt32(dataSize), to: &data)
    for i in 0..<frames {
        let l = Int16(max(-1.0, min(1.0, Double(left[i]))) * 32767.0)
        let r = Int16(max(-1.0, min(1.0, Double(right[i]))) * 32767.0)
        appendLE(l, to: &data)
        appendLE(r, to: &data)
    }
    return data
}

func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
    var little = value.littleEndian
    withUnsafeBytes(of: &little) { bytes in
        data.append(contentsOf: bytes)
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "--lid":
    runLidProbe()
case "--render-demo":
    guard arguments.count >= 2 else {
        fputs("Missing output path. Try --help\n", stderr)
        exit(2)
    }
    renderDemo(to: arguments[1])
case "--analyze":
    analyzeDSP()
case "--help", "-h", nil:
    printHelp()
default:
    fputs("Unknown argument: \(arguments[0]). Try --help\n", stderr)
    exit(2)
}
