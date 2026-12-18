import Foundation
import CoreGraphics
import CoreVideo
import Combine
import QuartzCore

/// Signal values from the composed viewer frame, without display conversion or HDR tone mapping.
struct VideoScopeFrame {
    let waveform: CGImage
    let parade: [CGImage]
    let vectorscope: CGImage
    let histogram: [UInt32]
    let sampleCount: Int
    let hlg: Bool

    var colorSpaceLabel: String { hlg ? "Rec.2020 HLG" : "Rec.709" }
    var levelLabel: String { hlg ? "Signal %" : "IRE" }
}

enum VideoScopeAnalyzer {
    static let resolution = 256

    /// Full-range Cb/Cr. Targets and the trace use the same matrix as the frame.
    static func chroma(r: Double, g: Double, b: Double, hlg: Bool) -> CGPoint {
        let kr = hlg ? 0.2627 : 0.2126, kb = hlg ? 0.0593 : 0.0722
        let y = kr * r + (1 - kr - kb) * g + kb * b
        return CGPoint(x: (b - y) / (2 * (1 - kb)), y: (r - y) / (2 * (1 - kr)))
    }

    static func analyze(_ buffer: CVPixelBuffer) -> VideoScopeFrame? {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard format == kCVPixelFormatType_32BGRA || format == kCVPixelFormatType_64RGBAHalf,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0 else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let hlg = (CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil) as? String)
            == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
        let kr = hlg ? 0.2627 : 0.2126, kb = hlg ? 0.0593 : 0.0722
        let n = resolution, count = n * n
        var wave = [UInt32](repeating: 0, count: count)
        var red = wave, green = wave, blue = wave, vector = wave
        var histogram = [UInt32](repeating: 0, count: n)
        var samples = 0
        // shortcut: spatial sampling caps CPU work at 36,864 pixels; increase for precision scopes on small highlights.
        let sw = min(width, n), sh = min(height, 144)
        func bin(_ value: Double) -> Int { Int((min(1, max(0, value)) * Double(n - 1)).rounded()) }
        for sy in 0..<sh {
            let y = min(height - 1, (2 * sy + 1) * height / (2 * sh))
            let row = base.advanced(by: y * stride)
            for sx in 0..<sw {
                let x = min(width - 1, (2 * sx + 1) * width / (2 * sw))
                let r: Double, g: Double, b: Double
                if format == kCVPixelFormatType_32BGRA {
                    let pixel = row.assumingMemoryBound(to: UInt8.self).advanced(by: x * 4)
                    r = Double(pixel[2]) / 255; g = Double(pixel[1]) / 255; b = Double(pixel[0]) / 255
                } else {
                    let pixel = row.assumingMemoryBound(to: UInt16.self).advanced(by: x * 4)
                    r = Double(Float16(bitPattern: pixel[0])); g = Double(Float16(bitPattern: pixel[1])); b = Double(Float16(bitPattern: pixel[2]))
                }
                guard r.isFinite, g.isFinite, b.isFinite else { continue }
                let luma = kr * r + (1 - kr - kb) * g + kb * b
                let column = width == 1 ? n / 2 : bin(Double(x) / Double(width - 1))
                let level = bin(luma)
                histogram[level] += 1
                wave[(n - 1 - level) * n + column] += 1
                red[(n - 1 - bin(r)) * n + column] += 1
                green[(n - 1 - bin(g)) * n + column] += 1
                blue[(n - 1 - bin(b)) * n + column] += 1
                let cb = (b - luma) / (2 * (1 - kb)), cr = (r - luma) / (2 * (1 - kr))
                vector[bin(0.5 - cr) * n + bin(cb + 0.5)] += 1
                samples += 1
            }
        }
        guard let w = density(wave), let r = density(red), let g = density(green), let b = density(blue),
              let v = density(vector) else { return nil }
        return VideoScopeFrame(waveform: w, parade: [r, g, b], vectorscope: v,
                               histogram: histogram, sampleCount: samples, hlg: hlg)
    }

    /// A template image: the UI supplies the trace colour, so theme changes need no reanalysis.
    private static func density(_ counts: [UInt32]) -> CGImage? {
        let peak = Double(counts.max() ?? 1)
        var rgba = [UInt8](repeating: 255, count: counts.count * 4)
        for i in counts.indices { rgba[i * 4 + 3] = 0 }
        for i in counts.indices where counts[i] > 0 {
            let alpha = UInt8(50 + 205 * sqrt(Double(counts[i]) / peak))
            let x = i % resolution, y = i / resolution
            // A one-bin halo keeps isolated hits visible when the plot is smaller than this raster.
            for py in max(0, y - 1)...min(resolution - 1, y + 1) {
                for px in max(0, x - 1)...min(resolution - 1, x + 1) {
                    let offset = (py * resolution + px) * 4 + 3
                    rgba[offset] = max(rgba[offset], px == x && py == y ? alpha : UInt8(Double(alpha) * 0.35))
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: resolution, height: resolution, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: resolution * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// At most one background analysis; the viewer retries its latest frame on subsequent display ticks.
@MainActor
final class VideoScopeState: ObservableObject {
    @Published private(set) var frame: VideoScopeFrame?
    private(set) var active = false
    private var busy = false
    private var generation = 0
    private var submitted: CVPixelBuffer?
    private var lastStarted = -Double.infinity
    private let queue = DispatchQueue(label: "editroom.video-scopes", qos: .userInitiated)
    /// Retaining a completed playback frame keeps its pool from recycling it; the worker only reads it.
    private struct Input: @unchecked Sendable { let buffer: CVPixelBuffer }

    func setActive(_ value: Bool) {
        guard active != value else { return }
        active = value
        clear()
    }

    func clear() {
        guard submitted != nil || frame != nil else { return }
        generation += 1
        submitted = nil
        lastStarted = -Double.infinity
        frame = nil
    }

    func update(_ buffer: CVPixelBuffer?, now: CFTimeInterval = CACurrentMediaTime()) {
        guard active else { return }
        guard let buffer else { clear(); return }
        guard !busy, submitted !== buffer, now - lastStarted >= 1.0 / 15 else { return }
        submitted = buffer
        lastStarted = now
        busy = true
        let token = generation
        let input = Input(buffer: buffer)
        queue.async { [weak self] in
            let result = autoreleasepool { VideoScopeAnalyzer.analyze(input.buffer) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                guard self.active, self.generation == token else { return }
                self.frame = result
            }
        }
    }
}
