import AppKit

let outputDirectory = CommandLine.arguments.dropFirst().first ?? "dist/AppIcon.iconset"
let fileManager = FileManager.default
try? fileManager.createDirectory(
    atPath: outputDirectory,
    withIntermediateDirectories: true
)

func makeIcon(size: Int) -> NSBitmapImageRep {
    let canvas = CGFloat(size)
    let scale = canvas / 1024
    let image = NSImage(size: NSSize(width: canvas, height: canvas))
    image.lockFocus()
    NSColor.clear.setFill()
    NSRect(x: 0, y: 0, width: canvas, height: canvas).fill()

    let tile = NSRect(x: 82 * scale, y: 82 * scale, width: 860 * scale, height: 860 * scale)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 196 * scale, yRadius: 196 * scale)

    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
    shadow.shadowBlurRadius = 28 * scale
    shadow.shadowOffset = NSSize(width: 0, height: -12 * scale)
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    NSColor(calibratedRed: 0.12, green: 0.26, blue: 0.22, alpha: 1).setFill()
    tilePath.fill()
    NSGraphicsContext.restoreGraphicsState()

    let background = NSGradient(
        starting: NSColor(calibratedRed: 0.11, green: 0.25, blue: 0.21, alpha: 1),
        ending: NSColor(calibratedRed: 0.20, green: 0.40, blue: 0.34, alpha: 1)
    )
    background?.draw(in: tilePath, angle: -72)

    let innerBorder = NSBezierPath(
        roundedRect: tile.insetBy(dx: 8 * scale, dy: 8 * scale),
        xRadius: 188 * scale,
        yRadius: 188 * scale
    )
    NSColor.white.withAlphaComponent(0.10).setStroke()
    innerBorder.lineWidth = 3 * scale
    innerBorder.stroke()

    let paperRect = NSRect(x: 246 * scale, y: 338 * scale, width: 532 * scale, height: 362 * scale)
    let paper = NSBezierPath(roundedRect: paperRect, xRadius: 46 * scale, yRadius: 46 * scale)
    let paperShadow = NSShadow()
    paperShadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
    paperShadow.shadowBlurRadius = 24 * scale
    paperShadow.shadowOffset = NSSize(width: 0, height: -10 * scale)
    NSGraphicsContext.saveGraphicsState()
    paperShadow.set()
    NSColor(calibratedRed: 0.95, green: 0.92, blue: 0.83, alpha: 1).setFill()
    paper.fill()
    NSGraphicsContext.restoreGraphicsState()

    let paperGradient = NSGradient(
        starting: NSColor(calibratedRed: 0.98, green: 0.96, blue: 0.90, alpha: 1),
        ending: NSColor(calibratedRed: 0.91, green: 0.87, blue: 0.76, alpha: 1)
    )
    paperGradient?.draw(in: paper, angle: -90)

    let flap = NSBezierPath()
    flap.move(to: NSPoint(x: 258 * scale, y: 680 * scale))
    flap.line(to: NSPoint(x: 512 * scale, y: 468 * scale))
    flap.line(to: NSPoint(x: 766 * scale, y: 680 * scale))
    flap.lineWidth = 20 * scale
    flap.lineCapStyle = .round
    flap.lineJoinStyle = .round
    NSColor(calibratedRed: 0.19, green: 0.42, blue: 0.35, alpha: 0.92).setStroke()
    flap.stroke()

    let seal = NSRect(x: 650 * scale, y: 360 * scale, width: 66 * scale, height: 66 * scale)
    let sealPath = NSBezierPath(ovalIn: seal)
    NSColor(calibratedRed: 0.82, green: 0.66, blue: 0.34, alpha: 1).setFill()
    sealPath.fill()
    let sealInner = NSBezierPath(ovalIn: seal.insetBy(dx: 11 * scale, dy: 11 * scale))
    NSColor(calibratedRed: 0.98, green: 0.93, blue: 0.80, alpha: 0.94).setFill()
    sealInner.fill()

    image.unlockFocus()
    let tiff = image.tiffRepresentation!
    return NSBitmapImageRep(data: tiff)!
}

let variants: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, size) in variants {
    let rep = makeIcon(size: size)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        fatalError("Unable to render \(name)")
    }
    try data.write(to: URL(fileURLWithPath: outputDirectory).appendingPathComponent(name))
}
