import CoreGraphics

/// The eight grips of the selected region.
enum RegionGrip: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    var movesLeft: Bool { [.topLeft, .left, .bottomLeft].contains(self) }
    var movesRight: Bool { [.topRight, .right, .bottomRight].contains(self) }
    var movesTop: Bool { [.topLeft, .top, .topRight].contains(self) }
    var movesBottom: Bool { [.bottomLeft, .bottom, .bottomRight].contains(self) }

    func position(in r: CGRect) -> CGPoint {
        CGPoint(x: movesLeft ? r.minX : movesRight ? r.maxX : r.midX,
                y: movesTop ? r.minY : movesBottom ? r.maxY : r.midY)
    }

    /// Dragging past the opposite side flips the region instead of collapsing it.
    func resize(_ r: CGRect, to p: CGPoint) -> CGRect {
        let x0 = movesLeft ? p.x : r.minX, x1 = movesRight ? p.x : r.maxX
        let y0 = movesTop ? p.y : r.minY, y1 = movesBottom ? p.y : r.maxY
        return CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0))
    }
}

enum Geometry {
    /// What is left of `bounds` around `hole`, in pieces that do not overlap.
    static func around(_ hole: CGRect, in bounds: CGRect) -> [CGRect] {
        let h = hole.intersection(bounds)
        guard !h.isNull else { return [bounds] }
        return [
            CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: h.minY - bounds.minY),
            CGRect(x: bounds.minX, y: h.maxY, width: bounds.width, height: bounds.maxY - h.maxY),
            CGRect(x: bounds.minX, y: h.minY, width: h.minX - bounds.minX, height: h.height),
            CGRect(x: h.maxX, y: h.minY, width: bounds.maxX - h.maxX, height: h.height),
        ].filter { !$0.isEmpty }
    }

    static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// Moves `r` so that it stays inside `bounds`.
    static func confine(_ r: CGRect, to bounds: CGRect) -> CGRect {
        var r = r
        r.origin.x = max(bounds.minX, min(r.minX, bounds.maxX - r.width))
        r.origin.y = max(bounds.minY, min(r.minY, bounds.maxY - r.height))
        return r
    }

    /// Tools above the region and actions below it. When one side has no room both go to the
    /// other side, and when neither has, they go inside the region.
    static func placeBars(region: CGRect, area: CGRect, tools: CGSize, actions: CGSize,
                          gap: CGFloat = 12) -> (tools: CGRect, actions: CGRect) {
        let above = region.minY - area.minY, below = area.maxY - region.maxY
        let both = tools.height + actions.height + gap * 2
        var toolsY = region.minY - gap - tools.height
        var actionsY = region.maxY + gap
        if above < tools.height + gap {
            toolsY = below >= both ? region.maxY + gap : area.minY
            if below >= both { actionsY = toolsY + tools.height + gap }
        }
        if below < actions.height + gap {
            actionsY = above >= both ? region.minY - gap - actions.height : area.maxY - actions.height
            if above >= both { toolsY = actionsY - gap - tools.height }
        }
        func bar(_ size: CGSize, _ y: CGFloat) -> CGRect {
            confine(CGRect(x: (region.midX - size.width / 2).rounded(), y: y.rounded(),
                           width: size.width, height: size.height), to: area)
        }
        return (bar(tools, toolsY), bar(actions, actionsY))
    }
}
