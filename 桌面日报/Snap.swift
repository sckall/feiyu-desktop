// Snap.swift — 桌面图标自动吸附到壁纸分区
//
// 《易经》壁纸上的三个空面板（常用软件 / 重要文件 / 正在進行）现在是现成的分区，
// 这里让桌面上的图标、文件夹、应用替身「拖到分区附近就自动对齐吸附进去」。
//
// 工作方式：
//   1. 全局监听鼠标拖拽（这一步不需要任何权限）
//   2. 拖动开始时问一次访达：光标下是哪个桌面图标、它在哪、有多大
//   3. 拖动过程中用「图标左上角 = 光标 − 抓取偏移」推算图标的实时位置，
//      离哪个分区近就高亮哪个分区，并算出吸附后的落位格
//   4. 松手后请访达把图标移到落位，再把整个分区按网格重新整理一遍
//
// 权限：需要「自动化访达」。第一次触发时系统会弹窗，点一次「允许」即可，
//      记住的是本程序（DesktopDaily.app）。

import AppKit

// MARK: - 桌面图标

struct DesktopItem {
    var index: Int
    var pos: NSPoint      /// 图标左上角（访达的 desktop position），全局坐标
    var size: NSSize      /// 图标框尺寸（默认 64×64）

    /// 图标实际占据的矩形（屏幕坐标 y 向上，所以要从左上角往下展开）
    var frame: NSRect { NSRect(x: pos.x, y: pos.y - size.height, width: size.width, height: size.height) }
    var center: NSPoint { NSPoint(x: pos.x + size.width / 2, y: pos.y - size.height / 2) }
}

// MARK: - 和访达说话（AppleScript）
//
// 注意：macOS 26 上访达的 `position` 已经取不到桌面坐标了（返回 -1,-1），
// 真正可用的是 `desktop position`（图标左上角，屏幕坐标）和 `bounds`（图标框）。

enum FinderBridge {
    /// 没有「自动化访达」权限时的错误码
    static let notPermitted: Int32 = -1743

    /// 权限被撤销时发出的通知
    static let permissionLost = Notification.Name("DesktopDailySnapPermissionLost")

    /// 主动询问权限时不发「权限丢失」通知（否则会在开机时弹提示）
    static var quiet = false

    @discardableResult
    private static func run(_ source: String) -> (String, Int32) {
        guard let script = NSAppleScript(source: source) else { return ("", -1) }
        var errInfo: NSDictionary?
        let res = script.executeAndReturnError(&errInfo)
        if let e = errInfo {
            let code = Int32((e[NSAppleScript.errorNumber] as? Int) ?? -1)
            Log.write("[桌面日报] 访达自动化失败（\(code)）：\(e[NSAppleScript.errorMessage] as? String ?? "未知错误")")
            if code == notPermitted && !quiet {
                NotificationCenter.default.post(name: permissionLost, object: nil)
            }
            return ("", code)
        }
        return (res.stringValue ?? "", 0)
    }

    /// 列出桌面上的所有图标
    static func listItems() -> [DesktopItem] {
        let src = """
        on run
          tell application "Finder"
            set out to ""
            set n to count of items of desktop
            repeat with i from 1 to n
              try
                set dp to (desktop position of item i of desktop) as list
                set b to (bounds of item i of desktop) as list
                if (count of dp) is 2 and (count of b) is 4 then
                  set out to out & i & "," & ((item 1 of dp) as text) & "," & ((item 2 of dp) as text) & "," & ((item 3 of b) - (item 1 of b)) & "," & ((item 4 of b) - (item 2 of b)) & linefeed
                end if
              end try
            end repeat
            return out
          end tell
        end run
        """
        let (text, code) = run(src)
        guard code == 0 else { return [] }
        var items: [DesktopItem] = []
        for line in text.split(separator: "\n") {
            let p = line.split(separator: ",").compactMap { Double($0) }
            guard p.count == 5 else { continue }
            items.append(DesktopItem(index: Int(p[0]),
                                     pos: NSPoint(x: p[1], y: p[2]),
                                     size: NSSize(width: p[3], height: p[4])))
        }
        return items
    }

