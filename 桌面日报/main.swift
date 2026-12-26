// DesktopDaily — 把「日报栏」画进你的桌面壁纸
//
// 思路：读 daily.md（由 AI 维护、你可随时改）→ 在你当前壁纸照片上合成一块日报卡片
//      → 输出整屏 PNG → 写入 macOS 壁纸存储（覆盖所有桌面空间）。
// 纯 AppKit + Foundation，无第三方依赖，不做任何 3D 渲染，常驻内存几 MB。

import AppKit
import Foundation

// MARK: - 数据模型

struct Todo {
    var time: String = ""
    var text: String = ""
    var done: Bool = false
    /// 它在 daily.md 里的行号（0 起）。勾选后要精确改回那一行，
    /// 没有行号就只能靠文本匹配，遇到重名待办就会勾错。
    var line: Int = -1
}

struct NewsItem {
    var title: String = ""
    var detail: String = ""
    var source: URL?

    var destination: URL? {
        if let source { return source }
        var search = URLComponents(string: "https://www.bing.com/search")
        search?.queryItems = [URLQueryItem(name: "q", value: [title, detail].filter { !$0.isEmpty }.joined(separator: " "))]
        return search?.url
    }

    init(_ value: String) {
        var label = value
        if value.hasPrefix("["), value.hasSuffix(")"), let sep = value.range(of: "](", options: .backwards) {
            label = String(value[value.index(after: value.startIndex)..<sep.lowerBound])
            let target = String(value[sep.upperBound..<value.index(before: value.endIndex)])
            if let url = URL(string: target), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
               url.host?.isEmpty == false, url.user == nil, url.password == nil {
                source = url
            }
        }
        title = label
        for separator in ["｜", "|", "—", "－"] {
            if let r = label.range(of: separator) {
                title = String(label[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                detail = String(label[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                break
            }
        }
    }
}

struct Daily {
    var date: String = ""
    var weather: String = ""
    var todos: [Todo] = []
    var news: [NewsItem] = []
    var quote: String = ""

    var pending: Int { todos.filter { !$0.done }.count }

    /// 解析 daily.md
    static func parse(_ md: String) -> Daily {
        var d = Daily()
        enum Section { case none, todo, news, quote }
        var section = Section.none

        for (lineIdx, raw) in md.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("## ") {
                let t = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if t.contains("待办") || t.lowercased().contains("todo") { section = .todo }
                else if t.contains("新闻") || t.lowercased().contains("news") { section = .news }
                else if t.contains("一句话") || t.lowercased().contains("quote") { section = .quote }
                else { section = .none }
                continue
            }

            if trimmed.hasPrefix("# ") {
                let t = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                // "2026-12-23 周三 · 天气 晴 12°"
                let pieces = t.split(separator: "·", maxSplits: 1).map(String.init)
                d.date = pieces.first?.trimmingCharacters(in: .whitespaces) ?? t
                if pieces.count > 1 {
                    let rest = pieces[1].trimmingCharacters(in: .whitespaces)
                    if rest.hasPrefix("天气") {
                        d.weather = String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    } else if d.weather.isEmpty {
                        d.weather = rest
                    }
                }
                continue
            }

            guard trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") else {
                if section == .quote && !trimmed.isEmpty { d.quote = trimmed }
                continue
            }
            let item = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            guard !item.isEmpty else { continue }

            switch section {
            case .todo:
                var t = item
                var done = false
                if t.hasPrefix("[ ] ") { t = String(t.dropFirst(4)) }
                else if t.hasPrefix("[x] ") || t.hasPrefix("[X] ") {
                    t = String(t.dropFirst(4)); done = true
                }
                var time = ""
                // "09:30 交周报"
                if t.range(of: "^\\d{1,2}:\\d{2}", options: .regularExpression) != nil {
                    let parts = t.split(separator: " ", maxSplits: 1).map(String.init)
                    time = parts[0]
                    t = parts.count > 1 ? parts[1] : ""
                }
                d.todos.append(Todo(time: time, text: t, done: done, line: lineIdx))
            case .news:
                d.news.append(NewsItem(item))
            case .quote:
                d.quote = item
            case .none:
                break
            }
        }
        return d
    }
}

// MARK: - 渲染

enum Theme {
    static let cardWidth: CGFloat = 520
    static let cardPadding: CGFloat = 28
    static let radius: CGFloat = 22
    static let accent = NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.35, alpha: 1)
    static let cardFill = NSColor.black.withAlphaComponent(0.58)
    static let cardBorder = NSColor.white.withAlphaComponent(0.16)
    static let dim = NSColor.white.withAlphaComponent(0.55)
    static let faint = NSColor.white.withAlphaComponent(0.38)
}

/// 去掉标题前面的来源标记，例如 "[IT之家] xxx"
func cleanTitle(_ s: String) -> String {
    var t = s.trimmingCharacters(in: .whitespaces)
    while t.hasPrefix("["), let r = t.firstIndex(of: "]") {
        t = String(t[t.index(after: r)...]).trimmingCharacters(in: .whitespaces)
    }
    return t
}

func truncate(_ s: String, _ n: Int) -> String {
    s.count <= n ? s : String(s.prefix(n - 1)) + "…"
}

enum Draw {
    static func text(_ s: String, font: NSFont, color: NSColor, in rect: NSRect,
                     align: NSTextAlignment = .left, lineSpacing: CGFloat = 4) -> CGFloat {
        let para = NSMutableParagraphStyle()
        para.alignment = align
        para.lineSpacing = lineSpacing
        para.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: para]
        let attr = NSAttributedString(string: s, attributes: attrs)
        let bound = attr.boundingRect(with: NSSize(width: rect.width, height: .greatestFiniteMagnitude),
                                      options: [.usesLineFragmentOrigin, .usesFontLeading])
        let height = min(ceil(bound.height), rect.height)
        attr.draw(with: NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: height),
                  options: [.usesLineFragmentOrigin, .usesFontLeading])
        return height
    }

    static func measure(_ s: String, font: NSFont, width: CGFloat, lineSpacing: CGFloat = 4) -> CGFloat {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = lineSpacing
        para.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: para]
        let bound = NSAttributedString(string: s, attributes: attrs)
            .boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                          options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(bound.height)
    }

    /// 单行文本的实际宽度（用于排版时精确推进光标）
    static func width(_ s: String, font: NSFont) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        return ceil(NSAttributedString(string: s, attributes: attrs).size().width)
    }

    /// 把 base 图片按 aspect-fill 铺满 size
    /// vignette = true 时叠一层暗角（只给早期深色卡片用；宣纸风必须关掉，
    /// 否则壁纸右侧会被压暗一截）
    static func drawBase(_ base: NSImage?, size: NSSize, in ctx: NSGraphicsContext, vignette: Bool = true) {
        ctx.saveGraphicsState()
        let rect = NSRect(origin: .zero, size: size)
        if vignette {
            NSColor(calibratedWhite: 0.06, alpha: 1).setFill()
            rect.fill()
        }

        if let base, let cg = base.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let bw = CGFloat(cg.width), bh = CGFloat(cg.height)
            let scale = max(size.width / bw, size.height / bh)
            let w = bw * scale, h = bh * scale
            let img = NSImage(cgImage: cg, size: NSSize(width: bw, height: bh))
            img.draw(in: NSRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
        }

        if vignette {
            // 轻微暗角 + 右侧压暗，突出卡片
            let grad = NSGradient(colors: [
                NSColor.black.withAlphaComponent(0.0),
                NSColor.black.withAlphaComponent(0.42)
            ])!
            grad.draw(in: NSRect(x: size.width * 0.45, y: 0, width: size.width * 0.55, height: size.height),
                      angle: 0)
        }
        ctx.restoreGraphicsState()
    }
}

