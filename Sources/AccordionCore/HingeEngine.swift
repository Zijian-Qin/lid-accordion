import Foundation

/// Turns a noisy, low-rate lid angle stream into expressive bellows pressure.
///
/// The lid sensor updates at roughly 9–10 Hz and carries about ±0.04° of jitter.
/// We therefore estimate angular velocity with a sliding least-squares fit over
/// 180 ms, deadband small noise, and smooth pressure/direction. This gives a
/// latency of roughly 100 ms while avoiding phantom notes when the lid is still.
public final class HingeEngine {
    public struct Snapshot: Sendable, Equatable {
        public var angle: Double
        public var smoothedAngle: Double
        /// Signed angular velocity in degrees per second.
        public var speed: Double
        /// 0...1 bellows pressure.
        public var pressure: Double
        /// -1 (closing/pushing) ... +1 (opening/pulling).
        public var direction: Double
    }

    public static let deadbandSpeed = 4.5
    public static let fullSpeed = 130.0
    public static let windowSeconds = 0.18

    private struct Sample {
        let t: Double
        let angle: Double
    }

    private var history: [Sample] = []
    private var lastTime: Double?
    private var smoothedAngleValue = 90.0
    private var pressureValue = 0.0
    private var directionValue = 0.0
    private var snapshotValue = Snapshot(
        angle: 90,
        smoothedAngle: 90,
        speed: 0,
        pressure: 0,
        direction: 0
    )

    public var snapshot: Snapshot { snapshotValue }

    public init() {}

    /// Clears velocity history (used when switching between real, simulated and demo input).
    /// Passing `smoothedAngle` lets the visual bellows glide from its current shape
    /// to the new source without a sudden snap.
    public func reset(angle: Double, at time: Double, smoothedAngle: Double? = nil) {
        history = [Sample(t: time, angle: angle)]
        lastTime = time
        smoothedAngleValue = smoothedAngle ?? angle
        pressureValue = 0
        directionValue = 0
        snapshotValue = Snapshot(
            angle: angle,
            smoothedAngle: smoothedAngleValue,
            speed: 0,
            pressure: 0,
            direction: 0
        )
    }

    @discardableResult
    public func update(angle: Double, at time: Double) -> Snapshot {
        let dt: Double
        if let lastTime {
            dt = time - lastTime
        } else {
            dt = 1.0 / 60.0
        }
        if dt <= 0 {
            return snapshotValue
        }
        self.lastTime = time
        history.append(Sample(t: time, angle: angle))
        while let first = history.first, time - first.t > Self.windowSeconds {
            history.removeFirst()
        }

        var rawSpeed = 0.0
        if history.count >= 4, let earliest = history.first {
            let span = time - earliest.t
            if span >= 0.055 {
                let n = Double(history.count)
                var meanT = 0.0
                var meanA = 0.0
                for sample in history {
                    meanT += sample.t
                    meanA += sample.angle
                }
                meanT /= n
                meanA /= n
                var numerator = 0.0
                var denominator = 0.0
                for sample in history {
                    let dx = sample.t - meanT
                    numerator += dx * (sample.angle - meanA)
                    denominator += dx * dx
                }
                if denominator > 1e-9 {
                    rawSpeed = numerator / denominator
                }
            }
        }

        let effectiveSpeed = abs(rawSpeed) < Self.deadbandSpeed ? 0.0 : rawSpeed
        let normalized = min(1.0, max(0.0, (abs(effectiveSpeed) - Self.deadbandSpeed) / (Self.fullSpeed - Self.deadbandSpeed)))
        let targetPressure = pow(normalized, 0.70)

        let clampedDT = min(dt, 0.25)
        let pressureTau = targetPressure > pressureValue ? 0.030 : 0.070
        pressureValue += (targetPressure - pressureValue) * (1.0 - exp(-clampedDT / pressureTau))
        if pressureValue < 0.0012 {
            pressureValue = 0
        }

        let targetDirection: Double
        if effectiveSpeed != 0 {
            targetDirection = effectiveSpeed > 0 ? 1.0 : -1.0
        } else {
            // Inside the deadband, keep the previous direction.
            targetDirection = directionValue
        }
        directionValue += (targetDirection - directionValue) * (1.0 - exp(-clampedDT / 0.055))

        smoothedAngleValue += (angle - smoothedAngleValue) * (1.0 - exp(-clampedDT / 0.050))

        snapshotValue = Snapshot(
            angle: angle,
            smoothedAngle: smoothedAngleValue,
            speed: rawSpeed,
            pressure: min(1.0, max(0.0, pressureValue)),
            direction: min(1.0, max(-1.0, directionValue))
        )
        return snapshotValue
    }
}
