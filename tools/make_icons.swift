// Gera os ícones dos apps: swift tools/make_icons.swift
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

/// Desenha o ícone num quadrado de lado `s`. `mac` = forma arredondada com margem (padrão do macOS).
func render(_ s: Int, mac: Bool) -> CGImage {
    let S = CGFloat(s)
    let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: S); ctx.scaleBy(x: 1, y: -1) // origem no canto superior esquerdo

    // Área do ícone
    var rect = CGRect(x: 0, y: 0, width: S, height: S)
    if mac {
        let inset = S * 100 / 1024
        rect = rect.insetBy(dx: inset, dy: inset)
        let path = CGPath(roundedRect: rect, cornerWidth: rect.width * 0.225, cornerHeight: rect.width * 0.225, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: S * 0.01), blur: S * 0.03, color: rgb(0, 0, 0, 0.35))
        ctx.addPath(path); ctx.setFillColor(rgb(30, 34, 48)); ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(path); ctx.clip()
    }
    let W = rect.width
    func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * W, y: rect.minY + y * W) }

    // Fundo: azul-escuro com degradê
    let bg = CGGradient(colorsSpace: nil, colors: [rgb(44, 52, 78), rgb(18, 21, 32)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: P(0, 0), end: P(0, 1), options: [])

    // Rampa amarela (cunha) descendo para a direita
    let angle: CGFloat = 22 * .pi / 180
    let top = P(0.0, 0.50), bottomRight = P(1.0, 0.50 + tan(angle))
    ctx.beginPath()
    ctx.move(to: top); ctx.addLine(to: bottomRight); ctx.addLine(to: P(1.0, 1.0)); ctx.addLine(to: P(0.0, 1.0))
    ctx.closePath()
    ctx.setFillColor(rgb(255, 212, 0)); ctx.fillPath()
    // Borda clara na superfície da rampa
    ctx.setStrokeColor(rgb(255, 236, 120)); ctx.setLineWidth(W * 0.018)
    ctx.move(to: top); ctx.addLine(to: bottomRight); ctx.strokePath()

    // Bolinha apoiada na rampa
    let R = W * 0.25
    let along: CGFloat = 0.47 * W
    let surf = CGPoint(x: top.x + along * cos(angle), y: top.y + along * sin(angle))
    let lift = R + W * 0.012
    let c = CGPoint(x: surf.x + lift * sin(angle), y: surf.y - lift * cos(angle))
    // sombra
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: W * 0.01, height: W * 0.02), blur: W * 0.04, color: rgb(0, 0, 0, 0.45))
    ctx.addEllipse(in: CGRect(x: c.x - R, y: c.y - R, width: 2 * R, height: 2 * R))
    ctx.setFillColor(rgb(0, 0, 0)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: c.x - R, y: c.y - R, width: 2 * R, height: 2 * R)); ctx.clip()
    // metades: linha divisória inclinada (mostra a rotação)
    let split: CGFloat = -55 * .pi / 180
    let d = CGPoint(x: cos(split), y: sin(split)), n = CGPoint(x: -d.y, y: d.x)
    func half(_ sign: CGFloat, _ color: CGColor) {
        ctx.beginPath()
        ctx.move(to: CGPoint(x: c.x - d.x * 2 * R, y: c.y - d.y * 2 * R))
        ctx.addLine(to: CGPoint(x: c.x + d.x * 2 * R, y: c.y + d.y * 2 * R))
        ctx.addLine(to: CGPoint(x: c.x + d.x * 2 * R + sign * n.x * 2 * R, y: c.y + d.y * 2 * R + sign * n.y * 2 * R))
        ctx.addLine(to: CGPoint(x: c.x - d.x * 2 * R + sign * n.x * 2 * R, y: c.y - d.y * 2 * R + sign * n.y * 2 * R))
        ctx.closePath(); ctx.setFillColor(color); ctx.fillPath()
    }
    half(1, rgb(0, 190, 70))   // verde chroma
    half(-1, rgb(0, 80, 210))  // azul chroma
    // volume: brilho e sombreado
    let shade = CGGradient(colorsSpace: nil, colors: [rgb(255, 255, 255, 0.45), rgb(255, 255, 255, 0), rgb(0, 0, 0, 0.35)] as CFArray,
                           locations: [0, 0.45, 1])!
    ctx.drawRadialGradient(shade, startCenter: CGPoint(x: c.x - R * 0.35, y: c.y - R * 0.4), startRadius: 0,
                           endCenter: c, endRadius: R * 1.05, options: [.drawsAfterEndLocation])
    ctx.restoreGState()

    // Seta de rotação em volta da bolinha
    ctx.setStrokeColor(rgb(255, 255, 255, 0.9)); ctx.setLineWidth(W * 0.03); ctx.setLineCap(.round)
    let ar = R * 1.32
    let a0: CGFloat = -150 * .pi / 180, a1: CGFloat = -60 * .pi / 180
    ctx.addArc(center: c, radius: ar, startAngle: a0, endAngle: a1 - 0.12, clockwise: false); ctx.strokePath()
    let tip = CGPoint(x: c.x + ar * cos(a1), y: c.y + ar * sin(a1))
    let tan1 = CGPoint(x: -sin(a1), y: cos(a1)) // direção do movimento
    let hl = W * 0.06
    ctx.setFillColor(rgb(255, 255, 255, 0.9))
    ctx.beginPath()
    ctx.move(to: CGPoint(x: tip.x + tan1.x * hl, y: tip.y + tan1.y * hl))
    ctx.addLine(to: CGPoint(x: tip.x - tan1.x * hl * 0.3 + cos(a1) * hl * 0.8, y: tip.y - tan1.y * hl * 0.3 + sin(a1) * hl * 0.8))
    ctx.addLine(to: CGPoint(x: tip.x - tan1.x * hl * 0.3 - cos(a1) * hl * 0.8, y: tip.y - tan1.y * hl * 0.3 - sin(a1) * hl * 0.8))
    ctx.closePath(); ctx.fillPath()

    return ctx.makeImage()!
}

