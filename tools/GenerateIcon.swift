// Generates Richer's app-icon PNGs into the AppIcon.appiconset.
// Run from the repo root:
//     swift tools/GenerateIcon.swift
//
// Design: squircle background with a pink → purple gradient, a wand forming the leg of an R,
// and a four-pointed star at its tip.

import AppKit
import CoreGraphics

let outputDir = "Richer/Resources/Assets.xcassets/AppIcon.appiconset"

struct IconSize { let name: String; let px: Int }

let sizes: [IconSize] = [
    IconSize(name: "icon_16x16.png",     px: 16),
    IconSize(name: "icon_16x16@2x.png",  px: 32),
    IconSize(name: "icon_32x32.png",     px: 32),
    IconSize(name: "icon_32x32@2x.png",  px: 64),
    IconSize(name: "icon_128x128.png",   px: 128),
    IconSize(name: "icon_128x128@2x.png", px: 256),
    IconSize(name: "icon_256x256.png",   px: 256),
    IconSize(name: "icon_256x256@2x.png", px: 512),
    IconSize(name: "icon_512x512.png",   px: 512),
    IconSize(name: "icon_512x512@2x.png", px: 1024),
]

func drawIcon(size px: Int) -> Data {
    let s = CGFloat(px)
    let cs = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: px,
        height: px,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    // Inset the tile so the shadow and rounded silhouette fit the Dock grid.
    ctx.scaleBy(x:s/100,y:s/100)
    let tile = CGPath(roundedRect:CGRect(x:9,y:9,width:82,height:82),
                      cornerWidth:18.5,cornerHeight:18.5,transform:nil)
    ctx.saveGState()
    ctx.setShadow(offset:CGSize(width:0,height:-1.4),blur:3.5,color:CGColor(gray:0,alpha:0.26))
    ctx.addPath(tile)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()
    ctx.translateBy(x:9,y:9)
    ctx.scaleBy(x:82/s,y:82/s)

    // Diagonal pink → purple gradient (top-left lighter, bottom-right deeper).
    let topLeft  = CGColor(red: 1.00, green: 0.45, blue: 0.65, alpha: 1.0)
    let bottomRt = CGColor(red: 0.42, green: 0.16, blue: 0.92, alpha: 1.0)
    let gradient = CGGradient(colorsSpace: cs,
                              colors: [topLeft, bottomRt] as CFArray,
                              locations: [0.0, 1.0])!
    ctx.drawLinearGradient(gradient,
                           start: CGPoint(x: 0, y: s),
                           end: CGPoint(x: s, y: 0),
                           options: [])

    // Soft top-edge highlight for a subtle 3D feel.
    let hi1 = CGColor(red: 1, green: 1, blue: 1, alpha: 0.22)
    let hi2 = CGColor(red: 1, green: 1, blue: 1, alpha: 0.0)
    let highlight = CGGradient(colorsSpace: cs,
                               colors: [hi1, hi2] as CFArray,
                               locations: [0.0, 1.0])!
    ctx.drawLinearGradient(highlight,
                           start: CGPoint(x: 0, y: s),
                           end: CGPoint(x: 0, y: s * 0.55),
                           options: [])

    ctx.restoreGState()
    ctx.addPath(tile)
    ctx.setLineWidth(0.8)
    ctx.setStrokeColor(gray:1,alpha:0.22)
    ctx.strokePath()
    ctx.setShadow(offset:CGSize(width:0,height:-0.9),blur:1.5,color:CGColor(gray:0,alpha:0.14))
    drawWand(ctx, compact:px <= 32)
    return png(ctx)
}

func png(_ ctx: CGContext) -> Data {
    NSBitmapImageRep(cgImage:ctx.makeImage()!).representation(using:.png,properties:[:])!
}

func drawMenuBarIcon(size px: Int) -> Data {
    let ctx = CGContext(data:nil,width:px,height:px,bitsPerComponent:8,bytesPerRow:0,
                        space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(px)/70
    ctx.scaleBy(x:scale,y:scale)
    ctx.translateBy(x:-15,y:-15)
    drawWand(ctx,compact:true)
    return png(ctx)
}

// Shared silhouette. Keep the counter open at menu-bar sizes.
func drawWand(_ ctx: CGContext, compact: Bool) {
    ctx.setStrokeColor(gray:1,alpha:1)
    ctx.setFillColor(gray:1,alpha:1)
    ctx.setLineWidth(compact ? 8 : 7.2)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.move(to:CGPoint(x:30,y:27))
    ctx.addLine(to:CGPoint(x:38,y:72))
    ctx.addLine(to:CGPoint(x:55,y:72))
    ctx.addCurve(to:CGPoint(x:66,y:52),control1:CGPoint(x:69,y:72),control2:CGPoint(x:73,y:58))
    ctx.strokePath()
    ctx.move(to:CGPoint(x:56,y:38))
    ctx.addLine(to:CGPoint(x:67,y:27))
    ctx.strokePath()

    func sparkle(at p: CGPoint, radius r: CGFloat) {
        let path = CGMutablePath()
        let inner = r * 0.25
        path.move(to: CGPoint(x: p.x, y: p.y + r))
        path.addQuadCurve(to: CGPoint(x: p.x + r, y: p.y),
                          control: CGPoint(x: p.x + inner, y: p.y + inner))
        path.addQuadCurve(to: CGPoint(x: p.x, y: p.y - r),
                          control: CGPoint(x: p.x + inner, y: p.y - inner))
        path.addQuadCurve(to: CGPoint(x: p.x - r, y: p.y),
                          control: CGPoint(x: p.x - inner, y: p.y - inner))
        path.addQuadCurve(to: CGPoint(x: p.x, y: p.y + r),
                          control: CGPoint(x: p.x - inner, y: p.y + inner))
        path.closeSubpath()
        ctx.addPath(path)
        ctx.fillPath()
    }

    sparkle(at:CGPoint(x:51,y:48),radius:compact ? 11 : 11.5)
}

let menuBarDir = "Richer/Resources/Assets.xcassets/MenuBarIcon.imageset"

let fm = FileManager.default
try? fm.createDirectory(atPath: outputDir, withIntermediateDirectories: true)
try? fm.createDirectory(atPath: menuBarDir, withIntermediateDirectories: true)

for entry in sizes {
    let data = drawIcon(size: entry.px)
    let url = URL(fileURLWithPath: outputDir).appendingPathComponent(entry.name)
    try data.write(to: url)
    print("Wrote \(url.path) (\(entry.px)x\(entry.px))")
}

// Menu bar: 18x18 @1x and 36x36 @2x are the standard sizes.
struct MenuSize { let name: String; let px: Int }
let menuSizes: [MenuSize] = [
    MenuSize(name: "menubar_18.png",     px: 18),
    MenuSize(name: "menubar_18@2x.png",  px: 36),
]
for entry in menuSizes {
    let data = drawMenuBarIcon(size: entry.px)
    let url = URL(fileURLWithPath: menuBarDir).appendingPathComponent(entry.name)
    try data.write(to: url)
    print("Wrote \(url.path) (\(entry.px)x\(entry.px))")
}

// Write Contents.json for menu bar imageset (template rendering).
let menuContents = """
{
  "images" : [
    { "filename" : "menubar_18.png",    "idiom" : "universal", "scale" : "1x" },
    { "filename" : "menubar_18@2x.png", "idiom" : "universal", "scale" : "2x" }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  },
  "properties" : {
    "template-rendering-intent" : "template"
  }
}
"""
try menuContents.write(
    toFile: "\(menuBarDir)/Contents.json",
    atomically: true,
    encoding: .utf8
)

print("Done.")
