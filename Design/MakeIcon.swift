// Fabrique l'icône et les images de l'animation d'ouverture à partir de Design/icon-source.png (le visuel d'origine,
// un carré arrondi posé sur un fond sombre).
//   swiftc -O Design/MakeIcon.swift -o /tmp/makeicon && /tmp/makeicon Design/icon-source.png Shared/Assets.xcassets
// - AppIcon.png : l'intérieur du carré, plein cadre. iOS applique son propre arrondi, donc on prolonge les couleurs
//   dans les coins au lieu d'y laisser le fond sombre de l'image source.
// - Splash.png : la même image, pour l'animation.
// - SplashBack.png : le fond seul, sans les filaments du sillage (érosion + flou). L'animation fait varier la différence.
import AppKit
import CoreImage

let source = NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))!
let assets = URL(fileURLWithPath: CommandLine.arguments[2])
// Bords du carré arrondi dans l'image source (mesurés), et forme intérieure sûre : 12 px de retrait, coins de 275 px.
let left = 114.0, right = 1129.0, top = 121.0, bottom = 1135.0
let inset = 12.0, radius = 275.0

func pixel(_ x: Double, _ y: Double) -> SIMD3<Double> {
    func at(_ xi: Int, _ yi: Int) -> SIMD3<Double> {
        let p = source.bitmapData! + (min(max(yi, 0), source.pixelsHigh - 1) * source.bytesPerRow + min(max(xi, 0), source.pixelsWide - 1) * source.samplesPerPixel)
        return SIMD3(Double(p[0]), Double(p[1]), Double(p[2]))
    }
    let x0 = floor(x), y0 = floor(y), fx = x - x0, fy = y - y0
    let a = at(Int(x0), Int(y0)), b = at(Int(x0) + 1, Int(y0)), c = at(Int(x0), Int(y0) + 1), d = at(Int(x0) + 1, Int(y0) + 1)
    return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
}

/// Ramène un point dans le carré arrondi intérieur : hors de la forme, on reprend la couleur du bord le plus proche.
func clamped(_ x: Double, _ y: Double) -> (Double, Double) {
    let l = left + inset, r = right - inset, t = top + inset, b = bottom - inset
    var x = min(max(x, l), r), y = min(max(y, t), b)
    let cx = x < l + radius ? l + radius : (x > r - radius ? r - radius : x)
    let cy = y < t + radius ? t + radius : (y > b - radius ? b - radius : y)
    if cx != x, cy != y {
        let dx = x - cx, dy = y - cy, distance = (dx * dx + dy * dy).squareRoot()
        if distance > radius { x = cx + dx / distance * radius; y = cy + dy / distance * radius }
    }
    return (x, y)
}

let size = 1024
var bytes = [UInt8](repeating: 255, count: size * size * 4)
for row in 0..<size {
    for col in 0..<size {
        let (x, y) = clamped(left + (Double(col) + 0.5) / Double(size) * (right - left), top + (Double(row) + 0.5) / Double(size) * (bottom - top))
        let c = pixel(x - 0.5, y - 0.5)
        let i = (row * size + col) * 4
        bytes[i] = UInt8(c.x.rounded()); bytes[i + 1] = UInt8(c.y.rounded()); bytes[i + 2] = UInt8(c.z.rounded())
    }
}
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let image = bytes.withUnsafeMutableBytes {
    CGContext(data: $0.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: space,
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
}
func write(_ image: CGImage, _ path: String) throws {
    let url = assets.appending(path: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: url)
}
try write(image, "AppIcon.appiconset/AppIcon.png")
try write(image, "Splash.imageset/Splash.png")

// Fond sans sillage : le minimum local efface les filaments fins, le flou lisse le résultat.
let context = CIContext()
let input = CIImage(cgImage: image).clampedToExtent()
let back = input.applyingFilter("CIMorphologyMinimum", parameters: ["inputRadius": 14])
    .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": 22])
try write(context.createCGImage(back, from: CGRect(x: 0, y: 0, width: size, height: size), format: .RGBA8, colorSpace: space)!,
          "SplashBack.imageset/SplashBack.png")
print("Icône et images d'ouverture écrites dans \(assets.path)")