    /// 命中测试：光标落在哪个桌面图标上
    static func item(at point: NSPoint) -> DesktopItem? {
        for it in listItems() {
            if it.frame.insetBy(dx: -6, dy: -6).contains(point) { return it }
        }
        return nil
    }

    /// 移动若干图标
    @discardableResult
    static func move(_ moves: [(index: Int, to: NSPoint)]) -> Bool {
        guard !moves.isEmpty else { return true }
        let body = moves.map {
            "set desktop position of item \($0.index) of desktop to {\(Int($0.to.x)), \(Int($0.to.y))}"
        }.joined(separator: "\n")
        let src = """
        on run
          tell application "Finder"
            \(body)
          end tell
          return "ok"
        end run
        """
        let (_, code) = run(src)
        return code == 0
    }

    /// 测试自动化权限：会触发系统的授权弹窗
    static func requestPermission() -> Bool {
        quiet = true
        defer { quiet = false }
        let src = """
        on run
          tell application "Finder" to return (count of items of desktop) as text
        end run
        """
        let (_, code) = run(src)
        return code == 0
    }
}

// MARK: - 吸附提示遮罩

/// 画在桌面上的提示：分区高亮 + 将要落位的格位
final class SnapCanvas: NSView {
    var zoneRect: NSRect? { didSet { needsDisplay = true } }
    var slotRect: NSRect? { didSet { needsDisplay = true } }
    var zoneTitle: String = "" { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        guard let z = zoneRect else { return }
        let seal = NSColor(srgbRed: 0.616, green: 0.306, blue: 0.259, alpha: 1)

        // 分区本身：淡淡一层朱砂
        seal.withAlphaComponent(0.07).setFill()
        NSBezierPath(roundedRect: z, xRadius: 14, yRadius: 14).fill()
        seal.withAlphaComponent(0.85).setStroke()
        let p = NSBezierPath(roundedRect: z, xRadius: 14, yRadius: 14)
        p.lineWidth = 2
        p.stroke()

        // 将要落位的格位：更实一点
        if let s = slotRect {
            seal.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: s, xRadius: 8, yRadius: 8).fill()
            seal.withAlphaComponent(0.95).setStroke()
            let p2 = NSBezierPath(roundedRect: s, xRadius: 8, yRadius: 8)
            p2.lineWidth = 1.6
            p2.setLineDash([5, 3], count: 2, phase: 0)
            p2.stroke()
        }

        // 分区名字
        let f = NSFont(name: "Songti SC", size: 13) ?? .systemFont(ofSize: 13)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: f,
            .foregroundColor: seal.withAlphaComponent(0.9)
        ]
        let text = "吸附到「\(zoneTitle)」"
        let size = (text as NSString).size(withAttributes: attrs)
        let tx = z.midX - size.width / 2
        let ty = z.maxY - size.height - 6
        (text as NSString).draw(at: NSPoint(x: tx, y: ty), withAttributes: attrs)
    }
}

final class SnapOverlay: NSWindow {
    let canvas = SnapCanvas()

    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        contentView = canvas
    }
}

// MARK: - 吸附管理器

final class SnapManager: NSObject {
    static let shared = SnapManager()

    /// 离分区边缘多近算「靠近」
    static let snapMargin: CGFloat = 56
    /// 分区内部的留白
    static let pad: CGFloat = 16
    /// 图标格位
    static let cellW: CGFloat = 104
    static let cellH: CGFloat = 108

    struct Zone {
        let title: String
        let rect: NSRect
        let screenFrame: NSRect
    }

    private(set) var enabled = false

    /// 自检用：分区在屏幕上的位置
    var debugZones: [Zone] { zones }
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var overlay: SnapOverlay?

    private var zones: [Zone] = []
    private var dragItem: DesktopItem?
    private var grabOffset: NSPoint = .zero
    private var itemCountBefore: Int?
    private var pendingZone: Int?
    private var pendingSlot: NSPoint = .zero

