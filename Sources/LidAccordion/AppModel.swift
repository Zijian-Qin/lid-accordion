import AppKit
import AccordionCore
import Combine
import Foundation

enum SensorState: Equatable {
    case connecting
    case connected(precise: Bool)
    case unavailable
}

/// Main-thread application model: hardware lid input, simulated bellows, demo
/// playback, key/mouse note state, and the audio engine.
final class AppModel: ObservableObject {
    static let simulatedSpeed = 92.0
    static let minPlayableAngle = 18.0
    static let maxPlayableAngle = 140.0
    static let minOctaveShift = -2
    static let maxOctaveShift = 2

    // MARK: Published UI state

    @Published private(set) var angle: Double = 90
    @Published private(set) var displayAngle: Double = 90
    @Published private(set) var speed: Double = 0
    @Published private(set) var pressure: Double = 0
    @Published private(set) var direction: Double = 0
    @Published private(set) var heldNotes: Set<Int> = []
    @Published private(set) var registerID: RegisterID = .musette
    @Published private(set) var octaveShift: Int = 0
    @Published private(set) var sensorState: SensorState = .connecting
    @Published private(set) var simulateMode = false
    @Published private(set) var demoActive = false
    @Published private(set) var demoProgress: Double = 0
    @Published private(set) var audioReady = false
    @Published private(set) var audioError: String?

    // MARK: Derived UI state

    var register: AccordionRegister { Registers.register(registerID) }
    var isSensorConnected: Bool {
        if case .connected = sensorState { return true }
        return false
    }

    /// Single quiet word shown in the stage corner: 实时 / 模拟 / 演示 / 连接中.
    var modeLabel: String {
        if demoActive { return "演示" }
        if simulateMode { return "模拟" }
        switch sensorState {
        case .connected: return "实时"
        case .connecting: return "连接中"
        case .unavailable: return "离线"
        }
    }

    /// One short contextual line for the stage. It disappears as soon as a note
    /// sounds or the demo plays, keeping the interface quiet while performing.
    var sceneHint: String? {
        if audioError != nil { return "音频未启动，点击琴键重试" }
        if demoActive { return nil }
        let keysHeld = !heldNotes.isEmpty
        if keysHeld && pressure > 0.025 { return nil }
        if keysHeld {
            if simulateMode || !isSensorConnected { return "按住 ← / → 推拉风箱" }
            return "开合屏幕，让风箱送气"
        }
        if pressure > 0.025 { return "按住琴键发声" }
        if simAuto { return "未检测到铰链 · 用 ← / → 模拟风箱" }
        if simulateMode { return "按住 ← / → 推拉 · 同时按琴键" }
        switch sensorState {
        case .connecting:
            return "正在连接铰链"
        case .unavailable:
            return "未检测到铰链"
        case .connected:
            break
        }
        if angle < 22 { return "别把屏幕合到底" }
        return "按住琴键，开合屏幕"
    }

    var octaveRangeLabel: String {
        PianoNote.rangeLabel(shift: octaveShift)
    }

    // MARK: Private state

    private let audio = AccordionAudio()
    private let sensor = LidSensor()
    private let hinge = HingeEngine()
    private var tickTimer: Timer?
    private var started = false
    private var lastTickTime: Double = 0
    private var lastAudioAttempt: Double = 0

    private var latestSensorAngle: Double = 90
    private var hasRealAngle = false
    private var sensorConnectedOnce = false
    private var simAngle: Double = 90
    private var simAuto = false
    private var arrowDown: Set<UInt16> = []

    private var heldKeyMidi: [UInt16: Int] = [:]
    private var pointerHeld: Set<Int> = []
    private var heldCounts: [Int: Int] = [:]
    private var demoHeld: Set<Int> = []
    private var demoStartTime: Double = 0

    /// True when arrows can move the virtual lid (simulation or no hardware).
    private var simulateCapable: Bool {
        simulateMode || !isSensorConnected
    }

    // MARK: Lifecycle

    init() {
        sensor.onStatus = { [weak self] status in
            self?.handleSensorStatus(status)
        }
        sensor.onReading = { [weak self] reading in
            self?.handleSensorReading(reading)
        }
    }

    deinit {
        tickTimer?.invalidate()
        sensor.stop()
        audio.stop()
    }

