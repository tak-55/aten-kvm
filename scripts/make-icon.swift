// Draws the 1024x1024 app icon: a monitor showing a cursor, above a keyboard.
// Usage: swift scripts/make-icon.swift out.png
import AppKit

let S: CGFloat = 1024
let img = NSImage(size: NSSize(width: S, height: S))
img.lockFocus()

// Background squircle (macOS icon grid: 824pt body, 100pt margin).
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
NSGradient(starting: NSColor(calibratedRed: 0.16, green: 0.22, blue: 0.34, alpha: 1),
           ending: NSColor(calibratedRed: 0.06, green: 0.08, blue: 0.14, alpha: 1))!
    .draw(in: NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185), angle: -90)

// Monitor bezel and screen.
NSColor(white: 0.85, alpha: 1).setFill()
NSBezierPath(roundedRect: NSRect(x: 220, y: 430, width: 584, height: 390), xRadius: 36, yRadius: 36).fill()
NSGradient(starting: NSColor(calibratedRed: 0.20, green: 0.55, blue: 0.95, alpha: 1),
           ending: NSColor(calibratedRed: 0.10, green: 0.30, blue: 0.70, alpha: 1))!
    .draw(in: NSBezierPath(roundedRect: NSRect(x: 250, y: 460, width: 524, height: 330), xRadius: 14, yRadius: 14), angle: -90)

// Stand.
NSColor(white: 0.75, alpha: 1).setFill()
NSBezierPath(rect: NSRect(x: 482, y: 380, width: 60, height: 50)).fill()
NSBezierPath(roundedRect: NSRect(x: 402, y: 362, width: 220, height: 26), xRadius: 13, yRadius: 13).fill()

// Mouse cursor on screen.
let cursor = NSBezierPath()
cursor.move(to: NSPoint(x: 470, y: 720))
cursor.line(to: NSPoint(x: 470, y: 540))
cursor.line(to: NSPoint(x: 515, y: 585))
cursor.line(to: NSPoint(x: 548, y: 515))
cursor.line(to: NSPoint(x: 578, y: 530))
cursor.line(to: NSPoint(x: 545, y: 598))
cursor.line(to: NSPoint(x: 605, y: 598))
cursor.close()
NSColor.white.setFill(); cursor.fill()
NSColor.black.setStroke(); cursor.lineWidth = 10; cursor.lineJoinStyle = .round; cursor.stroke()

// Keyboard with three rows of keys.
NSColor(white: 0.85, alpha: 1).setFill()
NSBezierPath(roundedRect: NSRect(x: 220, y: 170, width: 584, height: 160), xRadius: 26, yRadius: 26).fill()
NSColor(white: 0.45, alpha: 1).setFill()
for row in 0..<3 {
    let y = 192 + CGFloat(row) * 44
    for col in 0..<10 {
        NSBezierPath(roundedRect: NSRect(x: 250 + CGFloat(col) * 53, y: y, width: 44, height: 34), xRadius: 6, yRadius: 6).fill()
    }
}

img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