    // MARK: 开关

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on {
            refreshZones()
            installMonitors()
        } else {
            removeMonitors()
            hideGuide()
        }
    }

    func isPermissionGranted() -> Bool {
        FinderBridge.requestPermission()
    }

    /// 分区在屏幕上的位置（壁纸铺放规则换算出来的）
    func refreshZones() {
        var list: [Zone] = []
        for screen in NSScreen.screens {
            let rects = Zones.screenRects(on: screen.frame)
            for (i, r) in rects.enumerated() {
                let title = i < Zones.panels.count ? Zones.panels[i].title : ""
                list.append(Zone(title: title, rect: r, screenFrame: screen.frame))
            }
        }
        zones = list
    }

    // MARK: 鼠标事件

    private func installMonitors() {
        guard globalMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] ev in
            self?.handle(ev)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] ev in
            self?.handle(ev)
            return ev
        }
    }

    private func removeMonitors() {
        if let m = globalMonitor { NSEvent.removeMonitor(m) }
        if let m = localMonitor { NSEvent.removeMonitor(m) }
        globalMonitor = nil
        localMonitor = nil
    }

    private func handle(_ ev: NSEvent) {
        guard enabled else { return }
        let loc = NSEvent.mouseLocation
        switch ev.type {
        case .leftMouseDown:
            dragItem = nil
            itemCountBefore = nil
            pendingZone = nil
            hideGuide()
        case .leftMouseDragged:
            updateDrag(at: loc)
        case .leftMouseUp:
            finishDrag(at: loc)
        default:
            break
        }
    }

    // MARK: 拖拽过程

    private func updateDrag(at loc: NSPoint) {
        if itemCountBefore == nil {
            itemCountBefore = FinderBridge.listItems().count
        }
        if dragItem == nil, let it = FinderBridge.item(at: loc) {
            dragItem = it
            grabOffset = NSPoint(x: loc.x - it.pos.x, y: loc.y - it.pos.y)
        }

        // 两种拖法：
        //   拖桌面上的图标 → 跟着图标走
        //   从别的窗口拖文件下来 → 跟着光标走（落地后才产生新图标）
        let live: NSPoint
        let probe: NSPoint
        let iconSize: NSSize
        if let it = dragItem {
            live = NSPoint(x: loc.x - grabOffset.x, y: loc.y - grabOffset.y)
            iconSize = it.size
            probe = NSPoint(x: live.x + iconSize.width / 2,
                            y: live.y - iconSize.height / 2)
        } else {
            live = loc
            iconSize = NSSize(width: 64, height: 64)
            probe = loc
        }

        // 找命中分区：探针落在分区（含 56pt 余量）里
        var hit: Int?
        for (i, z) in zones.enumerated() {
            let grown = z.rect.insetBy(dx: -SnapManager.snapMargin, dy: -SnapManager.snapMargin)
            if grown.contains(probe) { hit = i; break }
        }
        pendingZone = hit
        guard let hi = hit, hi < zones.count else { hideGuide(); return }

        let zone = zones[hi].rect
        let slot = SnapManager.slot(in: zone, live: live, size: iconSize)
        pendingSlot = slot
        let slotRect = NSRect(x: slot.x, y: slot.y - iconSize.height,
                              width: iconSize.width, height: iconSize.height)
        showGuide(zone: zone, slot: slotRect, title: zones[hi].title, screen: zones[hi].screenFrame)
    }

    /// 分区里按网格找出离当前位置最近的那个格位
    static func slot(in zone: NSRect, live: NSPoint, size: NSSize) -> NSPoint {
        let inner = zone.insetBy(dx: -pad, dy: -pad)
        let cols = max(1, Int(inner.width / cellW))
        var col = Int(((live.x - inner.minX) / cellW).rounded(.down))
        var row = Int(((inner.maxY - live.y - size.height) / cellH).rounded(.down))
        col = min(max(col, 0), cols - 1)
        row = max(row, 0)
        return NSPoint(x: inner.minX + CGFloat(col) * cellW,
                       y: inner.maxY - CGFloat(row) * cellH - size.height)
    }

    // MARK: 松手

    private func finishDrag(at loc: NSPoint) {
        let dragged = dragItem
        let zoneIdx = pendingZone
        let slot = pendingSlot
        let before = itemCountBefore

        dragItem = nil
        itemCountBefore = nil
        pendingZone = nil
        hideGuide()

        guard enabled else { return }

        // 情况一：拖的是已有的桌面图标
        if let it = dragged, let zi = zoneIdx, zi < zones.count {
            // 等访达把这次放手处理完，再把它挪到格位上
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
                FinderBridge.move([(it.index, slot)])
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    self?.tidyZone(index: zi)
                }
            }
            return
        }

        // 情况二：从别的窗口拖文件到桌面（落地后是新图标）
        guard let before, let zi = zoneIdx, zi < zones.count else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            let now = FinderBridge.listItems()
            guard now.count > before else { return }
            let fresh = now.filter { $0.index > 0 }.sorted { $0.index > $1.index }
            guard let newItem = fresh.first else { return }
            let target = SnapManager.slot(in: self?.zones[zi].rect ?? .zero,
                                          live: newItem.pos, size: newItem.size)
            FinderBridge.move([(newItem.index, target)])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.tidyZone(index: zi)
            }
        }
    }

    // MARK: 整理分区

    /// 把某个分区里的图标按网格重新排一遍
    func tidyZone(index: Int) {
        guard index < zones.count else { return }
        let zone = zones[index].rect
        let items = FinderBridge.listItems()
        guard !items.isEmpty else { return }

        let inside = items.filter { zone.insetBy(dx: -10, dy: -10).contains($0.frame) }
        guard inside.count > 1 else { return }

        // 读图顺序：先上后下、先左后右
        let sorted = inside.sorted {
            if abs($0.pos.y - $1.pos.y) > 4 { return $0.pos.y > $1.pos.y }
            return $0.pos.x < $1.pos.x
        }

        let maxW = sorted.map { $0.size.width }.max() ?? 64
        let maxH = sorted.map { $0.size.height }.max() ?? 64
        let cellW = max(SnapManager.cellW, maxW + 24)
        let cellH = max(SnapManager.cellH, maxH + 46)
        let inner = zone.insetBy(dx: -SnapManager.pad, dy: -SnapManager.pad)
        let cols = max(1, Int((inner.width + 24) / cellW))

        var moves: [(index: Int, to: NSPoint)] = []
        for (i, it) in sorted.enumerated() {
            let col = i % cols
            let row = i / cols
            let x = inner.minX + CGFloat(col) * cellW
            let y = inner.maxY - CGFloat(row) * cellH
            moves.append((it.index, NSPoint(x: x, y: y)))
        }
        FinderBridge.move(moves)
    }

    /// 自检用：在某个分区上显示三秒吸附提示
    func demoGuide(zoneIndex: Int, seconds: Double = 3) {
        refreshZones()
        guard zoneIndex < zones.count else { return }
        let z = zones[zoneIndex]
        let slot = NSRect(x: z.rect.minX + 20, y: z.rect.maxY - 90, width: 64, height: 64)
        showGuide(zone: z.rect, slot: slot, title: z.title, screen: z.screenFrame)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.hideGuide()
        }
    }

    /// 三个分区一起整理
    func tidyAllZones() {
        refreshZones()
        for i in zones.indices { tidyZone(index: i) }
    }

    // MARK: 提示遮罩

    private func showGuide(zone: NSRect, slot: NSRect, title: String, screen: NSRect) {
        if overlay == nil || overlay!.frame != screen {
            overlay?.orderOut(nil)
            let w = SnapOverlay(frame: screen)
            w.setFrame(screen, display: true)
            w.orderFrontRegardless()
            overlay = w
        }
        let o = overlay!
        o.canvas.zoneRect = zone
        o.canvas.slotRect = slot
        o.canvas.zoneTitle = title
        o.setFrame(screen, display: true)
        o.orderFrontRegardless()
        o.canvas.needsDisplay = true
    }

    private func hideGuide() {
        overlay?.canvas.zoneRect = nil
        overlay?.canvas.slotRect = nil
        overlay?.orderOut(nil)
    }
}
