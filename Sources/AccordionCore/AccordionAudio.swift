import AVFoundation
import Foundation

/// Thin AVAudioEngine wrapper around `AccordionDSP`.
public final class AccordionAudio {
    public let dsp: AccordionDSP
    public private(set) var isRunning = false
    public private(set) var lastError: String?

    private let engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private var configured = false
    private let stateLock = NSLock()

    public init() {
        dsp = AccordionDSP(sampleRate: 48000)
    }

    deinit {
        stop()
    }

    /// Starts the engine. Returns true if audio is running.
    public func start() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        if isRunning { return true }

        if !configured {
            let outputFormat = engine.outputNode.outputFormat(forBus: 0)
            var rate = outputFormat.sampleRate
            if !rate.isFinite || rate < 8000 {
                rate = 48000
            }
            guard let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: rate,
                channels: 2,
                interleaved: false
            ) else {
                lastError = "无法创建音频格式"
                return false
            }

            dsp.setSampleRate(rate)
            let dspRef = dsp
            let node = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
                let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
                guard buffers.count >= 2,
                      let leftData = buffers[0].mData,
                      let rightData = buffers[1].mData
                else {
                    return noErr
                }
                let left = leftData.assumingMemoryBound(to: Float.self)
                let right = rightData.assumingMemoryBound(to: Float.self)
                dspRef.render(frameCount: Int(frameCount), left: left, right: right)
                return noErr
            }
            sourceNode = node
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            engine.mainMixerNode.outputVolume = 0.92
            engine.prepare()
            configured = true
        }

        do {
            try engine.start()
            isRunning = true
            lastError = nil
            return true
        } catch {
            isRunning = false
            lastError = error.localizedDescription
            return false
        }
    }

    public func stop() {
        stateLock.lock()
        defer { stateLock.unlock() }
        if engine.isRunning {
            engine.stop()
        }
        isRunning = false
    }

    public func noteOn(midi: Int, register: RegisterID) {
        dsp.noteOn(midi: midi, register: register)
    }

    public func noteOff(midi: Int) {
        dsp.noteOff(midi: midi)
    }

    public func setBellows(pressure: Double, direction: Double, speed: Double, register: RegisterID) {
        dsp.setBellows(
            pressure: pressure,
            direction: direction,
            speed: speed,
            registerIndex: register.rawValue
        )
    }

    public func allNotesOff() {
        dsp.allNotesOff()
    }

    public func panic() {
        dsp.panic()
    }
}