enum Style {
    /// 从 config.json 读 "style"，默认 paper
    static var current: String {
        if let d = try? Data(contentsOf: Paths.config),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let v = obj["style"] as? String { return v }
        return "paper"
    }
}

enum Placement: String {
    case rightBottom = "right-bottom"
    case rightCenter = "right-center"
    case rightTop    = "right-top"
    case leftBottom  = "left-bottom"
    case leftCenter  = "left-center"
    case leftTop     = "left-top"

    static var current: Placement {
        if let d = try? Data(contentsOf: Paths.config),
           let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let raw = obj["position"] as? String,
           let p = Placement(rawValue: raw) { return p }
        return .rightBottom
    }
}

enum Renderer {
    /// 返回绘制好日报卡片的整屏图片
    static func render(_ daily: Daily, base: NSImage?, size: NSSize, scale: CGFloat) -> NSImage {
        // "paper" = 与《易经》壁纸同一套视觉语言；"dark" = 早期深色卡片
        if Style.current == "paper" {
            return PaperRenderer.render(daily, base: base, size: size)
        }
        let canvas = NSImage(size: size)
        canvas.lockFocus()
        guard let ctx = NSGraphicsContext.current else { canvas.unlockFocus(); return canvas }
        Draw.drawBase(base, size: size, in: ctx)

        let inner = Theme.cardWidth - Theme.cardPadding * 2
        let margin: CGFloat = 48
        let L = layoutCard(daily, inner: inner, maxHeight: size.height - margin * 2)

        let cardRect: NSRect
        switch Placement.current {
        case .rightBottom:
            cardRect = NSRect(x: size.width - Theme.cardWidth - margin, y: margin,
                              width: Theme.cardWidth, height: L.height)
        case .rightCenter:
            cardRect = NSRect(x: size.width - Theme.cardWidth - margin,
                              y: (size.height - L.height) / 2,
                              width: Theme.cardWidth, height: L.height)
        case .rightTop:
            cardRect = NSRect(x: size.width - Theme.cardWidth - margin,
                              y: size.height - L.height - margin,
                              width: Theme.cardWidth, height: L.height)
        case .leftBottom:
            cardRect = NSRect(x: margin, y: margin,
                              width: Theme.cardWidth, height: L.height)
        case .leftCenter:
            cardRect = NSRect(x: margin, y: (size.height - L.height) / 2,
                              width: Theme.cardWidth, height: L.height)
        case .leftTop:
            cardRect = NSRect(x: margin, y: size.height - L.height - margin,
                              width: Theme.cardWidth, height: L.height)
        }

        // 卡片背景
        let path = NSBezierPath(roundedRect: cardRect, xRadius: Theme.radius, yRadius: Theme.radius)
        Theme.cardFill.setFill()
        path.fill()
        Theme.cardBorder.setStroke()
        path.lineWidth = 1
        path.stroke()

        // 左侧强调条
        let bar = NSBezierPath(roundedRect: NSRect(x: cardRect.minX, y: cardRect.minY + 18,
                                                   width: 4, height: cardRect.height - 36),
                               xRadius: 2, yRadius: 2)
        Theme.accent.setFill()
        bar.fill()

        drawContent(daily, layout: L, cardRect: cardRect, inner: inner)
        canvas.unlockFocus()
        return canvas
    }

    struct Layout {
        var date: CGFloat = 0
        var weather: CGFloat = 0
        var todoHeader: CGFloat = 0
        var todos: [(Todo, CGFloat)] = []
        var newsHeader: CGFloat = 0
        var news: [(NewsItem, CGFloat)] = []
        var quote: CGFloat = 0
        var quoteGap: CGFloat = 0
        var height: CGFloat = 0
    }

    static func layoutCard(_ d: Daily, inner: CGFloat, maxHeight: CGFloat = .greatestFiniteMagnitude) -> Layout {
        var L = Layout()
        let dateFont = NSFont.systemFont(ofSize: 30, weight: .bold)
        let weatherFont = NSFont.systemFont(ofSize: 15, weight: .medium)
        let headFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let todoFont = NSFont.systemFont(ofSize: 19)
        let newsFont = NSFont.systemFont(ofSize: 14)
        let quoteFont = NSFont.systemFont(ofSize: 15)

        L.date = Draw.measure(d.date, font: dateFont, width: inner)
        L.weather = d.weather.isEmpty ? 0 : Draw.measure(d.weather, font: weatherFont, width: inner)

        var h: CGFloat = Theme.cardPadding + L.date
        if L.weather > 0 { h += 6 + L.weather }
        h += 26

        if !d.todos.isEmpty {
            L.todoHeader = Draw.measure("待办", font: headFont, width: inner)
            h += L.todoHeader + 12
            for t in d.todos {
                let s = t.time.isEmpty ? t.text : "\(t.time)  \(t.text)"
                let hh = Draw.measure(s, font: todoFont, width: inner)
                L.todos.append((t, hh))
                h += hh + 10
            }
            h += 14
        }

        if !d.news.isEmpty {
            L.newsHeader = Draw.measure("今日新闻", font: headFont, width: inner)
            h += L.newsHeader + 12
            // 逐条加入，装不下就从末尾裁掉，保证卡片永远不超出屏幕
            for n in d.news.prefix(6) {
                let s = n.detail.isEmpty ? truncate(cleanTitle(n.title), 30) : "\(truncate(cleanTitle(n.title), 16))  \(truncate(n.detail, 26))"
                let hh = Draw.measure(s, font: newsFont, width: inner)
                if h + hh + 12 + Theme.cardPadding > maxHeight && !L.news.isEmpty { break }
                L.news.append((n, hh))
                h += hh + 12
            }
        }

        if !d.quote.isEmpty {
            L.quoteGap = 6
            L.quote = Draw.measure(d.quote, font: quoteFont, width: inner)
            h += L.quoteGap + L.quote
        }
        h += Theme.cardPadding
        L.height = h
        return L
    }

