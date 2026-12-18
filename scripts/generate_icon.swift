import AppKit
import CoreGraphics

private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

private func color(_ rgb: UInt32, alpha: CGFloat = 1) -> CGColor {
    let red = CGFloat((rgb >> 16) & 0xff) / 255
    let green = CGFloat((rgb >> 8) & 0xff) / 255
    let blue = CGFloat(rgb & 0xff) / 255
    return CGColor(colorSpace: colorSpace, components: [red, green, blue, alpha])!
}

private func drawIcon(in context: CGContext, pixels: Int) {
    let canvas = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    let plate = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                       cornerWidth: 185, cornerHeight: 185, transform: nil)
    let scale = CGFloat(pixels) / canvas.width
    let small = pixels <= 32
    context.clear(CGRect(x: 0, y: 0, width: pixels, height: pixels))
    context.scaleBy(x: scale, y: scale)

    func shade(_ colors: [CGColor], from start: CGPoint, to end: CGPoint) {
        let gradient = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: nil)!
        context.drawLinearGradient(gradient, start: start, end: end,
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    func glow(_ colors: [CGColor], at center: CGPoint, radius: CGFloat) {
        let gradient = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: nil)!
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                   endCenter: center, endRadius: radius, options: [])
    }

    func stroke(_ path: CGPath, with tint: CGColor, width: CGFloat) {
        context.addPath(path)
        context.setStrokeColor(tint)
        context.setLineWidth(width)
        context.strokePath()
    }

    context.saveGState()
    // Shadow dimensions are in device space for the bitmap context.
    context.setShadow(offset: CGSize(width: 0, height: -16 * scale), blur: 34 * scale,
                      color: color(0x061320, alpha: 0.48))
    context.addPath(plate)
    context.setFillColor(color(0x091728))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(plate)
    context.clip()
    shade([color(0x183f55), color(0x10263e), color(0x090f24)],
          from: CGPoint(x: 280, y: 925), to: CGPoint(x: 725, y: 110))
    glow([color(0x4dd5ba, alpha: 0.55), color(0x4dd5ba, alpha: 0)],
         at: CGPoint(x: 245, y: 758), radius: 460)
    glow([color(0x7f79db, alpha: 0.52), color(0x7f79db, alpha: 0)],
         at: CGPoint(x: 803, y: 221), radius: 465)
    stroke(plate, with: color(0xd8fff6, alpha: 0.24), width: 9)

    let ring = CGPath(ellipseIn: CGRect(x: 238, y: 238, width: 548, height: 548), transform: nil)
    context.saveGState()
    context.addPath(ring)
    context.clip()
    shade([color(0xd8fff6, alpha: 0.26), color(0x193049, alpha: 0.76),
           color(0x56758b, alpha: 0.42)],
          from: CGPoint(x: 355, y: 770), to: CGPoint(x: 678, y: 251))
    glow([color(0xe9aa74, alpha: 0.68), color(0x9de6cb, alpha: 0.20),
          color(0x9de6cb, alpha: 0)],
         at: CGPoint(x: 489, y: 502), radius: 271)
    context.restoreGState()

    // Fill the outline with a gradient to give the glass a lit upper rim.
    context.saveGState()
    context.addPath(ring)
    context.setLineWidth(small ? 35 : 13)
    context.replacePathWithStrokedPath()
    context.clip()
    shade([color(0xe1fff5, alpha: 0.93), color(0xb8e9dc, alpha: 0.38),
           color(0xb1bbfc, alpha: 0.74)],
          from: CGPoint(x: 352, y: 785), to: CGPoint(x: 655, y: 231))
    context.restoreGState()

    if !small {
        let innerRim = CGPath(ellipseIn: CGRect(x: 260, y: 260, width: 504, height: 504), transform: nil)
        stroke(innerRim, with: color(0xd0fff5, alpha: 0.18), width: 3)
    }

    let moon = CGMutablePath()
    moon.move(to: CGPoint(x: 551, y: 692))
    moon.addCurve(to: CGPoint(x: 351, y: 489),
                  control1: CGPoint(x: 433, y: 701), control2: CGPoint(x: 344, y: 609))
    moon.addCurve(to: CGPoint(x: 531, y: 337),
                  control1: CGPoint(x: 356, y: 397), control2: CGPoint(x: 436, y: 330))
    moon.addCurve(to: CGPoint(x: 687, y: 444),
                  control1: CGPoint(x: 600, y: 342), control2: CGPoint(x: 658, y: 379))
    moon.addCurve(to: CGPoint(x: small ? 509 : 476, y: 484),
                  control1: CGPoint(x: 609, y: 396), control2: CGPoint(x: small ? 554 : 511, y: 412))
    moon.addCurve(to: CGPoint(x: 551, y: 692),
                  control1: CGPoint(x: small ? 464 : 437, y: 557), control2: CGPoint(x: 477, y: 645))
    moon.closeSubpath()

    context.saveGState()
    context.addPath(moon)
    context.clip()
    shade([color(0xfff2ce), color(0xffce91), color(0xe6a465), color(0xa6e5cf)],
          from: CGPoint(x: 448, y: 692), to: CGPoint(x: 580, y: 338))
    context.restoreGState()
    context.restoreGState()
}

private func generateIcon(at output: URL) throws {
    let fileManager = FileManager.default
    let temporary = fileManager.temporaryDirectory.appendingPathComponent("lumenrest-\(UUID().uuidString)")
    let iconset = temporary.appendingPathComponent("AppIcon.iconset", isDirectory: true)
    try fileManager.createDirectory(at: temporary, withIntermediateDirectories: false)
    defer { try? fileManager.removeItem(at: temporary) }
    try fileManager.createDirectory(at: iconset, withIntermediateDirectories: false)

    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let pixels = points * scale
            let suffix = scale == 2 ? "@2x" : ""
            let filename = "icon_\(points)x\(points)\(suffix).png"
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels,
                                                 pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0),
                  let data = bitmap.bitmapData,
                  let context = CGContext(data: data, width: pixels, height: pixels,
                                          bitsPerComponent: 8, bytesPerRow: bitmap.bytesPerRow,
                                          space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: filename])
            }
            drawIcon(in: context, pixels: pixels)
            context.flush()
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: filename])
            }
            try png.write(to: iconset.appendingPathComponent(filename))
            print("[generate_icon] \(filename) \(pixels)x\(pixels)")
        }
    }

    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
    try iconutil.run()
    iconutil.waitUntilExit()
    guard iconutil.terminationStatus == 0 else {
        throw NSError(domain: "iconutil", code: Int(iconutil.terminationStatus),
                      userInfo: [NSLocalizedDescriptionKey: "iconutil exited with status \(iconutil.terminationStatus)"])
    }
}

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: swift scripts/generate_icon.swift <output_icns_path>\n", stderr)
    exit(2)
}

do {
    let output = URL(fileURLWithPath: CommandLine.arguments[1])
    try generateIcon(at: output)
    print("[generate_icon] Created \(output.path)")
} catch {
    fputs("[generate_icon] \(error.localizedDescription)\n", stderr)
    exit(1)
}
