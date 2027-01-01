import SwiftUI

/// Physical corner geometry in the same coordinate system as the video.
/// Keep a keyboard row down by the glass, giving its ends horizontal room
/// instead of adding a strip of empty space below the entire row.
struct PanelClearance: Equatable {
    var roundEnds = false
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
    var topInset: CGFloat = 0
    var rightInset: CGFloat = 0
}

struct OutsideCorners {
    var lowerLeft: CGFloat = 50
    var lowerRight: CGFloat = 50
    var upperRight: CGFloat = 50

    init() {}
    init(_ geometry: GeometryProxy) {
        if #available(iOS 27.0, *) {
            let edges = geometry.safeAreaInsets
            let rect = CGRect(x:-edges.leading,y:-edges.top,
                              width:geometry.size.width + edges.leading + edges.trailing,
                              height:geometry.size.height + edges.top + edges.bottom)
            if let corners = geometry.concentricCornerRadii(in:rect) {
                lowerLeft = corners.bottomLeading
                lowerRight = corners.bottomTrailing
                upperRight = corners.topTrailing
            }
        }
    }

    /// The safe rectangle can already be inset, especially after rotation.
    /// A hinge is not a screen corner. Never apply the margin twice.
    func keyboard(_ row: CGRect, in glass: CGRect) -> PanelClearance {
        let bottom = max(0,glass.maxY-row.maxY) + 5
        func extra(_ radius:CGFloat, distance:CGFloat) -> CGFloat {
            guard bottom < 18, distance < 30 else { return 0 }
            let edge = min(26, max(15, radius*0.36)) - max(0,bottom-7)
            return max(0, ceil(edge) - distance - 4)
        }
        return PanelClearance(roundEnds:bottom < 18,
                              leading:extra(lowerLeft, distance:row.minX-glass.minX),
                              trailing:extra(lowerRight, distance:glass.maxX-row.maxX))
    }

    func restore(_ panel: CGRect, in glass: CGRect) -> PanelClearance {
        let top = panel.minY - glass.minY, right = glass.maxX - panel.maxX
        let edge = min(24, max(17, ceil(upperRight*0.34)))
        return PanelClearance(topInset:max(0,edge-top), rightInset:max(0,edge-right))
    }
}

/// Everything uses the actual safe window, including a narrow Split View.
struct DisplaySpace {
    let corners: OutsideCorners
    let safe: CGRect
    let edgeToEdge: CGRect
    let division: Division?
    let occlusions: [CGRect]

    struct Division {
        let first: CGRect
        let second: CGRect
        let vertical: Bool
    }

    init(_ geometry: GeometryProxy) {
        var fold: CGRect?
        var obstacles = [CGRect]()
        if #available(iOS 27.1, *) {
            fold = geometry.reservedRegions(kind: .division).first(where: { $0.isActive })?.frame
            obstacles = geometry.reservedRegions(kind: .occlusion).filter(\.isActive).map(\.frame)
        }
        self.init(size: geometry.size, insets: geometry.safeAreaInsets, fold: fold, occlusions: obstacles,
                  corners:OutsideCorners(geometry))
    }

    init(size: CGSize, insets: EdgeInsets, fold: CGRect?, occlusions: [CGRect], corners: OutsideCorners = OutsideCorners()) {
        self.corners = corners
        let window = CGRect(origin: .zero, size: size)
        safe = window
        self.occlusions = occlusions
        edgeToEdge = CGRect(x: -insets.leading, y: -insets.top,
                            width: size.width + insets.leading + insets.trailing,
                            height: size.height + insets.top + insets.bottom)
        // The crease may be outside the app in Split View. A flat Duo reports
        // no active division. Never cut the canvas in half just for being wide.
        if let fold, fold.height > fold.width, fold.minX >= 230, window.maxX - fold.maxX >= 245 {
            division = Division(first: CGRect(x: 0, y: 0, width: fold.minX, height: size.height),
                                second: CGRect(x: fold.maxX, y: 0, width: window.maxX-fold.maxX, height: size.height),
                                vertical: true)
        } else if let fold, fold.width > fold.height, fold.minY >= 150, window.maxY - fold.maxY >= 175 {
            division = Division(first: CGRect(x: 0, y: 0, width: size.width, height: fold.minY),
                                second: CGRect(x: 0, y: fold.maxY, width: size.width, height: window.maxY-fold.maxY),
                                vertical: false)
        } else {
            division = nil
        }
    }

    // Honor the camera cutout even with the status bar hidden. If the camera
    // fits in a black bar, keep the full video area. At higher zoom the user
    // can pan the image, so keep the viewport constant throughout the gesture.
    func immersiveVideo(aspect: CGFloat) -> CGRect {
        var result = edgeToEdge
        guard aspect.isFinite && aspect > 0 else { return safe }
        for region in occlusions where !region.isEmpty {
            let lens = region.insetBy(dx: -3, dy: -3)
            let width = min(result.width, result.height * aspect)
            let height = width / aspect
            let image = CGRect(x: result.midX - width/2, y: result.midY - height/2, width: width, height: height)
            guard image.intersects(lens) else { continue }
            let candidates = [
                CGRect(x: result.minX, y: result.minY, width: result.width, height: max(0, lens.minY - result.minY)),
                CGRect(x: result.minX, y: lens.maxY, width: result.width, height: max(0, result.maxY - lens.maxY)),
                CGRect(x: result.minX, y: result.minY, width: max(0, lens.minX - result.minX), height: result.height),
                CGRect(x: lens.maxX, y: result.minY, width: max(0, result.maxX - lens.maxX), height: result.height)
            ]
            result = candidates.max { min($0.width, $0.height * aspect) < min($1.width, $1.height * aspect) } ?? safe
        }
        return result
    }
}

