import CoreGraphics
import SwiftUI
import AppKit

/// 虎鲸剪影（菜单栏图标、面板抬头、应用图标共用一份）。设计坐标 100×100，y 向下。
enum OrcaShape {
    /// 身体轮廓。
    static func body(in rect: CGRect) -> CGPath {
        let p = CGMutablePath()
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x / 100 * rect.width, y: rect.minY + y / 100 * rect.height)
        }
        func c(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat), _ to: (CGFloat, CGFloat)) {
            p.addCurve(to: pt(to.0, to.1), control1: pt(a.0, a.1), control2: pt(b.0, b.1))
        }
        p.move(to: pt(95, 62))                      // 嘴尖
        c((96, 53), (88, 42), (74, 37))             // 圆额头
        c((70, 35.5), (66, 34.5), (62, 34))         // 到背鳍前
        c((61, 24), (57, 14), (50, 7))              // 背鳍前缘
        c((51, 18), (49, 28), (44, 35))             // 背鳍后缘
        c((33, 38), (24, 47), (17, 56))             // 后背滑向尾柄
        c((12, 56), (6, 53), (1, 47))               // 上尾叶
        c((3, 54), (6, 60), (9, 63))                // 尾叉
        c((8, 70), (8, 78), (9, 85))                // 下尾叶
        c((13, 77), (17, 71), (22, 66))             // 回到尾柄下缘
        c((33, 69.5), (46, 70), (57, 68.5))         // 肚子
        c((57, 75), (55, 81), (50, 85))             // 胸鳍前缘
        c((58, 85), (66, 78), (68, 68))             // 胸鳍后缘
        c((78, 69), (88, 67), (93, 64))             // 下巴
        c((94.5, 63.3), (95, 62.6), (95, 62))
        p.closeSubpath()
        return p
    }

    /// 眼斑（从身体上挖掉）。
    static func eyePatch(in rect: CGRect) -> CGPath {
        let w = rect.width / 100, h = rect.height / 100
        let e = CGRect(x: -6.5 * w, y: -2.6 * h, width: 13 * w, height: 5.6 * h)
        var t = CGAffineTransform(translationX: rect.minX + 80 * w, y: rect.minY + 51.5 * h).rotated(by: 0.3)
        return CGPath(ellipseIn: e, transform: &t)
    }
}

/// 面板抬头的应用徽标：深青色圆角方块 + 白色虎鲸。
struct AppBadge: View {
    var size: CGFloat = 44

    var body: some View {
        Canvas { ctx, sz in
            let rect = CGRect(origin: .zero, size: sz)
            OrcaArt.drawBadge(in: ctx, rect: rect)
        }
        .frame(width: size, height: size)
        .shadow(color: Color.black.opacity(0.18), radius: 3, y: 1.5)
        .accessibilityHidden(true)
    }
}

enum OrcaArt {
    static let badgeTop = CGColor(red: 0.18, green: 0.40, blue: 0.46, alpha: 1)
    static let badgeBottom = CGColor(red: 0.08, green: 0.22, blue: 0.28, alpha: 1)

    /// 虎鲸在方块里的位置：四周留白，整体略偏下一点让视觉居中。
    static func orcaBox(in rect: CGRect) -> CGRect {
        let side = rect.width * 0.66
        return CGRect(x: rect.midX - side * 0.49, y: rect.midY - side * 0.47, width: side, height: side)
    }

    static func drawBadge(in ctx: GraphicsContext, rect: CGRect) {
        let shape = Path(roundedRect: rect, cornerRadius: rect.width * 0.25, style: .continuous)
        ctx.fill(shape, with: .linearGradient(
            Gradient(colors: [Color(cgColor: badgeTop), Color(cgColor: badgeBottom)]),
            startPoint: CGPoint(x: rect.midX, y: rect.minY), endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
        ctx.stroke(shape.strokedInset(0.5), with: .color(.white.opacity(0.14)), lineWidth: 1)
        let box = orcaBox(in: rect)
        var orca = Path(OrcaShape.body(in: box))
        orca.addPath(Path(OrcaShape.eyePatch(in: box)))
        ctx.fill(orca, with: .color(.white), style: FillStyle(eoFill: true))
    }

    /// 应用图标（1024 画布，图形占 824，按系统图标的留白习惯）。供打包脚本导出。
    static func appIconPNG(side: Int = 1024) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { return nil }
        let s = CGFloat(side)
        ctx.translateBy(x: 0, y: s); ctx.scaleBy(x: 1, y: -1)
        let rect = CGRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
        let shape = CGPath(roundedRect: rect, cornerWidth: rect.width * 0.225, cornerHeight: rect.width * 0.225, transform: nil)
        ctx.saveGState()
        ctx.addPath(shape); ctx.clip()
        let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [badgeTop, badgeBottom] as CFArray,
                              locations: [0, 1])!
        ctx.drawLinearGradient(grad, start: CGPoint(x: rect.midX, y: rect.minY),
                               end: CGPoint(x: rect.midX, y: rect.maxY), options: [])
        ctx.restoreGState()
        let box = orcaBox(in: rect)
        ctx.addPath(OrcaShape.body(in: box)); ctx.addPath(OrcaShape.eyePatch(in: box))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fillPath(using: .evenOdd)
        return rep.representation(using: .png, properties: [:])
    }
}

private extension Path {
    func strokedInset(_ d: CGFloat) -> Path {
        let r = boundingRect.insetBy(dx: d, dy: d)
        return Path(roundedRect: r, cornerRadius: r.width * 0.25, style: .continuous)
    }
}

/// 菜单栏上的虎鲸小图标。没有圆点时是模板图（随菜单栏深浅自动反色）；带状态圆点时自己按当前深浅取色。
enum MenuBarIcon {
    @MainActor private static var cache: [String: NSImage] = [:]

    @MainActor static func image(dot: NSColor?, key: String) -> NSImage {
        if let hit = cache[key] { return hit }
        let img = NSImage(size: NSSize(width: 22, height: 18), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let box = CGRect(x: 0, y: -1.5, width: 20.5, height: 20.5)
            ctx.addPath(OrcaShape.body(in: box)); ctx.addPath(OrcaShape.eyePatch(in: box))
            ctx.setFillColor(NSColor.labelColor.cgColor)
            ctx.fillPath(using: .evenOdd)
            if let dot {
                let c = CGPoint(x: 18.4, y: 3.8)
                ctx.setBlendMode(.clear)
                ctx.fillEllipse(in: CGRect(x: c.x - 4.3, y: c.y - 4.3, width: 8.6, height: 8.6))
                ctx.setBlendMode(.normal)
                ctx.setFillColor(dot.cgColor)
                ctx.fillEllipse(in: CGRect(x: c.x - 3.1, y: c.y - 3.1, width: 6.2, height: 6.2))
            }
            return true
        }
        img.isTemplate = dot == nil
        cache[key] = img
        return img
    }
}
