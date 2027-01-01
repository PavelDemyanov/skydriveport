// Round-trip a synthetic Mac invitation with Apple's QR detector. No screens, photos or real keys.
import Foundation
import CoreImage.CIFilterBuiltins
import CallCore
import Vision

@main
struct QRTest {
    static func main() throws {
        for name in ["Demo Mac","Демонстрационный компьютер для проверки"] {
            let item = Invitation(name:name,hosts:["192.168.10.11","10.0.0.12","100.64.0.13"],key:.generate())
            let filter=CIFilter.qrCodeGenerator()
            filter.message=Data(item.qr!.utf8)
            filter.correctionLevel="M"
            let symbol=filter.outputImage!.transformed(by:.init(scaleX:6,y:6))
            let cg=CIContext().createCGImage(symbol,from:symbol.extent)!
            for scale in [1,2] {
                let w=264*scale
                let ctx=CGContext(data:nil,width:w,height:w,bitsPerComponent:8,bytesPerRow:0,
                                  space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.interpolationQuality = .none
                ctx.setFillColor(red:1,green:1,blue:1,alpha:1)
                ctx.fill(CGRect(x:0,y:0,width:w,height:w))
                ctx.draw(cg,in:CGRect(x:18*scale,y:18*scale,width:228*scale,height:228*scale))
                let request = VNDetectBarcodesRequest()
                request.symbologies=[.qr]
                try VNImageRequestHandler(cgImage:ctx.makeImage()!,options:[:]).perform([request])
                guard let text=request.results?.first?.payloadStringValue else { print("FAIL decode QR at \(scale)x");exit(2) }
                let recovered=try Invitation.decode(text)
                guard recovered.secret == item.secret && recovered.hosts == item.hosts && recovered.name == item.name else {exit(3)}
                print("PASS QR, \(scale)x, \(name.count) characters")
            }
        }
    }
}
