// Generates the Loki app icon master PNG (1024x1024).
// Usage: swift scripts/make_icon.swift [output.png]
// Design: vibrant emerald-green Loki horned helmet with inward-hooked horn tips,
// forehead crest, nib-spear nose guard, and segmented cheek guards inside an emerald ring.
import AppKit

let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon-1024.png"
let S = 1024

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: S, pixelsHigh: S,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 4 * 8),
    let ctx = NSGraphicsContext(bitmapImageRep: rep)
else { fputs("failed to create bitmap\n", stderr); exit(1) }

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = ctx

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

// --- Body: crisp white squircle on the macOS icon grid (matching VS Code) ---
let bodyRect = NSRect(x: 100, y: 100, width: 824, height: 824)
let body = NSBezierPath(roundedRect: bodyRect, xRadius: 190, yRadius: 190)
NSGradient(starting: color(0xEEF3F9), ending: color(0xFFFFFF))?.draw(in: body, angle: 90)
body.setClip()

let inner = NSBezierPath(roundedRect: NSRect(x: 104, y: 104, width: 816, height: 816), xRadius: 186, yRadius: 186)
color(0x10B981, 0.16).setStroke()
inner.lineWidth = 3
inner.stroke()

// Map the helm (x: 18..82, y: 13..89) to fill a massive 680x680 area inside the 824px squircle.
let box: CGFloat = 680
func pt(_ gx: CGFloat, _ gy: CGFloat) -> NSPoint {
    let nx = 50.0 + (gx - 50.0) * 1.38
    let ny = 50.0 + (gy - 51.0) * 1.18
    let originX: CGFloat = (1024 - box) / 2
    let originY: CGFloat = (1024 - box) / 2
    return NSPoint(
        x: originX + (nx / 100.0) * box,
        y: originY + ((100.0 - ny) / 100.0) * box
    )
}

// Helper to mirror a 100x100 path horizontally around x = 50
func addSymmetric(_ target: NSBezierPath, build: (_ x: (CGFloat) -> CGFloat) -> NSBezierPath) {
    target.append(build { $0 })
    target.append(build { 100.0 - $0 })
}

let helm = NSBezierPath()

// 1. Sweeping Horns + Inward-Hooked Folded Tips
addSymmetric(helm) { x in
    let p = NSBezierPath()
    // Outer horn blade rising from temple (34, 59) up to outer peak (28, 17)
    p.move(to: pt(x(34), 59))
    p.curve(to: pt(x(26), 19),
            controlPoint1: pt(x(24), 46),
            controlPoint2: pt(x(22), 28))
    // Top curve of horn
    p.curve(to: pt(x(31), 16),
            controlPoint1: pt(x(27), 16.5),
            controlPoint2: pt(x(29), 16))
    // Inner edge of main horn sweeping down to inner brow (41, 56)
    p.curve(to: pt(x(41), 56),
            controlPoint1: pt(x(30), 30),
            controlPoint2: pt(x(34), 44))
    // Bottom cut of horn at the brow channel
    p.curve(to: pt(x(34), 59),
            controlPoint1: pt(x(38), 58),
            controlPoint2: pt(x(36), 58.8))
    p.close()

    // Inward-hooked tip blade folding back from the horn peak toward the center
    let hook = NSBezierPath()
    hook.move(to: pt(x(32.5), 17))
    hook.curve(to: pt(x(41.5), 34),
               controlPoint1: pt(x(37), 20),
               controlPoint2: pt(x(40), 27))
    hook.curve(to: pt(x(32), 24),
               controlPoint1: pt(x(38), 30),
               controlPoint2: pt(x(34.5), 26.5))
    hook.close()
    p.append(hook)
    return p
}

