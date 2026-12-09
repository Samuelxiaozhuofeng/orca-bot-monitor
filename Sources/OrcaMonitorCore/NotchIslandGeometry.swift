import Foundation
import CoreGraphics

/// 收起态「正在干活」左翼的一群虎鲸（纯函数，视图只照着画）：
/// 每个在忙机器人一只大虎鲸、名下工人紧跟其后画更小的，无主工人各算一只小的；
/// 最多画 4 组（各自名下工人最多画 2 只），可用宽度不够时自动少画，把余数并进末尾「+N」，整组后保留一个静止绿点。
public struct IslandBusyFlock: Equatable, Sendable {
    public enum Orca: Equatable, Sendable {
        case bot
        case worker
    }

    public struct Item: Equatable, Sendable {
        public var kind: Orca
        /// 是否紧跟在所属机器人后面的工人（间距更紧，一眼看出归属）。
        public var attached: Bool
        public init(kind: Orca, attached: Bool = false) {
            self.kind = kind; self.attached = attached
        }
    }

    public var items: [Item]
    /// 未画出来的余数；大于 0 时末尾显示「+N」。
    public var overflow: Int

    public init(items: [Item] = [], overflow: Int = 0) {
        self.items = items; self.overflow = overflow
    }

    public static let maxEntries = 4
    public static let maxWorkersPerBot = 2
    public static let botSize: CGFloat = 15
    public static let workerSize: CGFloat = 10
    public static let workerGap: CGFloat = 1.5
    public static let groupGap: CGFloat = 3.5
    public static let overflowGap: CGFloat = 3.5
    public static let dotGap: CGFloat = 6
    public static let dotSize: CGFloat = 6.5

    /// 末尾「+N」文字预留宽度（11pt semibold monospacedDigit）。
    public static func overflowTextWidth(_ n: Int) -> CGFloat {
        guard n > 0 else { return 0 }
        return ceil(7.5 + CGFloat(String(n).count) * 7.5)
    }

    /// 整组虎鲸 + 可选「+N」+ 末尾绿点的渲染宽度。
    public static func contentWidth(items: [Item], overflow: Int) -> CGFloat {
        guard !items.isEmpty || overflow > 0 else { return 0 }
        var w: CGFloat = 0
        for (i, item) in items.enumerated() {
            if i > 0 { w += item.attached ? workerGap : groupGap }
            w += item.kind == .bot ? botSize : workerSize
        }
        if overflow > 0 {
            if !items.isEmpty { w += overflowGap }
            w += overflowTextWidth(overflow)
        }
        w += dotGap + dotSize
        return w
    }

    public var contentWidth: CGFloat { Self.contentWidth(items: items, overflow: overflow) }

    /// 按忙列表与左翼可用内容宽度算出要画的虎鲸序列和「+N」。
    public static func build(_ busy: [NotchIsland.Busy], maxContentWidth: CGFloat? = nil) -> IslandBusyFlock {
        let total = busy.reduce(0) { $0 + ($1.isLooseWorker ? 1 : 1 + $1.workers.count) }
        guard total > 0 else { return IslandBusyFlock() }

        var items: [Item] = []
        for b in busy.prefix(maxEntries) {
            if b.isLooseWorker {
                items.append(Item(kind: .worker, attached: false))
            } else {
                items.append(Item(kind: .bot, attached: false))
                for _ in 0..<min(b.workers.count, maxWorkersPerBot) {
                    items.append(Item(kind: .worker, attached: true))
                }
            }
        }

        if let maxW = maxContentWidth {
            let initialW = contentWidth(items: items, overflow: total - items.count)
            if initialW > maxW {
                var candidate = items
                var best = items
                var bestW = initialW
                while candidate.count > 1 {
                    candidate.removeLast()
                    let w = contentWidth(items: candidate, overflow: total - candidate.count)
                    if w <= maxW {
                        best = candidate
                        bestW = w
                        break
                    }
                    if w < bestW {
                        best = candidate
                        bestW = w
                    }
                }
                items = best
            }
        }

        return IslandBusyFlock(items: items, overflow: total - items.count)
    }
}

/// 岛的尺寸与位置（纯几何，方便单测）。尺寸来自主人定稿原型（原型刘海 152pt 宽）：
/// 其余状态两翼宽度固定、对称贴刘海；收起态「正在干活」左翼随虎鲸只数紧凑增长、不得超出刘海左侧可用区域；外接屏用独立胶囊。
public enum IslandGeometry {
    public enum Screen: Equatable, Sendable {
        /// 有刘海的内建屏：刘海在屏幕上的位置（左下角原点，屏幕坐标），以及屏幕给刘海左侧留的可用宽度。
        case notch(CGRect, leftSpace: CGFloat)
        /// 没有刘海：主屏整块区域。
        case external(CGRect)
    }

    /// 收起态的尺寸与两翼分配（刘海屏左翼可能略宽于右翼，窗口按两翼严格对齐硬件刘海）。
    public struct Placement: Equatable, Sendable {
        public var size: CGSize
        public var leftWing: CGFloat
        public var rightWing: CGFloat
        public var flock: IslandBusyFlock
        public init(size: CGSize, leftWing: CGFloat = 0, rightWing: CGFloat = 0, flock: IslandBusyFlock = IslandBusyFlock()) {
            self.size = size; self.leftWing = leftWing; self.rightWing = rightWing; self.flock = flock
        }
    }

