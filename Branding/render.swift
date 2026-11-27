import AppKit

// The same overlapping panels and checkmark are used at every size.
func render(size: Int, menu: Bool, to url: URL) throws {
    let canvas = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                           bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(size) / 100
    canvas.scaleBy(x: scale, y: -scale)
    canvas.translateBy(x: 0, y: -100)

    func rounded(_ rect: CGRect, radius: CGFloat, color: NSColor) {
        canvas.setFillColor(color.cgColor)
        canvas.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        canvas.fillPath()
    }

    let mint = NSColor(srgbRed: 0.64, green: 0.97, blue: 0.83, alpha: 1)
    let ink = NSColor(srgbRed: 0.07, green: 0.20, blue: 0.18, alpha: 1)
    if !menu {
        rounded(CGRect(x: 7, y: 7, width: 86, height: 86), radius: 21, color: ink)
    } else {
        canvas.translateBy(x: -17, y: -17)
        canvas.scaleBy(x: 1.34, y: 1.34)
    }
    rounded(CGRect(x: 32, y: 24, width: 43, height: 43), radius: 9,
            color: menu ? NSColor.black.withAlphaComponent(0.5) : NSColor(srgbRed: 0.24, green: 0.56, blue: 0.46, alpha: 1))
    rounded(CGRect(x: 25, y: 32, width: 43, height: 44), radius: 9, color: menu ? .black : mint)
    canvas.setBlendMode(menu ? .clear : .normal)
    canvas.setStrokeColor(ink.cgColor)
    canvas.setLineWidth(menu ? 5.8 : 5.1)
    canvas.setLineCap(.round)
    canvas.setLineJoin(.round)
    canvas.move(to: CGPoint(x: 35, y: 53))
    canvas.addLine(to: CGPoint(x: 43, y: 61))
    canvas.addLine(to: CGPoint(x: 58, y: 46))
    canvas.strokePath()
    let bitmap = NSBitmapImageRep(cgImage: canvas.makeImage()!)
    try bitmap.representation(using: .png, properties: [:])!.write(to: url)
}

try render(size: 1024, menu: false, to: URL(fileURLWithPath: "Branding/TaskPanel.png"))
try render(size: 72, menu: true, to: URL(fileURLWithPath: "Branding/MenuBar.png"))
