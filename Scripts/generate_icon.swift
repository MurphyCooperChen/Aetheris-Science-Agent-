import AppKit
import CoreGraphics

let outputPath = CommandLine.arguments.last ?? "AppIcon-1024.png"
let size = 1024
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()
let context = NSGraphicsContext.current!.cgContext

let rect = CGRect(x: 64, y: 64, width: 896, height: 896)
let path = CGPath(roundedRect: rect, cornerWidth: 200, cornerHeight: 200, transform: nil)
context.addPath(path)
context.clip()

let colors = [
    NSColor(red: 0.20, green: 0.58, blue: 0.98, alpha: 1).cgColor,
    NSColor(red: 0.08, green: 0.32, blue: 0.78, alpha: 1).cgColor
] as CFArray
let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
context.drawLinearGradient(gradient, start: CGPoint(x: 120, y: 960), end: CGPoint(x: 900, y: 80), options: [])

context.setStrokeColor(NSColor.white.withAlphaComponent(0.20).cgColor)
context.setLineWidth(3)
context.addPath(path)
context.strokePath()

if let symbol = NSImage(systemSymbolName: "atom", accessibilityDescription: nil) {
    let sizeConfiguration = NSImage.SymbolConfiguration(pointSize: 500, weight: .regular)
    let colorConfiguration = NSImage.SymbolConfiguration(paletteColors: [.white])
    let configured = symbol.withSymbolConfiguration(sizeConfiguration)?
        .withSymbolConfiguration(colorConfiguration) ?? symbol
    let symbolRect = CGRect(x: 232, y: 232, width: 560, height: 560)
    configured.draw(in: symbolRect)
}

image.unlockFocus()

guard let tiff = image.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: tiff),
      let png = bitmap.representation(using: .png, properties: [:]) else {
    fatalError("Could not create icon PNG")
}
try png.write(to: URL(fileURLWithPath: outputPath))
print("wrote \(outputPath)")
