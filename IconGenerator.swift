import AppKit
import Foundation

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let size = CGFloat(Int(CommandLine.arguments[2]) ?? 1024)
let symbolName = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : "gauge.with.dots.needle.33percent"

let canvasSize = NSSize(width: size, height: size)
let image = NSImage(size: canvasSize)

image.lockFocus()

let bgRect = NSRect(origin: .zero, size: canvasSize)
let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: size * 0.22, yRadius: size * 0.22)
NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.16, alpha: 1.0).setFill()
bgPath.fill()

let innerRect = bgRect.insetBy(dx: size * 0.06, dy: size * 0.06)
let innerPath = NSBezierPath(roundedRect: innerRect, xRadius: size * 0.18, yRadius: size * 0.18)
NSColor(calibratedRed: 0.14, green: 0.18, blue: 0.26, alpha: 1.0).setFill()
innerPath.fill()

let gradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.12, green: 0.78, blue: 0.78, alpha: 1.0),
    NSColor(calibratedRed: 0.29, green: 0.51, blue: 0.98, alpha: 1.0)
])!
gradient.draw(in: innerPath, angle: 90)

let symbolConfig = NSImage.SymbolConfiguration(pointSize: size * 0.54, weight: .regular)
let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
    .withSymbolConfiguration(symbolConfig)

let symbolRect = NSRect(
    x: size * 0.23,
    y: size * 0.21,
    width: size * 0.54,
    height: size * 0.54
)

NSColor.white.set()
symbol?.draw(in: symbolRect, from: .zero, operation: .sourceOver, fraction: 1.0)

let shine = NSBezierPath(roundedRect: NSRect(x: size * 0.12, y: size * 0.62, width: size * 0.46, height: size * 0.12), xRadius: size * 0.06, yRadius: size * 0.06)
NSColor(calibratedWhite: 1.0, alpha: 0.12).setFill()
shine.fill()

image.unlockFocus()

guard
    let tiff = image.tiffRepresentation,
    let rep = NSBitmapImageRep(data: tiff),
    let png = rep.representation(using: .png, properties: [:])
else {
    fputs("Failed to render icon\n", stderr)
    exit(1)
}

let filename = "icon_\(Int(size))x\(Int(size)).png"
try png.write(to: outputDir.appendingPathComponent(filename))
