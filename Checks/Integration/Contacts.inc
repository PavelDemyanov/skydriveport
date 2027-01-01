// Appended to the disposable simulator copy of VideoDisplay.swift only.
// Drive the same recognizer callbacks as UIKit, with a complete contact set.
#if !targetEnvironment(simulator)
#error("Simulation only")
#endif
extension PictureView {
    var testNativeReading: Bool { ready && newest > 0 && hasFocusedImage && pixels.width == 1536 && pixels.height == 960 }
    func testCenterZoom(_ scale:CGFloat = 3.2) {
        cancelInput()
        setZoomScale(scale,animated:false)
        centerContent()
        setContentOffset(bounded(CGPoint(x:canvas.frame.midX-bounds.width/2,
                                         y:canvas.frame.midY-bounds.height/2)),animated:false)
        rememberFocus()
    }

    var testImageWidth: CGFloat { canvas.frame.width }

    func testContacts(_ number: Int, dx: CGFloat, dy: CGFloat, elapsed: Double = 0.1) {
        let start = Dictionary(uniqueKeysWithValues: (1...number).map {
            ($0, CGPoint(x: 55 * $0, y: 120))
        })
        var group = FingerGroup()
        padRecognizer.start?()
        padRecognizer.additionalFinger?()
        if number == 2 {
            let anchor=convert(CGPoint(x:bounds.midX,y:bounds.midY),to:nil)
            padRecognizer.pairOrigin?(anchor)
        }
        group.begin(start, at:0)
        if let effect = group.sample(start.mapValues({ CGPoint(x:$0.x+dx,y:$0.y+dy) }), at:elapsed) {
            padRecognizer.groupOutput?(effect)
        }
        padRecognizer.groupLift?()
        padRecognizer.finish?(false)
    }
}

extension PictureView {
    // At 3.2x the anchor is the center of the visible screen. Drive the
    // real coalescer, drag lease, camera follow and frame checks. UIKit
    // recognition itself is checked in TouchLab, including the folded pad.
    func testGrab(_ direction:CGFloat = 1) {
        let c = convert(CGPoint(x:bounds.midX,y:bounds.midY),to:nil)
        let step = CGPoint(x:direction*canvas.frame.width/16,y:0)
        padRecognizer.start?()
        switch screenMode {
        case .direct:
            padRecognizer.directStart?(c)
            padRecognizer.directOutput?(.armed)
            padRecognizer.directOutput?(.drag(step))
        case .trackpad:
            padRecognizer.output?(.hold)
            padRecognizer.output?(.drag(step,0.05))
        case .viewOnly: break
        }
    }
    func testGrabMove() {
        if screenMode == .trackpad {
            padRecognizer.output?(.drag(CGPoint(x:canvas.frame.width/16,y:0),0.05))
        } else {
            padRecognizer.directOutput?(.drag(CGPoint(x:-canvas.frame.width/8,y:canvas.frame.width/16)))
        }
    }
    func testLift() { padRecognizer.finish?(false) }
    func testInterrupt() { padRecognizer.additionalFinger?() }
    func testLateSample() { testGrabMove(); testLift() }
}
