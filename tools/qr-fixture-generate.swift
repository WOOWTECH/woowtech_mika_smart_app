import AppKit
import CoreImage
import Foundation

// Public, synthetic values only; never place live pairing URLs in test fixtures.
let values = [
    "accepted": "https://fixture.invalid/pair#code=TESTCODE123",
    "foreign": "https://foreign.invalid/pair#code=TESTCODE123",
]
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let context = CIContext()
for (name, value) in values {
    let filter = CIFilter(name: "CIQRCodeGenerator")!
    filter.setValue(Data(value.utf8), forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    let image = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
    let rectangle = image.extent.integral.insetBy(dx: -40, dy: -40)
    let background = CIImage(color: CIColor.white).cropped(to: rectangle)
    let final = image.composited(over: background).cropped(to: rectangle)
    let cgImage = context.createCGImage(final, from: rectangle)!
    let bitmap = NSBitmapImageRep(cgImage: cgImage)
    try bitmap.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent(name + ".png"))
}