    public static let prototypeNotchWidth: CGFloat = 152
    public static let expandedWidth: CGFloat = 420
    public static let dropZoneWidth: CGFloat = 376
    public static let bannerHeight: CGFloat = 28
    public static let capsuleHeight: CGFloat = 26
    public static let capsuleTopGap: CGFloat = 3
    public static let wingPadding: CGFloat = 12
    public static let externalPadding: CGFloat = 11

    /// 原型里各状态收起时的整体宽度（刘海屏 / 外接屏）。
    static func prototypeWidth(_ mode: NotchIsland.Mode, multiBusy: Bool, external: Bool) -> CGFloat {
        switch mode {
        case .hidden: return 0
        case .busy: return external ? (multiBusy ? 136 : 128) : (multiBusy ? 262 : 254)
        case .decision: return external ? 320 : 408
        case .unread: return external ? 216 : 356
        case .justDone: return external ? 218 : 360   // 原型 344：四个字的机器人名放不下，加宽 16pt
        }
    }

    public static func wingsHeight(_ screen: Screen) -> CGFloat {
        if case .notch(let r, _) = screen { return max(24, r.height) }
        return capsuleHeight
    }

    /// 两翼中间留给刘海的空位（外接屏只留一点间隔）。
    public static func notchGap(_ screen: Screen) -> CGFloat {
        if case .notch(let r, _) = screen { return r.width + 4 }
        return 14
    }

    public static func collapsedLayout(_ mode: NotchIsland.Mode, busy: [NotchIsland.Busy] = [], screen: Screen) -> Placement {
        guard mode != .hidden else { return Placement(size: .zero) }
        let multi = busy.count > 1
        let h = wingsHeight(screen) + (mode == .decision ? bannerHeight : 0)
        switch screen {
        case .notch(let r, let leftSpace):
            let baseWing = (prototypeWidth(mode, multiBusy: multi, external: false) - prototypeNotchWidth) / 2
            guard mode == .busy else {
                return Placement(size: CGSize(width: r.width + baseWing * 2, height: h),
                                 leftWing: baseWing, rightWing: baseWing)
            }
            let maxLeft = max(0, floor(leftSpace))
            let maxContent = max(0, maxLeft - wingPadding - 2)
            let flock = IslandBusyFlock.build(busy, maxContentWidth: maxContent)
            let neededLeft = flock.contentWidth > 0 ? ceil(wingPadding + flock.contentWidth + 2) : baseWing
            let leftWing = min(maxLeft, max(baseWing, neededLeft))
            return Placement(size: CGSize(width: r.width + leftWing + baseWing, height: h),
                             leftWing: leftWing, rightWing: baseWing, flock: flock)
        case .external(let s):
            let baseW = prototypeWidth(mode, multiBusy: multi, external: true)
            guard mode == .busy else {
                return Placement(size: CGSize(width: baseW, height: h))
            }
            let maxCapsule = s.width > 0 ? min(expandedWidth, max(0, floor(s.width - 24))) : expandedWidth
            let rightBudget: CGFloat = multi ? 44 : 40
            let overhead = externalPadding * 2 + notchGap(screen) + rightBudget
            let flock = IslandBusyFlock.build(busy, maxContentWidth: max(0, maxCapsule - overhead))
            let neededW = flock.contentWidth > 0 ? ceil(flock.contentWidth + overhead) : baseW
            let w = min(maxCapsule, max(baseW, neededW))
            return Placement(size: CGSize(width: w, height: h), flock: flock)
        }
    }

    public static func collapsedSize(_ mode: NotchIsland.Mode, busy: [NotchIsland.Busy] = [], screen: Screen) -> CGSize {
        collapsedLayout(mode, busy: busy, screen: screen).size
    }

    /// 悬停展开后的宽度：420pt；以刘海（或屏幕）为中心，至少完整覆盖收起态的左右两翼（避免鼠标停在最外侧虎鲸上展开后脱出窗口）。
    public static func expandedWidth(_ mode: NotchIsland.Mode, busy: [NotchIsland.Busy] = [], screen: Screen) -> CGFloat {
        let c = collapsedLayout(mode, busy: busy, screen: screen)
        if case .notch(let r, _) = screen {
            return ceil(max(expandedWidth, r.width + max(c.leftWing, c.rightWing) * 2))
        }
        return max(expandedWidth, c.size.width)
    }

    /// 窗口位置：刘海屏顶边齐平、按左翼宽度严格对齐硬件刘海（对称或未传 leftWing 时以刘海为中心）；外接屏在顶部正中、离顶边 3pt。
    public static func frame(size: CGSize, leftWing: CGFloat? = nil, screen: Screen) -> CGRect {
        switch screen {
        case .notch(let r, _):
            let x = leftWing.map { (r.minX - $0).rounded() } ?? (r.midX - size.width / 2).rounded()
            return CGRect(x: x, y: r.maxY - size.height, width: size.width, height: size.height)
        case .external(let s):
            return CGRect(x: (s.midX - size.width / 2).rounded(), y: s.maxY - capsuleTopGap - size.height,
                          width: size.width, height: size.height)
        }
    }

    /// 刘海宽度为 0 时（没刘海）退成外接屏胶囊。
    public static func screen(frame: CGRect, safeTop: CGFloat, leftAreaWidth: CGFloat?, rightAreaWidth: CGFloat?) -> Screen {
        guard safeTop > 0, let l = leftAreaWidth, let r = rightAreaWidth else { return .external(frame) }
        let w = frame.width - l - r
        guard w > 0 else { return .external(frame) }
        return .notch(CGRect(x: frame.minX + l, y: frame.maxY - safeTop, width: w, height: safeTop), leftSpace: l)
    }
}
