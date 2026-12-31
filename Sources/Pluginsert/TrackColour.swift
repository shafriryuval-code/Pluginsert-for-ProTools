import AppKit
import CoreGraphics
import ScreenCaptureKit

/// Reads a track's colour from the screen. Pro Tools doesn't report track colours
/// through Accessibility, so we look at the strip itself: the colour bar is a line of
/// one strong colour running the full width (Mix window) or height (Edit window).
enum TrackColour {
    /// Asks for Screen Recording permission if needed. Returns whether we have it.
    static func ensurePermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        CGRequestScreenCaptureAccess()
        return false
    }

    /// Opens System Settings › Privacy & Security › Screen (& System Audio) Recording.
    static func openSettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
        ]
        for string in urls {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { break }
        }
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// Hues (0–360°) of the colour bars found in `rect` (top-left screen coordinates).
    /// Empty when nothing could be captured or no colour bar is visible.
    static func barHues(in rect: CGRect) -> [Double] {
        SyntheticInput.makeWay?(true)   // read from the screen
        guard rect.width >= 4, rect.height >= 4, let image = capture(rect) else { return [] }
        return analyse(image)
    }

    static func isPurple(_ hue: Double, range: ClosedRange<Double>) -> Bool { range.contains(hue) }

    // MARK: Capture

    private static func capture(_ rect: CGRect) -> CGImage? {
        #if compiler(>=6.0.3)   // SCScreenshotManager.captureImage(in:) needs the macOS 15.2 SDK
        if #available(macOS 15.2, *) {
            final class Box: @unchecked Sendable { var image: CGImage? }
            let box = Box()
            let done = DispatchSemaphore(value: 0)
            SCScreenshotManager.captureImage(in: rect) { image, _ in
                box.image = image
                done.signal()
            }
            _ = done.wait(timeout: .now() + 3)
            if let image = box.image { return image }
        }
        #endif
        return legacyCapture(rect)
    }

    /// CGWindowListCreateImage, looked up at run time because newer SDKs hide it.
    private static func legacyCapture(_ rect: CGRect) -> CGImage? {
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let create = unsafeBitCast(symbol, to: Fn.self)
        // optionOnScreenOnly, no particular window, default image options.
        return create(rect, 1, 0, 0)?.takeRetainedValue()
    }

    // MARK: Analysis

    private static func analyse(_ image: CGImage) -> [Double] {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return [] }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return [] }

        // Per pixel: hue if it's a strong colour, else nil.
        var hues = [Double?](repeating: nil, count: width * height)
        for i in 0..<(width * height) {
            let r = Double(pixels[i * 4]) / 255, g = Double(pixels[i * 4 + 1]) / 255, b = Double(pixels[i * 4 + 2]) / 255
            let maxC = max(r, g, b), minC = min(r, g, b), delta = maxC - minC
            guard maxC >= 0.2, delta / maxC >= 0.35 else { continue }
            var h: Double
            if maxC == r { h = (g - b) / delta } else if maxC == g { h = (b - r) / delta + 2 } else { h = (r - g) / delta + 4 }
            h *= 60
            if h < 0 { h += 360 }
            hues[i] = h
        }

        var found: [Double] = []
        func line(_ count: Int, _ index: (Int) -> Int) {
            var x = 0.0, y = 0.0, n = 0
            for k in 0..<count {
                guard let h = hues[index(k)] else { continue }
                x += cos(h * .pi / 180); y += sin(h * .pi / 180); n += 1
            }
            // A colour bar fills most of the line with one hue.
            guard Double(n) >= Double(count) * 0.55 else { return }
            let spread = (x * x + y * y).squareRoot() / Double(n)
            guard spread > 0.9 else { return }
            var mean = atan2(y, x) * 180 / .pi
            if mean < 0 { mean += 360 }
            found.append(mean)
        }
        for row in 0..<height { line(width) { row * width + $0 } }        // Mix window: horizontal bar
        for col in 0..<width { line(height) { $0 * width + col } }        // Edit window: vertical bar
        return found
    }
}
