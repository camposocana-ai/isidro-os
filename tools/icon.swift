// swift tools/icon.swift OUT.png : the Clash Hands icon (dark tile, gold hand-tap glyph), 1024 px
import AppKit
let size = 1024.0, img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
NSGradient(colors: [NSColor(red: 0.10, green: 0.11, blue: 0.16, alpha: 1), NSColor(red: 0.20, green: 0.15, blue: 0.30, alpha: 1)])!.draw(in: tile, angle: 90)
let cfg = NSImage.SymbolConfiguration(pointSize: 470, weight: .semibold).applying(.init(paletteColors: [NSColor(red: 0.98, green: 0.74, blue: 0.20, alpha: 1)]))
if let s = NSImage(systemSymbolName: "hand.tap.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
    let r = NSRect(x: (size - s.size.width) / 2, y: (size - s.size.height) / 2 - 10, width: s.size.width, height: s.size.height); s.draw(in: r)
}
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