// 2. Central Forehead Dome + V-Collar Crest (nestled between the horns)
do {
    let dome = NSBezierPath()
    dome.move(to: pt(50, 52.5))
    dome.curve(to: pt(43, 41.5),
               controlPoint1: pt(46.5, 49.5),
               controlPoint2: pt(43.2, 45.5))
    dome.curve(to: pt(50, 39.2),
               controlPoint1: pt(44.5, 39.8),
               controlPoint2: pt(47.2, 39.2))
    dome.curve(to: pt(57, 41.5),
               controlPoint1: pt(52.8, 39.2),
               controlPoint2: pt(55.5, 39.8))
    dome.curve(to: pt(50, 52.5),
               controlPoint1: pt(56.8, 45.5),
               controlPoint2: pt(53.5, 49.5))
    dome.close()
    helm.append(dome)

    // Thin V-arch collar cradling the forehead dome
    let collar = NSBezierPath()
    collar.move(to: pt(41.2, 42.5))
    collar.curve(to: pt(50, 55.2),
                 controlPoint1: pt(41.2, 47.5),
                 controlPoint2: pt(45.5, 52))
    collar.curve(to: pt(58.8, 42.5),
                 controlPoint1: pt(54.5, 52),
                 controlPoint2: pt(58.8, 47.5))
    collar.line(to: pt(59.8, 45))
    collar.curve(to: pt(50, 58),
                 controlPoint1: pt(58.5, 50.5),
                 controlPoint2: pt(54.5, 54.8))
    collar.curve(to: pt(40.2, 45),
                 controlPoint1: pt(45.5, 54.8),
                 controlPoint2: pt(41.5, 50.5))
    collar.close()
    helm.append(collar)
}

// 3. Central V-Chevron Nose Guard / Fountain-Nib Spear
do {
    let nose = NSBezierPath()
    // Upper left wing of chevron
    nose.move(to: pt(41, 54))
    nose.line(to: pt(50, 62))
    nose.line(to: pt(59, 54))
    // Lower V-spear pointing down between the eyes to (50, 74.5)
    nose.line(to: pt(50, 74.5))
    nose.close()
    helm.append(nose)
}

// 4. Segmented Cheek & Jaw Guards (framing the eye cutouts)
addSymmetric(helm) { x in
    let cheek = NSBezierPath()
    // Upper cheek plate below the horn base, arching over the eye cutout
    cheek.move(to: pt(x(33.5), 62))
    cheek.curve(to: pt(x(42.5), 59),
                controlPoint1: pt(x(36.5), 61.5),
                controlPoint2: pt(x(39.5), 60.5))
    // Inner edge bordering the nose guard
    cheek.line(to: pt(x(46.5), 69.5))
    // Arched eye cutout sweeping up-left then down the temple
    cheek.curve(to: pt(x(36.5), 66.5),
                controlPoint1: pt(x(42.5), 66),
                controlPoint2: pt(x(38.5), 64.5))
    // Inner jaw edge descending toward chin
    cheek.line(to: pt(x(41), 76.5))
    // Upper gill-slit diagonal cut
    cheek.line(to: pt(x(34.5), 69))
    cheek.line(to: pt(x(33), 66.5))
    cheek.close()

    // Lower jaw blade below the gill-slit tapering to the chin point
    let jaw = NSBezierPath()
    jaw.move(to: pt(x(34.5), 72.5))
    jaw.line(to: pt(x(41.5), 80))
    jaw.line(to: pt(x(45.5), 88.5))
    jaw.line(to: pt(x(42), 88.5))
    jaw.curve(to: pt(x(34.5), 72.5),
              controlPoint1: pt(x(38.5), 83),
              controlPoint2: pt(x(35.5), 77))
    jaw.close()
    cheek.append(jaw)
    return cheek
}

// Soft drop shadow under the emerald helm on the white squircle
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = color(0x064E3B, 0.28)
shadow.shadowBlurRadius = 22
shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.set()
color(0x059669).setFill()
helm.fill()
NSGraphicsContext.restoreGraphicsState()

// Rich emerald gradient fill (#047857 -> #34D399) - authentic Loki signature emerald
NSGradient(starting: color(0x047857), ending: color(0x34D399))?.draw(in: helm, angle: 90)

// Carve the subtle pen-nib breather hole + slit in crisp white
color(0xF6F9FC).setFill()
let holeR: CGFloat = (1.8 / 100.0) * box
let holeCenter = pt(50, 64.5)
NSBezierPath(ovalIn: NSRect(x: holeCenter.x - holeR, y: holeCenter.y - holeR, width: holeR * 2, height: holeR * 2)).fill()

let nibSlit = NSBezierPath()
nibSlit.move(to: pt(50, 65))
nibSlit.line(to: pt(50, 72))
nibSlit.lineWidth = (1.3 / 100.0) * box
nibSlit.lineCapStyle = .round
color(0xF6F9FC).setStroke()
nibSlit.stroke()

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    fputs("png encode failed\n", stderr); exit(1)
}
try! png.write(to: URL(fileURLWithPath: outPath))
print("wrote \(outPath)")