    static func drawContent(_ d: Daily, layout L: Layout, cardRect: NSRect, inner: CGFloat) {
        let dateFont = NSFont.systemFont(ofSize: 30, weight: .bold)
        let weatherFont = NSFont.systemFont(ofSize: 15, weight: .medium)
        let headFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let todoFont = NSFont.systemFont(ofSize: 19)
        let timeFont = NSFont.systemFont(ofSize: 15, weight: .semibold)
        let newsFont = NSFont.systemFont(ofSize: 14)
        let quoteFont = NSFont.systemFont(ofSize: 15)

        let x = cardRect.minX + Theme.cardPadding
        let w = inner
        var y = cardRect.maxY - Theme.cardPadding

        // 日期
        y -= L.date
        _ = Draw.text(d.date, font: dateFont, color: .white, in: NSRect(x: x, y: y, width: w, height: L.date))
        // 天气
        if L.weather > 0 {
            y -= 6 + L.weather
            _ = Draw.text(d.weather, font: weatherFont, color: Theme.dim,
                           in: NSRect(x: x, y: y, width: w, height: L.weather))
        }
        y -= 26

        // 待办
        if !d.todos.isEmpty {
            y -= L.todoHeader
            _ = Draw.text("待办", font: headFont, color: Theme.accent,
                           in: NSRect(x: x, y: y, width: w, height: L.todoHeader))
            y -= 12
            for (t, hh) in L.todos {
                let color = t.done ? Theme.faint : .white
                let markW: CGFloat = 26
                _ = Draw.text(t.done ? "☑" : "☐", font: todoFont,
                              color: t.done ? Theme.faint : Theme.accent,
                              in: NSRect(x: x, y: y, width: markW, height: hh))
                var textX = x + markW
                if !t.time.isEmpty {
                    let tw = Draw.width(t.time, font: timeFont)
                    _ = Draw.text(t.time, font: timeFont, color: Theme.accent,
                                   in: NSRect(x: textX, y: y, width: tw + 2, height: hh))
                    textX += tw + 10
                }
                _ = Draw.text(t.text, font: todoFont, color: color,
                               in: NSRect(x: textX, y: y, width: x + w - textX, height: hh))
                if t.done {
                    let line = NSBezierPath()
                    let lineY = y + 8
                    line.move(to: NSPoint(x: textX, y: lineY))
                    line.line(to: NSPoint(x: x + w, y: lineY))
                    Theme.faint.setStroke()
                    line.lineWidth = 1
                    line.stroke()
                }
                y -= hh + 10
            }
            y -= 14
        }

        // 新闻
        if !d.news.isEmpty {
            y -= L.newsHeader
            _ = Draw.text("今日新闻", font: headFont, color: Theme.accent,
                           in: NSRect(x: x, y: y, width: w, height: L.newsHeader))
            y -= 12
            for (n, hh) in L.news {
                _ = Draw.text("•", font: newsFont, color: Theme.dim,
                               in: NSRect(x: x, y: y, width: 14, height: hh))
                let s = n.detail.isEmpty ? truncate(cleanTitle(n.title), 30) : "\(truncate(cleanTitle(n.title), 16))  \(truncate(n.detail, 26))"
                _ = Draw.text(s, font: newsFont, color: NSColor.white.withAlphaComponent(0.88),
                               in: NSRect(x: x + 14, y: y, width: w - 14, height: hh))
                y -= hh + 12
            }
        }

        // 一句话
        if !d.quote.isEmpty {
            y -= L.quoteGap + L.quote
            _ = Draw.text("“\(d.quote)”", font: quoteFont, color: Theme.dim,
                           in: NSRect(x: x, y: y, width: w, height: L.quote))
        }
    }
}

// MARK: - 底图

/// 取"底图"：你原来的壁纸照片。首次运行会自动把它存下来，
/// 之后每次合成都基于它，避免把日报栏叠加到自己生成的图上。
func loadBaseWallpaper() -> NSImage? {
    let fm = FileManager.default
    if fm.fileExists(atPath: Paths.baseWallpaper.path) {
        return NSImage(contentsOf: Paths.baseWallpaper)
    }
    if let cur = Wallpaper.currentWallpaperURL(),
       cur.standardizedFileURL != Paths.wallpaperPNG.standardizedFileURL,
       let img = NSImage(contentsOf: cur),
       let tiff = img.tiffRepresentation,
       let rep = NSBitmapImageRep(data: tiff),
       let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) {
        try? jpg.write(to: Paths.baseWallpaper)
        // 记住原始壁纸的路径，供"自愈"判断用
        var cfg: [String: Any] = [:]
        if let d = try? Data(contentsOf: Paths.config),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { cfg = o }
        cfg["baseWallpaperPath"] = cur.path
        if let out = try? JSONSerialization.data(withJSONObject: cfg, options: [.prettyPrinted]) {
            try? out.write(to: Paths.config)
        }
        return NSImage(contentsOf: Paths.baseWallpaper)
    }
    return nil
}

// MARK: - 壁纸设置

