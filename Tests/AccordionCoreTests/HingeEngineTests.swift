import XCTest
@testable import AccordionCore

/// Unit tests for `HingeEngine`: noisy lid angle -> speed / pressure / direction.
///
/// Inputs are fed at 60 Hz, the cadence of the demo and the on-screen simulation.
/// The engine fits a least-squares slope over a 180 ms window, applies a 4.5°/s
/// deadband, and smooths pressure (~30 ms attack / 70 ms release) and direction
/// (~55 ms). The tests therefore assert steady-state values plus decay/glide
/// behaviour, never single-sample noise.
final class HingeEngineTests: XCTestCase {
    private let fps = 60.0
    private let dt = 1.0 / 60.0

    // MARK: - Helpers

    /// Feeds `count` samples at 60 Hz starting at `startTime`, returning each snapshot.
    @discardableResult
    private func feed(
        _ engine: HingeEngine,
        startTime: Double,
        count: Int,
        angle: (Double) -> Double
    ) -> [HingeEngine.Snapshot] {
        (0..<count).map { index in
            let t = startTime + Double(index) / fps
            return engine.update(angle: angle(t), at: t)
        }
    }

    private func assertFinite(
        _ snapshot: HingeEngine.Snapshot,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(snapshot.angle.isFinite, "angle is not finite: \(snapshot)", file: file, line: line)
        XCTAssertTrue(snapshot.smoothedAngle.isFinite, "smoothedAngle is not finite: \(snapshot)", file: file, line: line)
        XCTAssertTrue(snapshot.speed.isFinite, "speed is not finite: \(snapshot)", file: file, line: line)
        XCTAssertTrue(snapshot.pressure.isFinite, "pressure is not finite: \(snapshot)", file: file, line: line)
        XCTAssertTrue(snapshot.direction.isFinite, "direction is not finite: \(snapshot)", file: file, line: line)
    }

    // MARK: - Still lid and deadband

    func testStillLidWithQuantizationJitterKeepsPressureAtZero() {
        // ±0.04° quantisation toggling at 60 Hz around 90°. The least-squares
        // slope of any ±0.04° sequence stays well under the 4.5°/s deadband,
        // so no phantom pressure or direction may appear.
        let engine = HingeEngine()
        engine.reset(angle: 90, at: 0)

        let alternating = feed(engine, startTime: dt, count: 120) { t in
            let index = Int((t * fps).rounded())
            return 90 + (index.isMultiple(of: 2) ? 0.04 : -0.04)
        }
        XCTAssertEqual(alternating.count, 120)
        for snapshot in alternating {
            assertFinite(snapshot)
            XCTAssertEqual(snapshot.angle, 90, accuracy: 0.05)
            XCTAssertLessThan(abs(snapshot.speed), HingeEngine.deadbandSpeed, "jitter speed should stay in the deadband")
            XCTAssertEqual(snapshot.pressure, 0, accuracy: 1e-9, "jitter must not create phantom bellows pressure")
            XCTAssertEqual(snapshot.direction, 0, accuracy: 1e-9, "stationary jitter must not pick a direction")
        }
        XCTAssertEqual(engine.snapshot.pressure, 0, accuracy: 1e-9)
        XCTAssertEqual(engine.snapshot.direction, 0, accuracy: 1e-9)

        // A seeded, irregular ±0.04° sequence (not just a clean alternating
        // pattern) must stay silent too.
        var state: UInt32 = 0x5EED_1234
        let jittered = feed(engine, startTime: 2.0 + dt, count: 120) { _ in
            state = 1_664_525 &* state &+ 1_013_904_223
            return 90 + ((state >> 16) & 1 == 0 ? 0.04 : -0.04)
        }
        for snapshot in jittered {
            assertFinite(snapshot)
            XCTAssertLessThan(abs(snapshot.speed), HingeEngine.deadbandSpeed)
            XCTAssertEqual(snapshot.pressure, 0, accuracy: 1e-9)
            XCTAssertEqual(snapshot.direction, 0, accuracy: 1e-9)
        }
    }

