// Pixelates the Address column of a 1600px-wide Peers screenshot (real swarm peers' IPs) so none are published.
// Usage: pixelate-peers <png>
import CoreImage
import AppKit
let path = CommandLine.arguments[1]
let img = CIImage(contentsOf: URL(fileURLWithPath: path))!
let h = img.extent.height
// Address column below the header, top-origin coordinates -> CI bottom-origin.
let top = 600.0, x = 322.0, w = 255.0
let rect = CGRect(x: x, y: h - 1232, width: w, height: 1232 - top)
let f = CIFilter(name: "CIPixellate")!
f.setValue(img.cropped(to: rect), forKey: kCIInputImageKey); f.setValue(14, forKey: kCIInputScaleKey)
let out = f.outputImage!.cropped(to: rect).composited(over: img)
let ctx = CIContext()
try! ctx.writePNGRepresentation(of: out, to: URL(fileURLWithPath: path), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
