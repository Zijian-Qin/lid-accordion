import AppKit
import Foundation
import QuartzCore

/// Development-only harness, activated by an optional `snapshot-request.json` file
/// next to the app bundle. It lets us capture the app's own rendered window without
/// Screen Recording permission and inspect live model state while testing input.
/// It does nothing at all when the request file is absent.
enum DebugHarness {
    private struct Request: Decodable {
        var output: String?
        var delay: Double?
        var quitAfter: Bool?
        var startDemo: Bool?
        var simulate: Bool?
        var trace: String?
    }

    private struct Trace: Encodable {
        let time: Double
        let angle: Double
        let displayAngle: Double
        let pressure: Double
        let speed: Double
        let direction: Double
        let heldNotes: [Int]
        let register: String
        let octaveShift: Int
        let octaveRange: String
        let sensorState: String
        let simulateMode: Bool
        let demoActive: Bool
        let demoProgress: Double
        let ribbonText: String
        let audioReady: Bool
        let audioError: String?
        let audioPeak: Double
        let audioRMS: Double
    }

    private static var snapshotTimer: Timer?
    private static var stateTimer: Timer?
    private static var triggerTimer: Timer?
    private static var traceHandle: FileHandle?
    private static var started = false

    private static var triggerURL: URL? {
        Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("snapshot-trigger")
    }

    private static var requestURL: URL? {
        Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("snapshot-request.json")
    }

    static func beginIfRequested(model: AppModel) {
        guard !started, let url = requestURL, FileManager.default.fileExists(atPath: url.path) else { return }
        started = true
        guard let data = try? Data(contentsOf: url), let request = try? JSONDecoder().decode(Request.self, from: data) else {
            return
        }

        let start = ProcessInfo.processInfo.systemUptime
        let delay = max(0.2, request.delay ?? 1.6)

        if request.simulate == true {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                if !model.simulateMode { model.toggleSimulate() }
            }
        }
        if request.startDemo == true {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
                if !model.demoActive { model.toggleDemo() }
            }
        }

        if let tracePath = request.trace {
            FileManager.default.createFile(atPath: tracePath, contents: nil)
            traceHandle = FileHandle(forWritingAtPath: tracePath)
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak model] _ in
                guard let model else { return }
                let state = traceState(model: model, elapsed: ProcessInfo.processInfo.systemUptime - start)
                if var data = try? JSONEncoder().encode(state) {
                    data.append(0x0A)
                    traceHandle?.write(data)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            stateTimer = timer
        }

        // Optional on-demand snapshot: write an output path into `snapshot-trigger`
        // next to the app while it is running. Useful during live input testing.
        if let triggerURL {
            try? FileManager.default.removeItem(at: triggerURL)
            let timer = Timer(timeInterval: 0.2, repeats: true) { _ in
                guard FileManager.default.fileExists(atPath: triggerURL.path),
                      let path = try? String(contentsOf: triggerURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                      !path.isEmpty
                else { return }
                try? FileManager.default.removeItem(at: triggerURL)
                captureWindow(to: path)
            }
            RunLoop.main.add(timer, forMode: .common)
            triggerTimer = timer
        }

        let timer = Timer(timeInterval: delay, repeats: false) { _ in
            if let output = request.output {
                captureWindow(to: output)
            }
            if request.quitAfter ?? true {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    NSApp.terminate(nil)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        snapshotTimer = timer
    }

    private static func traceState(model: AppModel, elapsed: Double) -> Trace {
        let sensorState: String
        switch model.sensorState {
        case .connecting: sensorState = "connecting"
        case .connected(let precise): sensorState = precise ? "connected(precise)" : "connected(coarse)"
        case .unavailable: sensorState = "unavailable"
        }
        let levels = model.debugAudioLevels()
        return Trace(
            time: elapsed,
            angle: model.angle,
            displayAngle: model.displayAngle,
            pressure: model.pressure,
            speed: model.speed,
            direction: model.direction,
            heldNotes: model.heldNotes.sorted(),
            register: model.registerID.rawValue == 0 ? "musette" : String(describing: model.registerID),
            octaveShift: model.octaveShift,
            octaveRange: model.octaveRangeLabel,
            sensorState: sensorState,
            simulateMode: model.simulateMode,
            demoActive: model.demoActive,
            demoProgress: model.demoProgress,
            ribbonText: model.sceneHint ?? "",
            audioReady: model.audioReady,
            audioError: model.audioError,
            audioPeak: levels.peak,
            audioRMS: levels.rms
        )
    }

    private static func captureWindow(to path: String) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
              let content = window.contentView
        else { return }
        let bounds = content.bounds
        guard bounds.width > 10, bounds.height > 10 else { return }

        // Method 1: ask the view hierarchy to draw itself into a bitmap rep.
        var image: NSImage?
        if let rep = content.bitmapImageRepForCachingDisplay(in: bounds) {
            content.cacheDisplay(in: bounds, to: rep)
            let candidate = NSImage(size: bounds.size)
            candidate.addRepresentation(rep)
            image = candidate
        }

        // Method 2: render the content view's layer tree directly.
        if image == nil || (image.map(looksBlank) ?? true) {
            if let layer = content.layer,
               let rendered = renderLayer(layer, size: bounds.size, scale: window.backingScaleFactor) {
                image = rendered
            }
        }

        guard let finalImage = image,
              let tiff = finalImage.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:])
        else {
            try? "snapshot failed\n".write(toFile: path + ".error", atomically: true, encoding: .utf8)
            return
        }
        try? png.write(to: URL(fileURLWithPath: path))
    }

    private static func renderLayer(_ layer: CALayer, size: CGSize, scale: CGFloat) -> NSImage? {
        let width = Int(size.width * scale)
        let height = Int(size.height * scale)
        guard width > 0, height > 0,
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        layer.render(in: context)
        guard let cgImage = context.makeImage() else { return nil }
        return NSImage(cgImage: cgImage, size: size)
    }

    private static func looksBlank(_ image: NSImage) -> Bool {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let cg = rep.cgImage,
              let data = cg.dataProvider?.data,
              let ptr = CFDataGetBytePtr(data)
        else { return true }
        let length = CFDataGetLength(data)
        guard length > 4 else { return true }
        let sampleCount = min(400, length / 4)
        let stride = max(1, length / (sampleCount * 4))
        var first = [UInt8](repeating: 0, count: 4)
        for c in 0..<4 { first[c] = ptr[c] }
        for i in 0..<sampleCount {
            let offset = i * stride * 4
            if offset + 3 < length {
                if ptr[offset] != first[0] || ptr[offset + 1] != first[1] || ptr[offset + 2] != first[2] {
                    return false
                }
            }
        }
        return true
    }
}