    func testDeadbandIgnoresSlowMotionAndRespondsAboveIt() {
        // 4°/s is inside the 4.5°/s deadband: no pressure and no direction.
        let slow = HingeEngine()
        slow.reset(angle: 90, at: 0)
        let slowSnapshots = feed(slow, startTime: dt, count: 60) { 90 + 4 * $0 }
        for snapshot in slowSnapshots {
            assertFinite(snapshot)
            XCTAssertLessThan(abs(snapshot.speed), HingeEngine.deadbandSpeed)
            XCTAssertEqual(snapshot.pressure, 0, accuracy: 1e-9)
            XCTAssertEqual(snapshot.direction, 0, accuracy: 1e-9)
        }
        XCTAssertEqual(slowSnapshots.last!.angle, 94, accuracy: 1e-9)

        // 8°/s clears the deadband: gentle but real pressure and direction.
        let brisk = HingeEngine()
        brisk.reset(angle: 90, at: 0)
        let briskSnapshots = feed(brisk, startTime: dt, count: 60) { 90 + 8 * $0 }
        let last = briskSnapshots.last!
        assertFinite(last)
        XCTAssertEqual(last.speed, 8, accuracy: 2)
        XCTAssertEqual(last.angle, 98, accuracy: 1e-9)
        XCTAssertGreaterThan(last.direction, 0.8)
        XCTAssertGreaterThan(last.pressure, 0.02, "speed just above the deadband should still open the bellows a little")
        XCTAssertLessThan(last.pressure, 0.3, "8°/s is far below full speed, so pressure should stay modest")
    }

    // MARK: - Opening, holding, closing

    func testOpeningRampBuildsSpeedDirectionAndPressure() {
        // 90° -> 140° over 0.5 s at 60 Hz = +100°/s.
        let engine = HingeEngine()
        engine.reset(angle: 90, at: 0)
        let snapshots = feed(engine, startTime: dt, count: 30) { 90 + 100 * $0 }
        let last = snapshots.last!
        assertFinite(last)

        XCTAssertEqual(last.angle, 140, accuracy: 1e-9)
        XCTAssertEqual(last.speed, 100, accuracy: 20, "steady +100°/s ramp should read 100°/s ±20%")
        XCTAssertGreaterThan(last.speed, 0)
        XCTAssertGreaterThan(last.direction, 0.8, "opening should drive direction close to +1")
        XCTAssertLessThanOrEqual(last.direction, 1.0)
        XCTAssertGreaterThan(last.pressure, 0.5, "100°/s should build strong bellows pressure")
        XCTAssertLessThanOrEqual(last.pressure, 1.0)

        // First sample after reset has no slope yet; no pressure before motion is measured.
        XCTAssertEqual(snapshots[0].speed, 0, accuracy: 1e-9)
        XCTAssertEqual(snapshots[0].pressure, 0, accuracy: 1e-9)
        XCTAssertEqual(snapshots[0].direction, 0, accuracy: 1e-9)

        // Once the 180 ms fit window sits fully inside the ramp, every estimate
        // is +100°/s and direction has settled near +1.
        for snapshot in snapshots.dropFirst(5) {
            assertFinite(snapshot)
            XCTAssertEqual(snapshot.speed, 100, accuracy: 20, "steady ramp should read +100°/s")
        }
        for snapshot in snapshots.dropFirst(9) {
            XCTAssertGreaterThan(snapshot.direction, 0.8, "direction should settle positive during the ramp")
        }
        // Pressure ramps up over the stroke rather than jumping on the first sample.
        XCTAssertGreaterThan(snapshots[10].pressure, 0.5)
        XCTAssertLessThan(last.pressure, 1.0, "100°/s is below fullSpeed, so pressure should not saturate")
    }

    func testStoppingLetsPressureDecayToZero() {
        let engine = HingeEngine()
        engine.reset(angle: 90, at: 0)
        let ramp = feed(engine, startTime: dt, count: 30) { 90 + 100 * $0 }
        let moving = ramp.last!
        XCTAssertGreaterThan(moving.pressure, 0.5)
        XCTAssertEqual(moving.speed, 100, accuracy: 20)

        // Hold still at 140° after the ramp. The least-squares slope falls to
        // zero as the 180 ms window slides off the ramp; pressure then decays
        // with a ~70 ms release time constant.
        let rest = feed(engine, startTime: 0.5 + dt, count: 60) { _ in 140 }
        let afterHalfSecond = rest[29] // t = 1.0 s: 0.5 s after motion stopped
        let settled = rest.last!       // t = 1.5 s: 1.0 s after motion stopped
        assertFinite(afterHalfSecond)
        assertFinite(settled)

        XCTAssertEqual(afterHalfSecond.speed, 0, accuracy: 1e-6)
        XCTAssertLessThan(afterHalfSecond.pressure, 0.05, "pressure should be nearly gone 0.5 s after stopping")
        XCTAssertEqual(settled.speed, 0, accuracy: 1e-6)
        XCTAssertLessThan(settled.pressure, 0.05, "pressure should decay to ~0 within 1 s of stopping")
        XCTAssertLessThan(settled.pressure, moving.pressure * 0.1)
        XCTAssertEqual(settled.angle, 140, accuracy: 1e-9)

        // No re-swell, and pressure decays monotonically once the lid stops.
        XCTAssertLessThanOrEqual(rest.map(\.pressure).max()!, moving.pressure + 1e-9, "pressure must not spike after stopping")
        for index in 1..<rest.count {
            XCTAssertLessThanOrEqual(
                rest[index].pressure,
                rest[index - 1].pressure + 1e-9,
                "pressure should decay monotonically after motion stops (sample \(index))"
            )
        }
    }

