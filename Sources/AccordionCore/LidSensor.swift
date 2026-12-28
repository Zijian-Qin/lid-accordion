import Foundation
import IOKit.hid

/// Reads the MacBook lid angle from the Apple SPU lid-angle sensor ("las").
///
/// There is no public API for this sensor. The HID identifiers and feature-report
/// layout are documented by the reverse-engineering work in Sam Gold's
/// LidAngleSensor project and subsequent open-source projects:
///   vendor 0x05AC, sensor page 0x0020, usage 0x008A.
///   Feature report 7 -> angle in hundredths of a degree (little-endian UInt32 at byte 1).
///   Feature report 1 -> angle in whole degrees (little-endian UInt16 at byte 1).
///
/// The sensor refreshes at roughly 9–10 Hz and has a small amount of quantisation
/// jitter, so this reader polls at 120 Hz and emits every change (plus a heartbeat).
/// All callbacks are delivered on the main queue.
public final class LidSensor {
    public struct Reading: Sendable {
        public let angle: Double
        public let timestamp: Double
        public let precise: Bool
    }

    public enum Status: Equatable, Sendable {
        case connected(precise: Bool)
        case unavailable(reason: String)
    }

    public var onReading: ((Reading) -> Void)?
    public var onStatus: ((Status) -> Void)?

    private static let appleVendorID = 0x05AC
    private static let lidSensorProductID = 0x8104
    private static let sensorUsagePage = 0x0020
    private static let orientationUsage = 0x008A
    private static let pollInterval: TimeInterval = 1.0 / 120.0
    private static let heartbeatInterval: TimeInterval = 0.25
    private static let maxConsecutiveFailures = 36

    private let queue = DispatchQueue(label: "local.lidaccordion.sensor", qos: .userInteractive)
    private var pollTimer: DispatchSourceTimer?
    private var retryTimer: DispatchSourceTimer?
    private var manager: IOHIDManager?
    private var device: IOHIDDevice?
    private var precise = false
    private var running = false
    private var failures = 0
    private var lastAngle: Double?
    private var lastEmitTime: Double = 0
    private var isConnected = false

    public init() {}

    deinit {
        stop()
    }

    public func start() {
        queue.async { [weak self] in
            guard let self, !self.running else { return }
            self.running = true
            self.connect()
        }
    }