    func start() {
        guard !started else { return }
        started = true
        let now = currentTime()
        lastTickTime = now
        hinge.reset(angle: displayAngle, at: now, smoothedAngle: displayAngle)
        ensureAudio(force: true)
        sensor.start()

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer

        if ProcessInfo.processInfo.arguments.contains("--demo") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) { [weak self] in
                guard let self, self.started, !self.demoActive else { return }
                self.beginDemo()
            }
        }
    }

    func stop() {
        guard started else { return }
        started = false
        tickTimer?.invalidate()
        tickTimer = nil
        releaseAllInput()
        sensor.stop()
        audio.stop()
        audioReady = false
    }

    private func currentTime() -> Double {
        ProcessInfo.processInfo.systemUptime
    }

    private func ensureAudio(force: Bool = false) {
        if audio.isRunning {
            if !audioReady { audioReady = true }
            if audioError != nil { audioError = nil }
            return
        }
        let now = currentTime()
        if !force, now - lastAudioAttempt < 2.0 { return }
        lastAudioAttempt = now
        let ok = audio.start()
        audioReady = ok
        audioError = ok ? nil : (audio.lastError ?? "音频引擎启动失败")
    }

    // MARK: Sensor callbacks

    private func handleSensorStatus(_ status: LidSensor.Status) {
        switch status {
        case .connected(let precise):
            let reconnected = sensorConnectedOnce == false || sensorState != .connected(precise: precise)
            sensorConnectedOnce = true
            sensorState = .connected(precise: precise)
            if simAuto {
                simAuto = false
                simulateMode = false
                if !demoActive, reconnected {
                    resetHingeToCurrentInput()
                }
            }
        case .unavailable:
            sensorState = .unavailable
            if !simulateMode {
                simAuto = true
                simulateMode = true
                simAngle = clampPlayable(hasRealAngle ? latestSensorAngle : displayAngle)
                if !demoActive {
                    resetHingeToCurrentInput()
                }
            }
        }
    }

    private func handleSensorReading(_ reading: LidSensor.Reading) {
        let first = !hasRealAngle
        latestSensorAngle = reading.angle
        hasRealAngle = true
        if sensorState != .connected(precise: reading.precise) {
            sensorState = .connected(precise: reading.precise)
        }
        if first {
            simAngle = clampPlayable(reading.angle)
            if !demoActive, !simulateMode {
                hinge.reset(angle: reading.angle, at: currentTime(), smoothedAngle: displayAngle)
                setPublishedAngle(reading.angle)
            }
        }
    }

    // MARK: 60 Hz control loop

    private func tick() {
        guard started else { return }
        let now = currentTime()
        let dt = min(0.05, max(0.001, now - lastTickTime))
        lastTickTime = now

        if demoActive {
            let elapsed = now - demoStartTime
            if elapsed >= DemoScore.duration {
                stopDemo()
                return
            }
            let target = DemoScore.bellowsAngle(at: elapsed)
            syncDemoNotes(at: elapsed)
            let progress = min(1.0, elapsed / DemoScore.duration)
            if abs(progress - demoProgress) > 0.001 {
                demoProgress = progress
            }
            updateBellows(angle: target, at: now)
            return
        }

        var currentAngle = angle
        if simulateMode {
            let open = arrowDown.contains(ShortcutKey.arrowRight) || arrowDown.contains(ShortcutKey.arrowUp)
            let close = arrowDown.contains(ShortcutKey.arrowLeft) || arrowDown.contains(ShortcutKey.arrowDown)
            var delta = 0.0
            if open && !close { delta += Self.simulatedSpeed }
            if close && !open { delta -= Self.simulatedSpeed }
            if delta != 0 {
                simAngle = clampPlayable(simAngle + delta * dt)
            }
            currentAngle = simAngle
        } else if case .connected = sensorState {
            currentAngle = latestSensorAngle
        } else {
            // While connecting or briefly offline, hold the last known angle.
            currentAngle = angle
        }
        updateBellows(angle: currentAngle, at: now)
    }

    private func updateBellows(angle newAngle: Double, at time: Double) {
        let snapshot = hinge.update(angle: newAngle, at: time)
        setPublishedAngle(newAngle)
        if abs(displayAngle - snapshot.smoothedAngle) > 0.002 {
            displayAngle = snapshot.smoothedAngle
        }
        if abs(speed - snapshot.speed) > 0.05 {
            speed = snapshot.speed
        }
        if abs(pressure - snapshot.pressure) > 0.001 {
            pressure = snapshot.pressure
        }
        if abs(direction - snapshot.direction) > 0.002 {
            direction = snapshot.direction
        }
        audio.setBellows(
            pressure: snapshot.pressure,
            direction: snapshot.direction,
            speed: snapshot.speed,
            register: registerID
        )
        // If the simulated hinge is no longer within the playable range, keep visual state honest.
        if simulateMode && (newAngle < Self.minPlayableAngle || newAngle > Self.maxPlayableAngle) {
            simAngle = clampPlayable(newAngle)
        }
    }

    private func setPublishedAngle(_ newAngle: Double) {
        if abs(angle - newAngle) > 0.0005 {
            angle = newAngle
        }
    }

    private func resetHingeToCurrentInput() {
        let now = currentTime()
        let target = targetAngleForCurrentInput()
        audio.setBellows(pressure: 0, direction: 0, speed: 0, register: registerID)
        hinge.reset(angle: target, at: now, smoothedAngle: displayAngle)
        angle = target
        speed = 0
        pressure = 0
        direction = 0
    }

    private func targetAngleForCurrentInput() -> Double {
        if simulateMode { return simAngle }
        if case .connected = sensorState {
            return latestSensorAngle
        }
        return simAngle
    }

    private func clampPlayable(_ value: Double) -> Double {
        min(Self.maxPlayableAngle, max(Self.minPlayableAngle, value))
    }

    // MARK: Demo

    func toggleDemo() {
        if demoActive {
            stopDemo()
        } else {
            beginDemo()
        }
    }

    private func beginDemo() {
        ensureAudio()
        releaseAllUserNotes()
        if registerID != .musette {
            selectRegister(.musette)
        }
        let now = currentTime()
        let startAngle = DemoScore.bellowsAngle(at: 0)
        demoStartTime = now
        demoProgress = 0
        demoHeld.removeAll()
        demoActive = true
        hinge.reset(angle: startAngle, at: now, smoothedAngle: displayAngle)
        angle = startAngle
        speed = 0
        pressure = 0
        direction = 0
        audio.setBellows(pressure: 0, direction: 0, speed: 0, register: registerID)
        syncDemoNotes(at: 0)
    }

    private func stopDemo() {
        guard demoActive else { return }
        demoActive = false
        demoProgress = 0
        let releasing = demoHeld
        demoHeld.removeAll()
        for midi in releasing {
            release(midi: midi)
        }
        resetHingeToCurrentInput()
    }

    private func syncDemoNotes(at elapsed: Double) {
        let base = PianoNote.baseMIDI + octaveShift * 12
        let desired = Set(DemoScore.activeSemitones(at: elapsed).map { base + $0 })
        let toRelease = demoHeld.subtracting(desired)
        let toAcquire = desired.subtracting(demoHeld)
        for midi in toRelease.sorted() {
            demoHeld.remove(midi)
            release(midi: midi)
        }
        for midi in toAcquire.sorted() {
            demoHeld.insert(midi)
            acquire(midi: midi)
        }
    }

    // MARK: Registers & octave

    func chooseRegister(_ id: RegisterID) {
        if demoActive { stopDemo() }
        selectRegister(id)
    }

    private func selectRegister(_ id: RegisterID) {
        guard id != registerID else { return }
        registerID = id
        // Crossfade notes that are already held into the new reed set.
        for midi in heldCounts.keys.sorted() where (heldCounts[midi] ?? 0) > 0 {
            audio.noteOff(midi: midi)
            audio.noteOn(midi: midi, register: id)
        }
        audio.setBellows(pressure: pressure, direction: direction, speed: speed, register: id)
    }

    func stepOctave(_ delta: Int) {
        if demoActive { stopDemo() }
        changeOctave(by: delta)
    }

    private func changeOctave(by delta: Int) {
        let newShift = min(Self.maxOctaveShift, max(Self.minOctaveShift, octaveShift + delta))
        guard newShift != octaveShift else { return }
        releaseAllPointerNotes()

        var remapped: [UInt16: Int] = [:]
        for (keyCode, oldMidi) in heldKeyMidi {
            guard let note = PianoNote.byKeyCode[keyCode] else { continue }
            let newMidi = note.midi(shift: newShift)
            if newMidi != oldMidi {
                release(midi: oldMidi)
                acquire(midi: newMidi)
            }
            remapped[keyCode] = newMidi
        }
        heldKeyMidi = remapped
        octaveShift = newShift
    }

    // MARK: Simulation

    func toggleSimulate() {
        if demoActive { stopDemo() }
        if simulateMode {
            // Without hardware, simulation is the only input; stay in it.
            guard isSensorConnected else { return }
            simulateMode = false
            simAuto = false
            resetHingeToCurrentInput()
        } else {
            simulateMode = true
            simAuto = false
            simAngle = clampPlayable(displayAngle)
            resetHingeToCurrentInput()
        }
    }

    // MARK: Keyboard input

    /// Returns true if the event was consumed by the instrument.
    func handleKeyDown(_ keyCode: UInt16, isRepeat: Bool) -> Bool {
        if let note = PianoNote.byKeyCode[keyCode] {
            if isRepeat { return true }
            if heldKeyMidi[keyCode] != nil { return true }
            if demoActive { stopDemo() }
            let midi = note.midi(shift: octaveShift)
            heldKeyMidi[keyCode] = midi
            acquire(midi: midi)
            return true
        }

        if let registerIndex = ShortcutKey.registerKeys.firstIndex(of: keyCode) {
            if isRepeat { return true }
            if demoActive { stopDemo() }
            if let id = RegisterID(rawValue: registerIndex) {
                selectRegister(id)
            }
            return true
        }

        if keyCode == ShortcutKey.octaveDown || keyCode == ShortcutKey.octaveUp {
            if isRepeat { return true }
            if demoActive { stopDemo() }
            changeOctave(by: keyCode == ShortcutKey.octaveUp ? 1 : -1)
            return true
        }

        if keyCode == ShortcutKey.escape {
            if !isRepeat { emergencyStop() }
            return true
        }

        if ShortcutKey.isSimulationKey(keyCode) {
            guard simulateCapable else { return false }
            if isRepeat { return true }
            if demoActive { stopDemo() }
            arrowDown.insert(keyCode)
            return true
        }
        return false
    }

    /// Returns true if the event was consumed by the instrument.
    func handleKeyUp(_ keyCode: UInt16) -> Bool {
        if let midi = heldKeyMidi.removeValue(forKey: keyCode) {
            release(midi: midi)
            return true
        }
        if ShortcutKey.isSimulationKey(keyCode) {
            if arrowDown.remove(keyCode) != nil { return true }
            return simulateCapable
        }
        if PianoNote.byKeyCode[keyCode] != nil { return true }
        if ShortcutKey.registerKeys.contains(keyCode)
            || keyCode == ShortcutKey.octaveDown
            || keyCode == ShortcutKey.octaveUp
            || keyCode == ShortcutKey.escape {
            return true
        }
        return false
    }

    /// Called when the window loses key status so no note can get stuck.
    func releaseAllInput() {
        if demoActive { stopDemo() }
        releaseAllUserNotes()
        heldCounts.removeAll()
        heldNotes.removeAll()
        audio.allNotesOff()
        audio.setBellows(pressure: 0, direction: 0, speed: 0, register: registerID)
        resetHingeToCurrentInput()
    }

    private func emergencyStop() {
        if demoActive { stopDemo() }
        releaseAllUserNotes()
        heldCounts.removeAll()
        heldNotes.removeAll()
        arrowDown.removeAll()
        audio.panic()
        resetHingeToCurrentInput()
    }

    // MARK: On-screen keys

    func pointerDown(midi: Int) {
        if demoActive { stopDemo() }
        guard !pointerHeld.contains(midi) else { return }
        pointerHeld.insert(midi)
        acquire(midi: midi)
    }

    func pointerUp(midi: Int) {
        guard pointerHeld.remove(midi) != nil else { return }
        release(midi: midi)
    }

    private func releaseAllPointerNotes() {
        for midi in pointerHeld {
            release(midi: midi)
        }
        pointerHeld.removeAll()
    }

    private func releaseAllUserNotes() {
        for midi in heldKeyMidi.values {
            release(midi: midi)
        }
        heldKeyMidi.removeAll()
        releaseAllPointerNotes()
        arrowDown.removeAll()
    }

    // MARK: Note bookkeeping

    private func acquire(midi: Int) {
        let count = (heldCounts[midi] ?? 0) + 1
        heldCounts[midi] = count
        if count == 1 {
            ensureAudio()
            audio.noteOn(midi: midi, register: registerID)
            heldNotes.insert(midi)
        }
    }

    private func release(midi: Int) {
        guard let count = heldCounts[midi], count > 0 else { return }
        if count <= 1 {
            heldCounts.removeValue(forKey: midi)
            heldNotes.remove(midi)
            audio.noteOff(midi: midi)
        } else {
            heldCounts[midi] = count - 1
        }
    }

    func debugAudioLevels() -> (peak: Double, rms: Double) {
        audio.dsp.currentLevels()
    }
}