    func testReverseRampDrivesNegativeDirection() {
        // 140° -> 90° over 0.5 s = -100°/s. Regression test for direction:
        // negative speed must pull direction towards -1. (Before the fix, the
        // negative branch of `targetDirection` was dead code, so direction
        // stayed at 0 or positive forever and closing never registered.)
        let engine = HingeEngine()
        engine.reset(angle: 140, at: 0)
        let snapshots = feed(engine, startTime: dt, count: 30) { 140 - 100 * $0 }
        let last = snapshots.last!
        assertFinite(last)

        XCTAssertEqual(last.angle, 90, accuracy: 1e-9)
        XCTAssertEqual(last.speed, -100, accuracy: 20, "steady reverse ramp should read -100°/s ±20%")
        XCTAssertLessThan(last.direction, -0.8, "closing should drive direction close to -1")
        XCTAssertGreaterThanOrEqual(last.direction, -1.0)
        XCTAssertGreaterThan(last.pressure, 0.5, "closing at 100°/s should build strong bellows pressure")
        XCTAssertLessThanOrEqual(last.pressure, 1.0)

        for snapshot in snapshots.dropFirst(9) {
            assertFinite(snapshot)
            XCTAssertEqual(snapshot.speed, -100, accuracy: 20)
            XCTAssertLessThan(snapshot.direction, -0.8, "negative speed must settle direction below -0.8")
        }
    }

    // MARK: - Reset behaviour

    func testResetClearsVelocityAndGlidesSmoothedAngle() {
        let engine = HingeEngine()
        engine.reset(angle: 90, at: 0)
        _ = feed(engine, startTime: dt, count: 30) { 90 + 100 * $0 }
        let moving = engine.snapshot
        XCTAssertGreaterThan(moving.pressure, 0.5)
        XCTAssertGreaterThan(moving.direction, 0.8)
        XCTAssertEqual(moving.speed, 100, accuracy: 20)
        XCTAssertGreaterThan(moving.smoothedAngle, 130)
        XCTAssertLessThan(moving.smoothedAngle, 140, "smoothed angle should lag the 140° raw angle during motion")

        // Switch input sources mid-motion: jump the angle estimate to 60° at
        // t = 10 s, but tell the visuals to glide from their current 140° shape.
        engine.reset(angle: 60, at: 10.0, smoothedAngle: 140.0)
        XCTAssertEqual(
            engine.snapshot,
            HingeEngine.Snapshot(angle: 60, smoothedAngle: 140, speed: 0, pressure: 0, direction: 0),
            "reset must clear speed, pressure and direction while honouring smoothedAngle"
        )

        // Feed a constant 60° after the reset. There must be no velocity spike
        // and no pressure, while smoothedAngle eases from 140° down to 60°.
        let coast = feed(engine, startTime: 10.0 + dt, count: 60) { _ in 60 }
        XCTAssertEqual(coast.count, 60)
        for (index, snapshot) in coast.enumerated() {
            assertFinite(snapshot)
            XCTAssertEqual(snapshot.angle, 60, accuracy: 1e-9)
            XCTAssertEqual(snapshot.speed, 0, accuracy: 1e-9, "reset must clear velocity history (sample \(index))")
            XCTAssertEqual(snapshot.pressure, 0, accuracy: 1e-9, "reset must not create pressure (sample \(index))")
            XCTAssertEqual(snapshot.direction, 0, accuracy: 1e-9, "reset must clear direction (sample \(index))")
            XCTAssertGreaterThanOrEqual(snapshot.smoothedAngle, 60 - 1e-9)
            XCTAssertLessThanOrEqual(snapshot.smoothedAngle, 140 + 1e-9)
            if index > 0 {
                XCTAssertLessThanOrEqual(
                    snapshot.smoothedAngle,
                    coast[index - 1].smoothedAngle + 1e-12,
                    "smoothedAngle should glide monotonically towards the new angle (sample \(index))"
                )
            }
        }

        // First 60 Hz step of a 50 ms glide: still much nearer 140° than 60°.
        // Expected: 140 - 80 * (1 - exp(-(1/60)/0.05)) ≈ 117.3°.
        XCTAssertGreaterThan(coast[0].smoothedAngle, 100, "smoothedAngle should not snap to the new angle in one step")
        XCTAssertLessThan(coast[0].smoothedAngle, 140)
        XCTAssertGreaterThan(coast[4].smoothedAngle, 70, "the glide should still be in progress after 5 frames")
        XCTAssertEqual(coast.last!.smoothedAngle, 60, accuracy: 0.5, "the glide should finish within 1 s")
    }