enum Wallpaper {
    static var storePath: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
    }

    /// 不同 macOS 版本写出的壁纸配置结构不一样，这里兼容三种：
    ///   A: {"type":"url","imageFile":{"relative":"file://..."}}
    ///   B: {"type":"imageFile","url":{"relative":"file://..."}}
    ///   C: {"relative":"file://...","type":"image"}
    private static func relativePath(in cfg: [String: Any]) -> String? {
        if let rel = cfg["relative"] as? String { return rel }
        if let inner = cfg["url"] as? [String: Any], let rel = inner["relative"] as? String { return rel }
        if let inner = cfg["imageFile"] as? [String: Any], let rel = inner["relative"] as? String { return rel }
        return nil
    }

    /// 从壁纸条目里解出「自定义图片」的 URL
    private static func imageURL(from desktop: [String: Any]) -> (URL, Date)? {
        guard let content = desktop["Content"] as? [String: Any],
              let choices = content["Choices"] as? [[String: Any]] else { return nil }
        for c in choices {
            guard c["Provider"] as? String == "com.apple.wallpaper.choice.image",
                  let cfgData = c["Configuration"] as? Data,
                  let cfg = try? PropertyListSerialization.propertyList(from: cfgData, format: nil) as? [String: Any],
                  let rel = Self.relativePath(in: cfg),
                  let u = URL(string: rel), u.isFileURL,
                  FileManager.default.fileExists(atPath: u.path) else { continue }
            let used = (desktop["LastUse"] as? Date) ?? .distantPast
            return (u, used)
        }
        return nil
    }

    /// 读取当前壁纸图片 URL（自定义图片才有）。
    /// 壁纸在 macOS 里同时存在「显示器层」和「桌面空间层」两处，
    /// 用户手动设的图常常只挂在空间层，所以两处都要扫，取最近使用过的那个。
    static func currentWallpaperURL() -> URL? {
        guard let data = try? Data(contentsOf: storePath),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        var best: (URL, Date)? = nil

        if let displays = root["Displays"] as? [String: Any] {
            for (_, dv) in displays {
                guard let d = dv as? [String: Any], let desk = d["Desktop"] as? [String: Any],
                      let hit = imageURL(from: desk) else { continue }
                if best == nil || hit.1 > best!.1 { best = hit }
            }
        }
        if let spaces = root["Spaces"] as? [String: Any] {
            for (_, sv) in spaces {
                guard let sp = sv as? [String: Any] else { continue }
                for (_, variant) in sp {
                    guard let v = variant as? [String: Any], let desk = v["Desktop"] as? [String: Any],
                          let hit = imageURL(from: desk) else { continue }
                    if best == nil || hit.1 > best!.1 { best = hit }
                }
            }
        }
        return best?.0
    }

    /// 把所有桌面空间 + 所有显示器的壁纸都指向该文件
    /// 返回成功改写的条目数，0 表示失败
    @discardableResult
    static func applyToAllSpaces(_ url: URL) -> Int {
        let fm = FileManager.default
        guard let data = try? Data(contentsOf: storePath),
              var root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return 0
        }

        // 备份一次
        let backup = storePath.deletingLastPathComponent().appendingPathComponent("Index.plist.bak-smartdaily")
        if !fm.fileExists(atPath: backup.path) {
            try? data.write(to: backup)
        }

        guard let cfgData = try? PropertyListSerialization.data(
            fromPropertyList: ["type": "imageFile", "url": ["relative": url.absoluteString]],
            format: .binary, options: 0) else { return 0 }

        let choice: [String: Any] = [
            "Provider": "com.apple.wallpaper.choice.image",
            "Files": [String](),
            "Configuration": cfgData
        ]

        var touched = 0
        if var displays = root["Displays"] as? [String: Any] {
            for (k, v) in displays {
                guard var d = v as? [String: Any] else { continue }
                var desktop = (d["Desktop"] as? [String: Any]) ?? [:]
                var content = (desktop["Content"] as? [String: Any]) ?? [:]
                content["Choices"] = [choice]
                desktop["Content"] = content
                d["Desktop"] = desktop
                displays[k] = d
                touched += 1
            }
            root["Displays"] = displays
        }

        if var spaces = root["Spaces"] as? [String: Any] {
            for (k, v) in spaces {
                guard var s = v as? [String: Any] else { continue }
                for typeKey in ["Default", "User", "System"] {
                    guard var variant = s[typeKey] as? [String: Any] else { continue }
                    var desktop = (variant["Desktop"] as? [String: Any]) ?? [:]
                    var content = (desktop["Content"] as? [String: Any]) ?? [:]
                    content["Choices"] = [choice]
                        desktop["Content"] = content
                    variant["Desktop"] = desktop
                    s[typeKey] = variant
                }
                spaces[k] = s
                touched += 1
            }
            root["Spaces"] = spaces
        }

        guard let out = try? PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0) else {
            FileHandle.standardError.write(Data("序列化壁纸存储失败\n".utf8))
            return 0
        }
        do {
            try out.write(to: storePath, options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("写入壁纸存储失败: \(error)\n".utf8))
            return 0
        }

        // 让 WallpaperAgent 重新读取
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["WallpaperAgent"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        return touched
    }

    /// 通过官方 API 设置当前桌面（立即生效、含当前 Space）
    static func setNow(_ url: URL) {
        for screen in NSScreen.screens {
            try? NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [:])
        }
    }
}

// MARK: - 配置

struct Config: Codable {
    var baseWallpaperPath: String = ""
    var style: String = "paper"
    var position: String = "right"
    var extraNewsLimit: Int = 8
    var snapEnabled: Bool = false
    var snapPermissionOK: Bool = false

    init() {}

    /// 缺哪个键都按默认值来：老配置里没有新字段时不能整个解码失败，
    /// 否则新加的开关会被悄悄丢掉
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        baseWallpaperPath = try c.decodeIfPresent(String.self, forKey: .baseWallpaperPath) ?? ""
        style = try c.decodeIfPresent(String.self, forKey: .style) ?? "paper"
        position = try c.decodeIfPresent(String.self, forKey: .position) ?? "right"
        extraNewsLimit = try c.decodeIfPresent(Int.self, forKey: .extraNewsLimit) ?? 8
        snapEnabled = try c.decodeIfPresent(Bool.self, forKey: .snapEnabled) ?? false
        snapPermissionOK = try c.decodeIfPresent(Bool.self, forKey: .snapPermissionOK) ?? false
    }
}

enum Paths {
    /// 运行目录：app 包旁边的 DesktopDaily 文件夹
    ///
    /// 现在整套东西都住在项目目录里：<项目>/DesktopDaily/桌面日报.app，
    /// 运行目录就是 app 的上一级；命令行版则从可执行文件的位置往上推三级。
    static var dir: URL {
        var d: URL
        if Bundle.main.bundleURL.pathExtension == "app" {
            d = Bundle.main.bundleURL.deletingLastPathComponent()
        } else {
            let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
            d = exe.deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("DesktopDaily", isDirectory: true)
        }
        if !FileManager.default.fileExists(atPath: d.path),
           let old = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let legacy = old.appendingPathComponent("DesktopDaily", isDirectory: true)
            if FileManager.default.fileExists(atPath: legacy.path) { d = legacy }
        }
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static var dailyMD: URL { dir.appendingPathComponent("daily.md") }
    static var assistantLauncher: URL { dir.deletingLastPathComponent().appendingPathComponent("蓝鲸AI助手", isDirectory: true).appendingPathComponent("启动蓝鲸AI助手.command") }
    static var config: URL { dir.appendingPathComponent("config.json") }
    static var wallpaperPNG: URL { dir.appendingPathComponent("wallpaper.png") }
    static var baseWallpaper: URL { dir.appendingPathComponent("base-wallpaper.jpg") }
    static var appLog: URL { dir.appendingPathComponent("app.log") }
}