func write(_ img: CGImage, _ path: String, opaque: Bool) {
    var out = img
    if opaque { // o iOS não aceita transparência no ícone
        let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        out = ctx.makeImage()!
    }
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, out, nil)
    CGImageDestinationFinalize(dest)
}

let root = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let fm = FileManager.default

// iOS: um ícone 1024 (o Xcode gera os outros tamanhos)
let iosDir = "\(root)/iOS/Assets.xcassets/AppIcon.appiconset"
try fm.createDirectory(atPath: iosDir, withIntermediateDirectories: true)
write(render(1024, mac: false), "\(iosDir)/icon_1024.png", opaque: true)
try #"{"images":[{"filename":"icon_1024.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}"#
    .write(toFile: "\(iosDir)/Contents.json", atomically: true, encoding: .utf8)

// macOS: todos os tamanhos
let macDir = "\(root)/Mac/Assets.xcassets/AppIcon.appiconset"
try fm.createDirectory(atPath: macDir, withIntermediateDirectories: true)
var images: [String] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(pt)x\(pt)@\(scale)x.png"
        write(render(pt * scale, mac: true), "\(macDir)/\(name)", opaque: false)
        images.append(#"{"filename":"\#(name)","idiom":"mac","scale":"\#(scale)x","size":"\#(pt)x\#(pt)"}"#)
    }
}
try #"{"images":[\#(images.joined(separator: ","))],"info":{"author":"xcode","version":1}}"#
    .write(toFile: "\(macDir)/Contents.json", atomically: true, encoding: .utf8)
for dir in ["\(root)/iOS/Assets.xcassets", "\(root)/Mac/Assets.xcassets"] {
    try #"{"info":{"author":"xcode","version":1}}"#.write(toFile: "\(dir)/Contents.json", atomically: true, encoding: .utf8)
}
print("Ícones gerados.")
