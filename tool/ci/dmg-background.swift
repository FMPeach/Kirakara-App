import AppKit

let wordmark = NSImage(contentsOfFile: CommandLine.arguments[1])!
let output = URL(fileURLWithPath: CommandLine.arguments[2])
let canvas = NSSize(width: 512, height: 320)
let accent = NSColor(srgbRed: 82/255, green: 138/255, blue: 230/255, alpha: 1)

func render(scale: Int) -> NSBitmapImageRep {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(canvas.width) * scale,
        pixelsHigh: Int(canvas.height) * scale, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    bitmap.size = canvas
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high

    let width: CGFloat = 108
    let height = width * wordmark.size.height / wordmark.size.width
    let logo = NSRect(x: 24, y: canvas.height - 24 - height, width: width, height: height)
    wordmark.draw(in: logo)
    accent.setFill()
    logo.fill(using: .sourceIn)
    NSColor.white.setFill()
    NSRect(origin: .zero, size: canvas).fill(using: .destinationOver)

    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 240, y: 160))
    arrow.line(to: NSPoint(x: 269, y: 160))
    arrow.move(to: NSPoint(x: 255, y: 174))
    arrow.line(to: NSPoint(x: 269, y: 160))
    arrow.line(to: NSPoint(x: 255, y: 146))
    arrow.lineWidth = 4
    accent.setStroke()
    arrow.stroke()
    return bitmap
}

let image = NSBitmapImageRep.representationOfImageReps(
    in: [render(scale: 1), render(scale: 2)], using: .tiff,
    properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw.rawValue]
)!
try image.write(to: output)