    func testResetWithoutSmoothedAngleSnapsVisualToAngle() {
        let engine = HingeEngine()
        engine.reset(angle: 90, at: 0)
        _ = feed(engine, startTime: dt, count: 30) { 90 + 100 * $0 }

        engine.reset(angle: 72, at: 5.0)
        let snapshot = engine.snapshot
        XCTAssertEqual(snapshot.angle, 72, accuracy: 1e-9)
        XCTAssertEqual(snapshot.smoothedAngle, 72, accuracy: 1e-9)
        XCTAssertEqual(snapshot.speed, 0, accuracy: 1e-9)
        XCTAssertEqual(snapshot.pressure, 0, accuracy: 1e-9)
        XCTAssertEqual(snapshot.direction, 0, accuracy: 1e-9)

        let next = feed(engine, startTime: 5.0 + dt, count: 3) { _ in 72 }
        for snapshot in next {
            XCTAssertEqual(snapshot.speed, 0, accuracy: 1e-9)
            XCTAssertEqual(snapshot.pressure, 0, accuracy: 1e-9)
            XCTAssertEqual(snapshot.smoothedAngle, 72, accuracy: 1e-9)
        }
    }

    // MARK: - Demo pump integration

    func testDemoScoreBellowsPumpDrivesPressureInBothDirections() {
        // The automatic demo sweeps the lid 52° <-> 124° once per bar. Over two
        // seconds at 60 Hz the waltz opens, closes and opens again: the engine
        // must produce strong pressure and flip direction sign at each turnaround.
        let engine = HingeEngine()
        engine.reset(angle: DemoScore.bellowsAngle(at: 0), at: 0)
        XCTAssertEqual(engine.snapshot.angle, DemoScore.pumpMinAngle, accuracy: 1e-9)

        let snapshots = feed(engine, startTime: dt, count: 120) { DemoScore.bellowsAngle(at: $0) }
        XCTAssertEqual(snapshots.count, 120)

        var maxPressure = 0.0
        var maxDirection = -Double.infinity
        var minDirection = Double.infinity
        for snapshot in snapshots {
            assertFinite(snapshot)
            XCTAssertGreaterThanOrEqual(snapshot.pressure, 0)
            XCTAssertLessThanOrEqual(snapshot.pressure, 1)
            XCTAssertGreaterThanOrEqual(snapshot.direction, -1)
            XCTAssertLessThanOrEqual(snapshot.direction, 1)
            maxPressure = max(maxPressure, snapshot.pressure)
            maxDirection = max(maxDirection, snapshot.direction)
            minDirection = min(minDirection, snapshot.direction)
        }

        XCTAssertGreaterThan(maxPressure, 0.7, "the demo pump should drive pressure above 0.7")
        XCTAssertGreaterThan(maxDirection, 0.8, "opening strokes should reach direction > 0.8")
        XCTAssertLessThan(minDirection, -0.8, "closing strokes should reach direction < -0.8")

        // The waltz pump really reverses: open first, close around the top of
        // the bar, then open again after the bottom.
        let firstPositive = snapshots.firstIndex { $0.direction > 0.5 }
        let firstNegative = snapshots.firstIndex { $0.direction < -0.5 }
        let lastPositive = snapshots.lastIndex { $0.direction > 0.5 }
        XCTAssertNotNil(firstPositive, "pump should start by opening")
        XCTAssertNotNil(firstNegative, "closing stroke must produce negative direction")
        XCTAssertNotNil(lastPositive, "pump should open again after the turnaround")
        if let firstPositive, let firstNegative, let lastPositive {
            XCTAssertLessThan(firstPositive, firstNegative, "opening should come before closing")
            XCTAssertLessThan(firstNegative, lastPositive, "closing should come before the second opening")
            XCTAssertGreaterThan(snapshots[firstPositive].speed, 0, "positive direction should coincide with increasing angle")
            XCTAssertLessThan(snapshots[firstNegative].speed, 0, "negative direction should coincide with decreasing angle")
            XCTAssertGreaterThan(snapshots[lastPositive].speed, 0, "second opening should coincide with increasing angle")
        }
    }
}