    public func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.running = false
            self.teardown(notify: false)
        }
    }

    // MARK: - Connection

    private func connect() {
        guard running, device == nil else { return }
        retryTimer?.cancel()
        retryTimer = nil

        // Prefer the exact known product + usage, then loosen to vendor + usage.
        let strict: [String: Any] = [
            kIOHIDVendorIDKey as String: Self.appleVendorID,
            kIOHIDProductIDKey as String: Self.lidSensorProductID,
            kIOHIDDeviceUsagePageKey as String: Self.sensorUsagePage,
            kIOHIDDeviceUsageKey as String: Self.orientationUsage,
        ]
        let loose: [String: Any] = [
            kIOHIDVendorIDKey as String: Self.appleVendorID,
            kIOHIDDeviceUsagePageKey as String: Self.sensorUsagePage,
            kIOHIDDeviceUsageKey as String: Self.orientationUsage,
        ]

        for matching in [strict, loose] {
            if let (manager, device, precise) = openFirstSensor(matching: matching) {
                self.manager = manager
                self.device = device
                self.precise = precise
                self.failures = 0
                self.isConnected = true
                self.lastAngle = nil
                emitStatus(.connected(precise: precise))
                if let angle = Self.readAngle(device, precise: precise) {
                    self.lastAngle = angle
                    self.lastEmitTime = ProcessInfo.processInfo.systemUptime
                    emitReading(angle, precise: precise)
                }
                startPolling()
                return
            }
        }

        emitStatus(.unavailable(reason: "未找到铰链角度传感器"))
        scheduleRetry()
    }

    private func openFirstSensor(matching: [String: Any]) -> (IOHIDManager, IOHIDDevice, Bool)? {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
        let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard openResult == kIOReturnSuccess else {
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            return nil
        }
        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>, !devices.isEmpty else {
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            return nil
        }
        for candidate in devices {
            guard IOHIDDeviceOpen(candidate, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { continue }
            var resolvedPrecise = false
            var resolvedAngle: Double?
            if let angle = Self.readAngle(candidate, precise: true) {
                resolvedPrecise = true
                resolvedAngle = angle
            } else if let angle = Self.readAngle(candidate, precise: false) {
                resolvedPrecise = false
                resolvedAngle = angle
            }
            if resolvedAngle != nil {
                return (manager, candidate, resolvedPrecise)
            }
            IOHIDDeviceClose(candidate, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        return nil
    }

    private func startPolling() {
        pollTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(
            deadline: .now(),
            repeating: Self.pollInterval,
            leeway: .microseconds(500)
        )
        timer.setEventHandler { [weak self] in self?.poll() }
        timer.resume()
        pollTimer = timer
    }

    private func scheduleRetry() {
        guard running, retryTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2.0, repeating: 2.0, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in self?.connect() }
        timer.resume()
        retryTimer = timer
    }

    private func poll() {
        guard running, let device else { return }
        guard let angle = Self.readAngle(device, precise: precise) else {
            failures += 1
            if failures >= Self.maxConsecutiveFailures {
                teardown(notify: true, reason: "铰链传感器暂时无响应")
            }
            return
        }
        if !isConnected {
            isConnected = true
            emitStatus(.connected(precise: precise))
        }
        failures = 0
        let now = ProcessInfo.processInfo.systemUptime
        if lastAngle == nil || abs(angle - (lastAngle ?? 0)) > 0.0001 || now - lastEmitTime >= Self.heartbeatInterval {
            lastAngle = angle
            lastEmitTime = now
            emitReading(angle, precise: precise)
        }
    }

    private func teardown(notify: Bool, reason: String? = nil) {
        pollTimer?.cancel()
        pollTimer = nil
        retryTimer?.cancel()
        retryTimer = nil
        if let device {
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        if let manager {
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        device = nil
        manager = nil
        precise = false
        failures = 0
        lastAngle = nil
        let wasConnected = isConnected
        isConnected = false
        if notify, wasConnected {
            emitStatus(.unavailable(reason: reason ?? "铰链传感器已断开"))
        }
        if running {
            scheduleRetry()
        }
    }

    // MARK: - HID report parsing

    private static func readAngle(_ device: IOHIDDevice, precise: Bool) -> Double? {
        var bytes = [UInt8](repeating: 0, count: 8)
        var length = CFIndex(bytes.count)
        let reportID: CFIndex = precise ? 7 : 1
        let result = IOHIDDeviceGetReport(
            device,
            kIOHIDReportTypeFeature,
            reportID,
            &bytes,
            &length
        )
        guard result == kIOReturnSuccess else { return nil }

        if precise {
            guard length >= 5 else { return nil }
            let raw = UInt32(bytes[1])
                | (UInt32(bytes[2]) << 8)
                | (UInt32(bytes[3]) << 16)
                | (UInt32(bytes[4]) << 24)
            let angle = Double(raw) / 100.0
            guard angle.isFinite, angle >= 0, angle <= 180 else { return nil }
            return angle
        } else {
            guard length >= 3 else { return nil }
            let raw = UInt16(bytes[1]) | (UInt16(bytes[2]) << 8)
            let angle = Double(raw)
            guard angle.isFinite, angle >= 0, angle <= 180 else { return nil }
            return angle
        }
    }

    // MARK: - Emitting

    private func emitStatus(_ status: Status) {
        DispatchQueue.main.async { [weak self] in
            self?.onStatus?(status)
        }
    }

    private func emitReading(_ angle: Double, precise: Bool) {
        let reading = Reading(
            angle: angle,
            timestamp: ProcessInfo.processInfo.systemUptime,
            precise: precise
        )
        DispatchQueue.main.async { [weak self] in
            self?.onReading?(reading)
        }
    }
}