/// app 自己的日志：写进运行目录的 app.log
///
/// app 由 /usr/bin/open 启动，不再继承 launchd 的 stdout/stderr，
/// NSLog 的内容在系统日志里也难找，所以这里留一份自己的。
enum Log {
    private static let queue = DispatchQueue(label: "com.desktopdaily.log")
    static func format(_ date: Date) -> String {
        DateFormatter.logFormatter.string(from: date)
    }
    static func write(_ message: String) {
        NSLog("%@", message)
        let line = "[\(format(Date()))] \(message)\n"
        queue.async {
            guard let data = line.data(using: .utf8) else { return }
            if let fh = FileHandle(forWritingAtPath: Paths.appLog.path) {
                defer { try? fh.close() }
                _ = try? fh.seekToEnd()
                try? fh.write(contentsOf: data)
            } else {
                try? data.write(to: Paths.appLog)
            }
        }
    }
}

extension DateFormatter {
    static let logFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
}

// MARK: - 应用

final class AppDelegate: NSObject, NSApplicationDelegate {
    lazy var desktop = DesktopWindow(owner: self)
    var statusItem: NSStatusItem!
    var lastRendered: Date = .distantPast
    var lastMDModified: Date = .distantPast
    /// 菜单栏里的「今日待办」子菜单
    var todoMenuItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 已经有实例在跑就别再起一个（launchd 用 open 启动时会重复）
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.sckall.feiyu-desktop")
            .filter { $0 != NSRunningApplication.current }
        if !others.isEmpty {
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.accessory)
        _ = loadConfig()
        buildStatusItem()
        if !CommandLine.arguments.contains("--static-wallpaper") {
            desktop.show(onWallpaper: true)
            writeDefaultIfMissing()
            startWatcher()
            rebuildTodoMenu()
            Reminder.shared.reschedule(Daily.parse(readDaily()), includeOverdue: false)
            if !Dev.enabled { startDailyUpdateTimer() }
            return
        }
        _ = Reminder.shared
        if Dev.enabled {
            // 开发模式：只渲染预览图，不碰壁纸、不开吸附、不跑定时任务。
            // 这样开发期间不会再次弄乱桌面。
            Log.write("[桌面日报] 开发模式启动：不改壁纸、不开吸附、不跑定时更新")
            renderAndApply()
            startWatcher()
            rebuildTodoMenu()
            Reminder.shared.reschedule(Daily.parse(readDaily()), includeOverdue: false)
            Reminder.shared.scheduleSelfTest()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                Reminder.shared.logPending()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 25) {
                Reminder.shared.logDelivered()
            }
            return
        }
        renderAndApply()
        startWatcher()
        startWatchdog()
        startDailyUpdateTimer()
        // 自动吸附：稍后确认一次访达授权（第一次会弹系统的授权框）。
        // 另起进程去问，免得授权框把主线程卡住影响壁纸刷新。
        if loadConfig().snapEnabled {
            DispatchQueue.global().asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let self else { return }
                let ok = self.askFinderPermission()
                DispatchQueue.main.async {
                    var cfg = self.loadConfig()
                    cfg.snapPermissionOK = ok
                    self.saveConfig(cfg)
                    if ok {
                        SnapManager.shared.setEnabled(true)
                    }
                    self.updateMenuState()
                }
            }
        }
        NotificationCenter.default.addObserver(forName: FinderBridge.permissionLost,
                                               object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            var c = self.loadConfig()
            c.snapEnabled = false
            c.snapPermissionOK = false
            self.saveConfig(c)
            SnapManager.shared.setEnabled(false)
            self.updateMenuState()
            self.showAlert("访达的授权被收回了", "自动吸附已经关掉。重新打开它、再点一次「允许」就能恢复。")
        }
    }

    // MARK: 菜单栏

    func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let b = statusItem.button {
            b.image = NSImage(systemSymbolName: "newspaper", accessibilityDescription: "日报栏")
            b.target = self
            b.action = #selector(toggleMenu)
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        let menu = NSMenu()
        let titleItem = NSMenuItem(title: "智能桌面设置与对话…", action: #selector(openAssistant), keyEquivalent: "d")
        menu.addItem(titleItem)
        menu.addItem(.separator())

        // 今日待办：就在菜单里勾选，屏幕上不放任何东西
        let todoItem = NSMenuItem(title: "今日待办", action: nil, keyEquivalent: "")
        todoItem.submenu = NSMenu()
        menu.addItem(todoItem)
        todoMenuItem = todoItem
        menu.addItem(.separator())

        menu.addItem(NSMenuItem(title: "刷新壁纸", action: #selector(refreshNow), keyEquivalent: "r"))
        menu.addItem(NSMenuItem(title: "编辑日报内容", action: #selector(openDaily), keyEquivalent: "e"))
        menu.addItem(NSMenuItem(title: "立即更新日报（抓新闻 + AI 改写）", action: #selector(updateNow), keyEquivalent: "u"))
        if !CommandLine.arguments.contains("--static-wallpaper") {
            menu.addItem(NSMenuItem(title: "显示或隐藏智能壁纸", action: #selector(toggleLive), keyEquivalent: ""))
        } else {
        menu.addItem(NSMenuItem(title: "在访达中显示壁纸图", action: #selector(revealWallpaper), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "恢复原壁纸（停用日报）", action: #selector(restoreBase), keyEquivalent: ""))
        }
        menu.addItem(.separator())
        // 「自动吸附 / 整理分区」已于 2026-12-24 决定不做，菜单项撤掉；
        // Snap.swift 的代码原样保留在仓库里，需要时再捡回来。
        menu.addItem(NSMenuItem(title: "开机自动启动", action: #selector(toggleAutostart), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "退出", action: #selector(quit), keyEquivalent: "q"))
        menu.items.forEach { $0.target = self }
        statusItem.menu = menu
        updateMenuState()
    }

    @objc func toggleMenu() {}

    func updateMenuState() {
        guard let menu = statusItem.menu else { return }
        let d = Daily.parse(readDaily())
        if let item = menu.items.first(where: { $0.title == "开机自动启动" }) {
            item.state = isAutostartInstalled() ? .on : .off
        }
        if let item = menu.items.first(where: { $0.title.hasPrefix("自动吸附") }) {
            let c = loadConfig()
            item.state = (c.snapEnabled && c.snapPermissionOK) ? .on : .off
            item.title = (c.snapEnabled && c.snapPermissionOK)
                ? "自动吸附（拖到分区自动对齐）"
                : "自动吸附（拖到分区自动对齐）· 需授权访达"
        }
        if let item = menu.items.first(where: { $0.title == "刷新壁纸" }) {
            item.title = d.pending > 0 ? "刷新壁纸（还有 \(d.pending) 项待办）" : "刷新壁纸"
        }
        statusItem.button?.image = NSImage(systemSymbolName: d.pending > 0 ? "newspaper.fill" : "newspaper",
                                           accessibilityDescription: "日报栏")
    }

    // MARK: 今日待办（菜单里勾选）

    /// 重建「今日待办」子菜单：每条待办一个可勾选项
    func rebuildTodoMenu() {
        let daily = Daily.parse(readDaily())
        desktop.refresh(daily)
        let sub = NSMenu()
        if daily.todos.isEmpty {
            let empty = NSMenuItem(title: "今天没有待办", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            sub.addItem(empty)
        } else {
            for t in daily.todos {
                let label = t.time.isEmpty ? t.text : "\(t.time)  \(t.text)"
                let item = NSMenuItem(title: label, action: #selector(toggleTodo(_:)), keyEquivalent: "")
                item.target = self
                item.state = t.done ? .on : .off
                item.representedObject = NSNumber(value: t.line)
                item.toolTip = t.done ? "点一下取消完成" : "点一下标记完成"
                sub.addItem(item)
            }
        }
        todoMenuItem?.submenu = sub

        // 图标旁显示还没做的条数
        if let b = statusItem.button {
            b.title = daily.pending > 0 ? " \(daily.pending)" : ""
        }
    }

    /// 勾选/取消勾选一条待办：写回 daily.md → 立刻重渲染 → 重排提醒
    @objc func toggleTodo(_ sender: NSMenuItem) {
        guard let line = (sender.representedObject as? NSNumber)?.intValue else { return }
        let daily = Daily.parse(readDaily())
        guard let todo = daily.todos.first(where: { $0.line == line }) else { return }

        guard TodoEditor.setDone(line: line, done: !todo.done) else {
            showAlert("没改成功", "daily.md 里找不到那一行了——你可能刚改过文件，稍等一下再试。")
            return
        }
        Log.write("[桌面日报] 待办「\(todo.text)」\(todo.done ? "取消完成" : "标记完成")")
        renderAndApply()
        rebuildTodoMenu()
        Reminder.shared.reschedule(Daily.parse(readDaily()))
    }

    // MARK: 内容

    func readDaily() -> String {
        guard let s = try? String(contentsOf: Paths.dailyMD, encoding: .utf8) else {
            return "# \(todayString())\n## 待办\n- [ ] 写点什么（编辑这个文件，壁纸会自动更新）\n## 一句话\n今天从这块白板开始。"
        }
        return s
    }

    func todayString() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd EEEE"
        return f.string(from: Date())
    }

    func writeDefaultIfMissing() {
        if !FileManager.default.fileExists(atPath: Paths.dailyMD.path) {
            let sample = """
            # \(todayString())
            ## 待办
            - [ ] 09:30 交周报
            - [ ] 14:00 和小组过方案
            - [x] 08:00 晨会
            ## 今日新闻
            - 示例新闻标题｜这里写一句话要点，AI 每天会帮你替换
            ## 一句话
            这块白板由 AI 维护，你可以随时改这个文件。
            """
            try? sample.write(to: Paths.dailyMD, atomically: true, encoding: .utf8)
        }
    }

    // MARK: 渲染 + 应用

    func renderAndApply() {
        if !CommandLine.arguments.contains("--static-wallpaper") {
            desktop.refresh(Daily.parse(readDaily()))
            return
        }
        writeDefaultIfMissing()
        let daily = Daily.parse(readDaily())

        guard let screen = NSScreen.main else { return }
        let size = screen.frame.size
        let scale = screen.backingScaleFactor

        // 底图：第一次运行时记下你原来的壁纸，之后一直基于它合成
        let base = loadBaseWallpaper()

        let composed = Renderer.render(daily, base: base, size: size, scale: scale)
        guard let tiff = composed.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        if Dev.enabled {
            try? png.write(to: Dev.previewPNG)
            Log.write("[桌面日报] 开发模式：预览图 \(Dev.previewPNG.path)")
            return
        }

        try? png.write(to: Paths.wallpaperPNG)

        Wallpaper.applyToAllSpaces(Paths.wallpaperPNG)
        Wallpaper.setNow(Paths.wallpaperPNG)

        lastRendered = Date()
        updateMenuState()
    }

    @objc func refreshNow() {
        renderAndApply()
    }

    @objc func openDaily() {
        writeDefaultIfMissing()
        let cfg = loadConfig()
        if !cfg.baseWallpaperPath.isEmpty { }
        NSWorkspace.shared.open(Paths.dailyMD)
    }

    @objc func toggleLive() { desktop.toggleLive() }
    @objc func openAssistant() { desktop.show() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openAssistant()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) { desktop.stop() }


    @objc func revealWallpaper() {
        NSWorkspace.shared.activateFileViewerSelecting([Paths.wallpaperPNG])
    }

    @objc func restoreBase() {
        // 停用日报：把原始壁纸写回去
        if let base = NSImage(contentsOf: Paths.baseWallpaper),
           let tiff = base.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let tmp = Paths.dir.appendingPathComponent("restored-wallpaper.png")
            try? png.write(to: tmp)
            Wallpaper.applyToAllSpaces(tmp)
            Wallpaper.setNow(tmp)
        }
    }

    // MARK: 自愈：壁纸被换回原图时自动重新合成

    /// 当前桌面壁纸是否已经不是我们的合成图
    func wallpaperDrifted() -> Bool {
        guard let screen = NSScreen.main,
              let cur = NSWorkspace.shared.desktopImageURL(for: screen) else { return false }
        if cur.standardizedFileURL == Paths.wallpaperPNG.standardizedFileURL { return false }
        // 只有被换回「你原来的那张壁纸」时才自动接管；换成别的图则尊重用户选择
        let cfg = loadConfig()
        guard !cfg.baseWallpaperPath.isEmpty else { return false }
        return cur.path == cfg.baseWallpaperPath
    }

    func startWatchdog() {
        Timer.scheduledTimer(withTimeInterval: 180, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.wallpaperDrifted() {
                Log.write("[桌面日报] 检测到壁纸被换回原图，自动重新合成…")
                self.renderAndApply()
            }
        }
    }

    // MARK: 自动刷新

    func startWatcher() {
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            guard let self else { return }
            let attrs = try? FileManager.default.attributesOfItem(atPath: Paths.dailyMD.path)
            let mtime = (attrs?[.modificationDate] as? Date) ?? .distantPast
            if mtime != self.lastMDModified {
                self.lastMDModified = mtime
                self.renderAndApply()
                self.rebuildTodoMenu()
                Reminder.shared.reschedule(Daily.parse(self.readDaily()))
            }
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: Paths.dailyMD.path)
        lastMDModified = (attrs?[.modificationDate] as? Date) ?? .distantPast
    }

    // MARK: 每日更新

    /// 每天 07:00 自动更新日报。
    /// 原来是一个独立的 launchd 定时任务，现在脚本住在桌面目录里，
    /// launchd 没有权限执行那里的脚本（Operation not permitted），
    /// 改由已经在图形会话里运行的 app 自己排定时器。
    func startDailyUpdateTimer() {
        let cal = Calendar.current
        var c = DateComponents()
        c.hour = 7
        c.minute = 0
        c.second = 0
        let now = Date()
        let next = cal.nextDate(after: now, matching: c, matchingPolicy: .nextTime)
            ?? now.addingTimeInterval(3600)
        DispatchQueue.main.asyncAfter(deadline: .now() + next.timeIntervalSince(now)) { [weak self] in
            self?.runDailyUpdate()
            self?.startDailyUpdateTimer()
        }
        Log.write("[桌面日报] 下次自动更新：\(Log.format(next))")
    }

    /// 抓新闻 → AI 改写 → 写回日报.md（写完常驻进程会自动重新渲染壁纸）
    @discardableResult
    func runDailyUpdate() -> Bool {
        let script = Paths.dir.appendingPathComponent("update_daily.py")
        guard FileManager.default.isReadableFile(atPath: script.path) else { return false }
        let p = Process()
        p.executableURL = Paths.dir.deletingLastPathComponent().appendingPathComponent(".venv/bin/python")
        p.arguments = [script.path]
        p.currentDirectoryURL = Paths.dir
        var env = ProcessInfo.processInfo.environment
        // launchd/图形会话的 PATH 很短，claude 常常不在里面
        env["PATH"] = ["/opt/homebrew/bin", "/usr/local/bin",
                       NSHomeDirectory() + "/.npm-global/bin",
                       NSHomeDirectory() + "/.local/bin",
                       "/usr/bin", "/bin"].joined(separator: ":")
        // 明确告诉脚本 daily.md 在哪，别让它自己猜
        env["DD_RUN_DIR"] = Paths.dir.path
        p.environment = env
        do { try p.run() } catch {
            Log.write("[桌面日报] 启动更新脚本失败：\(error.localizedDescription)")
            return false
        }
        Log.write("[桌面日报] 已开始每日更新")
        return true
    }

    // MARK: 配置 / 自启

    /// 用另一个进程去问访达要权限（返回是否拿到了）
    func askFinderPermission() -> Bool {
        let exe = Bundle.main.executableURL ?? Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/桌面日报")
        guard FileManager.default.isExecutableFile(atPath: exe.path) else {
            return SnapManager.shared.isPermissionGranted()
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = [exe.path, "--snap-info"]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch {
            Log.write("[桌面日报] 权限自检进程启动失败：\(error.localizedDescription)")
            return false
        }
        // 授权弹窗如果一直没人点，就别一直挂着
        DispatchQueue.global().asyncAfter(deadline: .now() + 120) { p.terminate() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(data: data, encoding: .utf8) ?? ""
        let errText = String(data: errData, encoding: .utf8) ?? ""
        if !errText.isEmpty { Log.write("[桌面日报] 权限自检：\(errText)") }
        let ok = text.contains("访达自动化可用: true")
        Log.write("[桌面日报] 访达权限自检结果：\(ok ? "已授权" : "未授权")")
        return ok
    }

    func saveConfig(_ c: Config) {
        if let data = try? JSONEncoder().encode(c) {
            try? data.write(to: Paths.config)
        }
    }

    func showAlert(_ title: String, _ message: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.addButton(withTitle: "好")
        a.runModal()
    }

    /// 立刻跑一次抓取 + AI 改写
    @objc func updateNow(_ sender: NSMenuItem) {
        runDailyUpdate()
    }

    /// 自动吸附开关：打开前先跟访达要一次权限（系统会弹「允许控制访达」）
    @objc func toggleSnap(_ sender: NSMenuItem) {
        var cfg = loadConfig()
        if cfg.snapEnabled {
            cfg.snapEnabled = false
            saveConfig(cfg)
            SnapManager.shared.setEnabled(false)
            updateMenuState()
            return
        }
        cfg.snapEnabled = true
        saveConfig(cfg)
        showAlert("正在向访达要权限",
                  "系统会弹一个「桌面日报想要控制访达」的对话框，点「允许」之后，桌面图标拖到壁纸分区附近就会自动对齐吸附。")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            let ok = self.askFinderPermission()
            DispatchQueue.main.async {
                var c = self.loadConfig()
                c.snapPermissionOK = ok
                self.saveConfig(c)
                if ok {
                    SnapManager.shared.setEnabled(true)
                } else {
                    self.showAlert("还没拿到访达的授权", "请在系统弹出的对话框里点「允许」，再点一次菜单里的「自动吸附」重试。")
                }
                self.updateMenuState()
            }
        }
    }

    /// 把三个分区里的图标按网格整理一遍
    @objc func tidyZones(_ sender: NSMenuItem) {
        if !SnapManager.shared.isPermissionGranted() {
            showAlert("还没拿到访达的授权", "系统弹出的对话框里点「允许」之后才能整理分区。")
            return
        }
        SnapManager.shared.tidyAllZones()
    }

    func loadConfig() -> Config {
        if let d = try? Data(contentsOf: Paths.config),
           let c = try? JSONDecoder().decode(Config.self, from: d) { return c }
        return Config()
    }

    var launchAgentPath: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LaunchAgents/io.github.sckall.feiyu-desktop.plist")
    }

    func isAutostartInstalled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentPath.path)
    }

    @objc func toggleAutostart() {
        if isAutostartInstalled() {
            try? FileManager.default.removeItem(at: launchAgentPath)
        } else {
            let exe = CommandLine.arguments[0]
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>Label</key><string>io.github.sckall.feiyu-desktop</string>
                <key>ProgramArguments</key>
                <array><string>\(exe)</string></array>
                <key>RunAtLoad</key><true/>
                <key>KeepAlive</key><false/>
            </dict>
            </plist>
            """
            let dir = launchAgentPath.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? plist.write(to: launchAgentPath, atomically: true, encoding: .utf8)
        }
        updateMenuState()
    }

    @objc func quit() {
        NSApp.terminate(nil)
    }
}

// MARK: - 入口

// 在创建 NSApplication 前检查菜单入口，避免启动第二个日报实例。
if CommandLine.arguments.contains("--check-assistant") {
    let launcher = Paths.assistantLauncher
    print(launcher.path)
    exit(FileManager.default.isExecutableFile(atPath: launcher.path) ? 0 : 1)
}

let delegate = AppDelegate()
NSApplication.shared.delegate = delegate

// 命令行模式
let args = CommandLine.arguments
if args.contains("--check-desktop") {
    NSApp.setActivationPolicy(.accessory)
    delegate.desktop.show(check: true, onWallpaper: args.contains("--check-live"))
    RunLoop.main.run()
    exit(1)
}
if args.contains("--render") {
    // 渲染当前日报到指定文件（不设置壁纸）
    let out = args.last ?? "/tmp/desktopdaily.png"
    writeDefaultIfMissingIfNeeded()
    NSApp.setActivationPolicy(.accessory)
    let daily = Daily.parse(readDailyFile())
    if let screen = NSScreen.main {
        let base = loadBaseWallpaper()
        let img = Renderer.render(daily, base: base, size: screen.frame.size, scale: screen.backingScaleFactor)
        if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: out))
            print("rendered -> \(out)")
        }
    }
    exit(0)
}

if args.contains("--check") {
    // 自检：打印日报的解析结果（待办、行号、时间、勾选状态）
    let daily = Daily.parse(readDailyFile())
    print("日期：\(daily.date.isEmpty ? "（无）" : daily.date)")
    print("未完成 \(daily.pending) 项 / 共 \(daily.todos.count) 项")
    for t in daily.todos {
        let mark = t.done ? "[x]" : "[ ]"
        let when = t.time.isEmpty ? "  --  " : t.time
        print(String(format: "  行%2d  %@  %@  %@", t.line, mark, when, t.text))
    }
    exit(0)
}

if let idx = args.firstIndex(of: "--toggle"), idx + 1 < args.count, let line = Int(args[idx + 1]) {
    // 从命令行勾选/取消某一行待办（调试用；行号看 --check）
    let daily = Daily.parse(readDailyFile())
    guard let t = daily.todos.first(where: { $0.line == line }) else {
        print("没有第 \(line) 行的待办")
        exit(1)
    }
    let ok = TodoEditor.setDone(line: line, done: !t.done)
    print(ok ? "行 \(line)：\(t.text) → \(t.done ? "取消完成" : "标记完成")" : "行 \(line)：改失败")
    exit(ok ? 0 : 1)
}

if args.contains("--snap-info") {
    // 自检：打印分区在屏幕上的坐标、桌面图标、以及访达自动化是否可用
    NSApp.setActivationPolicy(.accessory)
    SnapManager.shared.refreshZones()
    for (i, z) in SnapManager.shared.debugZones.enumerated() {
        print("分区 \(i) 「\(z.title)」 屏幕坐标 x=\(Int(z.rect.minX)) y=\(Int(z.rect.minY)) w=\(Int(z.rect.width)) h=\(Int(z.rect.height))  所属屏幕 \(z.screenFrame)")
    }
    print("访达自动化可用: \(FinderBridge.requestPermission())")
    let items = FinderBridge.listItems()
    print("桌面图标 \(items.count) 个：")
    for it in items.prefix(8) {
        print("   #\(it.index) 左上角 (\(Int(it.pos.x)),\(Int(it.pos.y))) 尺寸 \(Int(it.size.width))×\(Int(it.size.height))")
    }
    exit(0)
}

if args.contains("--snap-demo") {
    NSApp.setActivationPolicy(.accessory)
    SnapManager.shared.demoGuide(zoneIndex: 0)
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { exit(0) }
    NSApp.run()
    exit(0)
}

if args.contains("--patch-only") {
    let n = Wallpaper.applyToAllSpaces(Paths.wallpaperPNG)
    print("patched entries = \(n)")
    exit(n > 0 ? 0 : 1)
}

if args.contains("--apply") {
    writeDefaultIfMissingIfNeeded()
    NSApp.setActivationPolicy(.accessory)
    let daily = Daily.parse(readDailyFile())
    if let screen = NSScreen.main {
        let base = loadBaseWallpaper()
        let img = Renderer.render(daily, base: base, size: screen.frame.size, scale: screen.backingScaleFactor)
        if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: Paths.wallpaperPNG)
            // 先用官方 API 设置当前桌面，再把壁纸存储里所有空间都指到同一张图
            Wallpaper.setNow(Paths.wallpaperPNG)
            let n = Wallpaper.applyToAllSpaces(Paths.wallpaperPNG)
            print("applied -> \(Paths.wallpaperPNG.path) 待办 \(daily.pending) 项，改写空间条目 \(n)")
        }
    }
    exit(0)
}

NSApp.run()

// MARK: - 命令行辅助

func writeDefaultIfMissingIfNeeded() {
    if !FileManager.default.fileExists(atPath: Paths.dailyMD.path) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd EEEE"
        let sample = """
        # \(f.string(from: Date()))
        ## 待办
        - [ ] 09:30 交周报
        - [ ] 14:00 和小组过方案
        ## 今日新闻
        - 示例新闻标题｜一句话要点
        ## 一句话
        这块白板由 AI 维护，你可以随时改这个文件。
        """
        try? sample.write(to: Paths.dailyMD, atomically: true, encoding: .utf8)
    }
}

func readDailyFile() -> String {
    (try? String(contentsOf: Paths.dailyMD, encoding: .utf8)) ?? ""
}
