// Renders a command's app icon: an SF Symbol in white on a rounded square with a vertical
// gradient, at every size an .icns needs. Usage: render-icon <symbol> <top hex> <bottom hex> <out.iconset>
import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 5 else { FileHandle.standardError.write("usage: render-icon symbol top bottom out.iconset\n".data(using: .utf8)!); exit(2) }
let (symbolName, topHex, bottomHex, output) = (arguments[1], arguments[2], arguments[3], arguments[4])

func color(_ hex: String) -> NSColor {
    let value = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
    return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                   blue: CGFloat(value & 0xFF) / 255, alpha: 1)
}

func render(pixels: Int) -> Data? {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let size = CGFloat(pixels)
    // macOS icon grid: an 824/1024 rounded square, centred.
    let side = size * 824 / 1024
    let body = NSRect(x: (size - side) / 2, y: (size - side) / 2, width: side, height: side)
    let shape = NSBezierPath(roundedRect: body, xRadius: side * 0.225, yRadius: side * 0.225)
    NSGradient(starting: color(topHex), ending: color(bottomHex))?.draw(in: shape, angle: -90)
    let configuration = NSImage.SymbolConfiguration(pointSize: side * 0.46, weight: .semibold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
    if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) {
        let glyph = symbol.size
        symbol.draw(in: NSRect(x: body.midX - glyph.width / 2, y: body.midY - glyph.height / 2,
                               width: glyph.width, height: glyph.height))
    } else {
        FileHandle.standardError.write("unknown symbol \(symbolName)\n".data(using: .utf8)!); exit(1)
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        guard let data = render(pixels: points * scale) else { exit(1) }
        try data.write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
    }
}