struct RoomLayout: Equatable {
    enum Style { case stack, rail, band, panel, full }
    let style: Style
    let divided: Bool
    let video: CGRect
    let controls: CGRect
    var clearance = PanelClearance()
    var header: CGRect? = nil
    var keyboardPad: CGRect? = nil
    var keyboardRegion: CGRect? = nil

    init(space: DisplaySpace, full: Bool, aspect: CGFloat, softwareKeys: Bool? = nil) {
        divided = space.division != nil
        let safe = space.safe
        let w = safe.width, h = safe.height
        if let softwareKeys {
            // SwiftUI removes the docked system keyboard from the safe window.
            // Keep a single active video surface, even while the keyboard animates.
            style = .full
            var region = space.division?.second ?? safe
            // Reclaim the home indicator inset only after the software keyboard
            // has been dismissed. Never extend through a keyboard or a hinge.
            let inset = space.edgeToEdge.maxY - safe.maxY
            if !softwareKeys && (1...48).contains(inset) && region.maxY == safe.maxY {
                region.size.height += max(0, inset - (full ? 2 : 11))
            }
            keyboardRegion = region
            let height = KeyboardShelf.height(width: region.width, available: region.height, software: softwareKeys)
            controls = CGRect(x: region.minX, y: region.maxY-height, width: region.width, height: height)
            if full && !softwareKeys { clearance = space.corners.keyboard(controls, in:space.edgeToEdge) }
            video = space.division?.first ?? CGRect(x: 0, y: 0, width: w, height: max(1, controls.minY))
            if space.division != nil, controls.minY - region.minY >= 144 {
                keyboardPad = CGRect(x: region.minX, y: region.minY,
                                     width: region.width, height: controls.minY - region.minY).padded(10)
            }
        } else if full {
            style = .full
            video = space.immersiveVideo(aspect: aspect)
            controls = (space.division?.second ?? safe).padded(6)
            clearance = space.corners.restore(controls, in:space.edgeToEdge)
        } else if let fold = space.division {
            video = fold.first.padded(10)
            controls = fold.second.padded(12)
            style = controls.height < 290 && controls.width > 472 ? .band : .panel
        } else if h < 450 && w > h || w > h * 1.73 {
            style = .rail
            let rail = min(170, max(144, w * 0.21))
            let padding: CGFloat = h > 380 ? 9 : 5
            controls = CGRect(x: w-rail-padding, y: padding, width: rail, height: max(1, h-2*padding))
            video = CGRect(x: padding, y: padding, width: max(1, controls.minX-2*padding), height: controls.height)
        } else if w >= 530 && h < w * 1.07 {
            style = .band
            let margin: CGFloat = w > 740 ? 16 : 10
            let bar: CGFloat = w > 700 ? 115 : 126
            controls = CGRect(x: margin, y: h-bar-6, width: max(1, w-2*margin), height: bar)
            video = CGRect(x: margin, y: 8, width: controls.width, height: max(1, controls.minY-18))
        } else {
            style = .stack
            let gap: CGFloat = h > 720 ? 13 : 7
            let margin: CGFloat = w > 550 ? 20 : 12
            let width = max(1, w-2*margin)
            let top = CGRect(x: margin, y: gap, width: width, height: 46)
            header = top
            let bar: CGFloat = min(247, max(150, h * 0.39))
            controls = CGRect(x: margin, y: h-bar-gap, width: width, height: bar)
            video = CGRect(x: margin, y: top.maxY+gap, width: width, height: max(1, controls.minY-top.maxY-2*gap))
        }
    }
}

extension CGRect {
    func padded(_ n: CGFloat) -> CGRect {
        insetBy(dx: min(n, width / 4), dy: min(n, height / 4))
    }
}
extension View {
    func inRegion(_ r: CGRect) -> some View {
        frame(width: max(0, r.width), height: max(0, r.height))
            .position(x: r.midX, y: r.midY)
    }
}
