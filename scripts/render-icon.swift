import AppKit

let size = 1024
let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: size,
    pixelsHigh: size,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
NSGraphicsContext.current?.imageInterpolation = .high
let rect = CGRect(x: 0, y: 0, width: size, height: size)

// Rounded macOS icon tile.
let tile = NSBezierPath(roundedRect: rect.insetBy(dx: 20, dy: 20), xRadius: 220, yRadius: 220)
NSGradient(colors: [
    NSColor(calibratedRed: 0.10, green: 0.17, blue: 0.49, alpha: 1),
    NSColor(calibratedRed: 0.11, green: 0.48, blue: 0.65, alpha: 1)
])!.draw(in: tile, angle: -45)

// Display bezel and glass.
let bezel = NSBezierPath(roundedRect: CGRect(x: 146, y: 300, width: 732, height: 470), xRadius: 66, yRadius: 66)
NSColor(calibratedWhite: 0.96, alpha: 1).setFill()
bezel.fill()
let glass = NSBezierPath(roundedRect: CGRect(x: 180, y: 334, width: 664, height: 402), xRadius: 40, yRadius: 40)
NSGradient(colors: [
    NSColor(calibratedRed: 0.055, green: 0.105, blue: 0.25, alpha: 1),
    NSColor(calibratedRed: 0.09, green: 0.19, blue: 0.36, alpha: 1)
])!.draw(in: glass, angle: -45)

// Three clean RGB control rails.
let railColors: [NSColor] = [
    NSColor(calibratedRed: 1.0, green: 0.32, blue: 0.38, alpha: 1),
    NSColor(calibratedRed: 0.30, green: 0.88, blue: 0.62, alpha: 1),
    NSColor(calibratedRed: 0.30, green: 0.68, blue: 1.0, alpha: 1)
]
let positions: [CGFloat] = [600, 510, 420]
for index in 0..<3 {
    let y = positions[index]
    let rail = NSBezierPath(roundedRect: CGRect(x: 275, y: y, width: 474, height: 16), xRadius: 8, yRadius: 8)
    NSColor(calibratedWhite: 0.34, alpha: 1).setFill()
    rail.fill()
    let active = NSBezierPath(roundedRect: CGRect(x: 275, y: y, width: 242, height: 16), xRadius: 8, yRadius: 8)
    railColors[index].setFill()
    active.fill()
    let knob = NSBezierPath(ovalIn: CGRect(x: 490, y: y - 13, width: 42, height: 42))
    NSColor.white.setFill()
    knob.fill()
    railColors[index].setStroke()
    knob.lineWidth = 5
    knob.stroke()
}

// Centered stand.
let neck = NSBezierPath(roundedRect: CGRect(x: 466, y: 235, width: 92, height: 76), xRadius: 20, yRadius: 20)
NSColor(calibratedWhite: 0.92, alpha: 1).setFill()
neck.fill()
let foot = NSBezierPath(roundedRect: CGRect(x: 340, y: 184, width: 344, height: 38), xRadius: 19, yRadius: 19)
NSColor(calibratedWhite: 0.96, alpha: 1).setFill()
foot.fill()

NSGraphicsContext.restoreGraphicsState()

let output = CommandLine.arguments.dropFirst().first ?? "Assets/DisplayControlLogo.png"
let png = bitmap.representation(using: .png, properties: [:])!
try png.write(to: URL(fileURLWithPath: output))
