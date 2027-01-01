#if !targetEnvironment(simulator)
#error("Isolated simulator target only.")
#endif
extension PictureView {
    func fixture() {
        guard bounds.width>0 else { return }
        var px: CVPixelBuffer?
        let attrs:[CFString:Any]=[kCVPixelBufferIOSurfacePropertiesKey:[:],kCVPixelBufferMetalCompatibilityKey:true]
        guard CVPixelBufferCreate(nil,960,600,kCVPixelFormatType_32BGRA,attrs as CFDictionary,&px) == kCVReturnSuccess, let px else {return}
        CIContext().render(CIImage(color:CIColor(red:0.0,green:0.35,blue:0.53)).cropped(to:CGRect(x:0,y:0,width:960,height:600)),to:px)
        draw(px,1)
    }
}
