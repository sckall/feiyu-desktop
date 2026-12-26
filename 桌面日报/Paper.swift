// Paper.swift — 宣纸风日报栏（v4 无卡片版式 · 与壁纸无缝）
//
// 视觉语言取自用户的《易经》壁纸：宣纸底、褐色细线、宋体标题、朱砂红点缀、书法蓝。
//
// v4 的两条硬规矩：
//   一、壁纸原样保留：不加暗角、不加压暗渐变，壁纸哪块都不动。
//   二、纸面即壁纸的纸：中栏直接用壁纸自己的纸纹铺出来，上下做羽化淡出，
//      所以看不到任何矩形边界——日报是"印"在 wallpaper 上，不是贴上去的卡片。
//
// 排版要点：
//   报头   居中大标题 + 日期副行 + 一道通栏细线（报纸头版感）
//   栏线   小节标题用宋体加「细横线延伸到右缘」的报纸栏线
//   单行   所有文字都用基线单行绘制，绝不换行、绝不压字
//   点睛   右上角一枚朱红印章，全篇只有它和几处红色是重音

import AppKit

enum Paper {
    // 取自壁纸原图的实际取色
    static let rule = NSColor(srgbRed: 0.831, green: 0.780, blue: 0.718, alpha: 0.62)    // #D4C7B7 栏线
    static let ink = NSColor(srgbRed: 0.290, green: 0.227, blue: 0.173, alpha: 1)        // #553520 标题
    static let inkSoft = NSColor(srgbRed: 0.306, green: 0.235, blue: 0.176, alpha: 1)   // #4E3C2D 正文
    static let inkFaint = NSColor(srgbRed: 0.639, green: 0.565, blue: 0.478, alpha: 1)  // #A3907A 弱化
    static let seal = NSColor(srgbRed: 0.616, green: 0.306, blue: 0.259, alpha: 1)      // #9D4E42 朱砂
    static let blue = NSColor(srgbRed: 0.216, green: 0.404, blue: 0.627, alpha: 1)     // #3767A0 书法蓝
    static let label = NSColor(srgbRed: 0.541, green: 0.451, blue: 0.333, alpha: 1)    // #8A7355 副文

    static func font(_ name: String, _ size: CGFloat, bold: Bool = false) -> NSFont {
        guard let f = NSFont(name: name, size: size) else { return .systemFont(ofSize: size) }
        return bold ? NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) : f
    }

    static let song = "Songti SC"
    static let kai = "Kaiti SC"
}

/// 单行基线绘制工具：所有文字都只占一行，绝不换行
enum Line {
    static func height(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    static func width(_ s: String, font: NSFont) -> CGFloat {
        ceil(NSAttributedString(string: s, attributes: [.font: font]).size().width)
    }

    /// 在基线处画一行文字（左对齐）
    static func draw(_ s: String, font: NSFont, color: NSColor, x: CGFloat, baseline: CGFloat) {
        NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
            .draw(at: NSPoint(x: x, y: baseline))
    }

    /// 在基线处居中画一行文字
    static func drawCentered(_ s: String, font: NSFont, color: NSColor, inX x: CGFloat, width w: CGFloat, baseline: CGFloat) {
        let tw = width(s, font: font)
        draw(s, font: font, color: color, x: x + (w - tw) / 2, baseline: baseline)
    }

    /// 把文本按宽度切成若干行（贪心，超长词截断）
    static func wrap(_ s: String, font: NSFont, maxWidth: CGFloat, maxLines: Int) -> [String] {
        var lines: [String] = []
        var rest = s
        while !rest.isEmpty && lines.count < maxLines {
            if width(rest, font: font) <= maxWidth {
                lines.append(rest)
                break
            }
            var cut = rest.count
            while cut > 1, width(String(rest.prefix(cut)), font: font) > maxWidth { cut -= 1 }
            lines.append(String(rest.prefix(cut)))
            rest = String(rest.dropFirst(cut))
        }
        return lines.isEmpty ? [s] : lines
    }

    /// 让文本塞进给定宽度：超出就截断加省略号
    static func fit(_ s: String, font: NSFont, maxWidth: CGFloat, maxChars: Int) -> String {
        var t = s.count <= maxChars ? s : String(s.prefix(maxChars - 1)) + "…"
        while width(t, font: font) > maxWidth, t.count > 1 {
            t = String(t.prefix(t.count - 1))
        }
        if t != s && !t.hasSuffix("…") { t += "…" }
        return t
    }
}

enum PaperRenderer {
    /// 日报所在横向范围 = 壁纸中间那一栏
    static let columnLeft: CGFloat = 0.372
    static let columnRight: CGFloat = 0.628
    /// 顶边与左右面板齐平
    static let topRatio: CGFloat = 0.037
    static let bottomRatio: CGFloat = 0.926

    static let padX: CGFloat = 26
    static let padTop: CGFloat = 44
    static let padBottom: CGFloat = 42
    /// 纸面上下渐隐的高度：让纸溶进壁纸原本的纸
    static let fade: CGFloat = 30

    // 段间距
    static let gapAfterHead: CGFloat = 26
    static let gapAfterTodo: CGFloat = 30
    static let gapAfterNews: CGFloat = 30
    static let newsLeading: CGFloat = 11

    struct L {
        var title: CGFloat = 0
        var date: CGFloat = 0
        var todoLabel: CGFloat = 0
        var todos: [(Todo, CGFloat)] = []
        var newsLabel: CGFloat = 0
        var news: [(NewsItem, CGFloat)] = []
        var quoteLabel: CGFloat = 0
        var quote: CGFloat = 0
        var height: CGFloat = 0
    }

    // MARK: - 渲染入口

    static func render(_ daily: Daily, base: NSImage?, size: NSSize) -> NSImage {
        let canvas = NSImage(size: size)
        canvas.lockFocus()
        guard let ctx = NSGraphicsContext.current else { canvas.unlockFocus(); return canvas }
        // 壁纸原样铺满：宣纸风不碰任何暗角/压暗
        Draw.drawBase(base, size: size, in: ctx, vignette: false)

        let colW = (columnRight - columnLeft) * size.width
        let colH = size.height * (bottomRatio - topRatio)
        let rect = NSRect(x: columnLeft * size.width,
                          y: size.height * bottomRatio - colH,
                          width: colW, height: colH)

        // 先把壁纸上的三个空面板改小（为将来自动吸附腾位置）
        shrinkPanels(base: base, canvas: size)

        // 中栏的纸：直接取自壁纸自己的纸纹，上下羽化，看不出边界
        drawPaper(in: rect, from: base, canvas: size)

        let inner = colW - padX * 2
        let L = layout(daily, inner: inner)
        draw(daily, layout: L, rect: rect, inner: inner)
        canvas.unlockFocus()
        return canvas
    }

    /// 兜底纸色（壁纸底纸实测值），只在拼接缝隙处露出来
    static let paperColor = NSColor(srgbRed: 0.965, green: 0.929, blue: 0.890, alpha: 1)

    /// 纸纹取样源：壁纸底部一条干净纸纹（没有面板边框、没有印章）
    /// CGImage 的坐标原点在左上，所以 y=0.955 就是靠下那条边
    private static let paperBandTop: CGFloat = 0.955
    private static let paperBandHeight: CGFloat = 0.043

    /// 用壁纸自己的纸平铺填满一块区域（不做边缘处理）
    static func fillPaper(in rect: NSRect, from base: NSImage?, canvas size: NSSize) {
        guard let base, let cg = base.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = NSGraphicsContext.current else { return }
        let W = CGFloat(cg.width), H = CGFloat(cg.height)
        // 壁纸像素 → 画布点的比例，纸纹必须用同一个比例，纹理才对得上
        let baseScale = max(size.width / W, size.height / H)

        let srcRect = CGRect(x: 0, y: paperBandTop * H, width: W, height: paperBandHeight * H)
        guard let srcCG = cg.cropping(to: srcRect) else { return }
        let src = NSImage(cgImage: srcCG, size: NSSize(width: srcRect.width, height: srcRect.height))

        // 一块纸纹的宽度取「刚好铺满目标区」，横向就不用再拼了
        let tileWpx = min(srcRect.width, max(1, (rect.width / baseScale).rounded(.up)))
        let tileHpx = srcRect.height
        let tileW = tileWpx * baseScale
        let tileH = tileHpx * baseScale

        // 底色兜底
        paperColor.setFill()
        rect.fill()

        var row = 0
        var y = rect.minY
        let span = max(1, srcRect.width - tileWpx)
        while y < rect.maxY {
            // 每行错位取样，重复感更弱
            let ox = CGFloat((row * 613) % Int(span))
            ctx.saveGraphicsState()
            if row % 2 == 1 {
                // 以这块纸的中心为轴左右镜像（平移量必须是 minX+maxX，
                // 少加一个 minX 就会把镜像甩到屏幕左边去）
                let t = NSAffineTransform()
                t.translateX(by: rect.minX + rect.maxX, yBy: 0)
                t.scaleX(by: -1, yBy: 1)
                t.concat()
            }
            src.draw(in: NSRect(x: rect.minX, y: y, width: tileW, height: tileH),
                     from: NSRect(x: ox, y: 0, width: tileWpx, height: tileHpx),
                     operation: .copy, fraction: 1)
            ctx.restoreGraphicsState()
            y += tileH
            row += 1
        }
    }

    /// 中栏的纸：铺满 + 上下渐隐，看不出矩形边界
    static func drawPaper(in rect: NSRect, from base: NSImage?, canvas size: NSSize) {
        guard let ctx = NSGraphicsContext.current else { return }
        let cgCtx = ctx.cgContext
        cgCtx.saveGState()
        if let mask = featherMask(height: rect.height, fade: fade) {
            cgCtx.clip(to: rect, mask: mask)
        }
        fillPaper(in: rect, from: base, canvas: size)
        cgCtx.restoreGState()
    }

    /// 把壁纸上的三个空面板（分区）改小
    ///
    /// 做法：先用壁纸自己的纸把旧框盖掉，再把旧框整块画面（含标题、边框、纸纹）
    /// 等比缩小贴到新位置——字体、边框和原壁纸一模一样，只是框变小了。
    static func shrinkPanels(base: NSImage?, canvas size: NSSize) {
        guard let base, let cg = base.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = NSGraphicsContext.current else { return }
        let W = CGFloat(cg.width), H = CGFloat(cg.height)
        let scale = max(size.width / W, size.height / H)
        let offX = (size.width - W * scale) / 2
        let offY = (size.height - H * scale) / 2
        let src = NSImage(cgImage: cg, size: NSSize(width: W, height: H))

        for z in Zones.panels {
            let oldRect = NSRect(x: offX + z.oldX0 * W * scale, y: offY + z.oldY0 * H * scale,
                                 width: (z.oldX1 - z.oldX0) * W * scale,
                                 height: (z.oldY1 - z.oldY0) * H * scale)
            let newRect = NSRect(x: offX + z.newX0 * W * scale, y: offY + z.newY0 * H * scale,
                                 width: (z.newX1 - z.newX0) * W * scale,
                                 height: (z.newY1 - z.newY0) * H * scale)

            // 1) 旧框盖掉，换回壁纸自己的纸。
            //    往外多留 1.6% 的余量：旧框的边框和圆角阴影会略微溢出框线，
            //    留少了就会在原地留下一道残影。
            fillPaper(in: oldRect.insetBy(dx: -(0.016 * size.width), dy: -(0.016 * size.height)),
                      from: base, canvas: size)

            // 2) 旧框整块画面等比缩小，贴到新位置
            ctx.saveGraphicsState()
            ctx.imageInterpolation = .high
            let from = NSRect(x: z.oldX0 * W, y: z.oldY0 * H,
                              width: (z.oldX1 - z.oldX0) * W,
                              height: (z.oldY1 - z.oldY0) * H)
            src.draw(in: newRect, from: from, operation: .copy, fraction: 1)
            ctx.restoreGraphicsState()
        }
    }

    /// 上下渐隐的蒙版：纸边淡出，和壁纸原本的纸融在一起
    private static func featherMask(height: CGFloat, fade: CGFloat) -> CGImage? {
        let rows = max(8, Int(height.rounded()))
        let bytesPerRow = 2 * 4
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: 2, pixelsHigh: rows,
                                         bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB,
                                         bytesPerRow: bytesPerRow, bitsPerPixel: 32),
              let raw = rep.bitmapData else { return nil }
        let px = raw
        for y in 0..<rows {
            let d = min(y, rows - 1 - y)               // 上下对称
            var a: CGFloat = 1
            if CGFloat(d) < fade { a = CGFloat(d) / fade }
            let v = UInt8((max(0, min(1, a)) * 255).rounded())
            for x in 0..<2 {
                let i = y * bytesPerRow + x * 4
                px[i] = v; px[i + 1] = v; px[i + 2] = v; px[i + 3] = v   // 预乘
            }
        }
        return rep.cgImage
    }

    // MARK: - 版式计算

    static func layout(_ d: Daily, inner: CGFloat, maxHeight: CGFloat = .greatestFiniteMagnitude) -> L {
        var L = L()
        let titleFont = Paper.font(Paper.song, 38, bold: true)
        let dateFont = Paper.font(Paper.kai, 15)
        let labelFont = Paper.font(Paper.song, 14, bold: true)
        let todoFont = Paper.font(Paper.song, 20)
        let newsFont = Paper.font(Paper.song, 14)
        let quoteFont = Paper.font(Paper.kai, 18)

        L.title = Line.height(titleFont)
        L.date = Line.height(dateFont)

        // 报头
        var h: CGFloat = padTop + L.title + 10 + L.date + 18 + 1 + 24

        if !d.todos.isEmpty {
            L.todoLabel = Line.height(labelFont)
            h += L.todoLabel + 14
            for t in d.todos {
                let hh = Line.height(todoFont)
                if h + hh + 12 > maxHeight && !L.todos.isEmpty { break }
                L.todos.append((t, hh))
                h += hh + 12
            }
            h += 6
        }

        if !d.news.isEmpty {
            L.newsLabel = Line.height(labelFont)
            h += L.newsLabel + 14
            for n in d.news {
                // 标题与要点排得进一行就一行，排不下则要点折行
                let t = Line.fit(cleanTitle(n.title), font: newsFont, maxWidth: inner * 0.5, maxChars: 13)
                let tw = Line.width(t, font: newsFont)
                let bar = n.detail.isEmpty ? 0 : Line.width("｜", font: newsFont)
                let room = inner - 13 - tw - bar
                let lines: Int
                if n.detail.isEmpty { lines = 1 }
                else if Line.width(n.detail, font: newsFont) <= room { lines = 1 }
                else { lines = Line.wrap(n.detail, font: newsFont, maxWidth: room, maxLines: 2).count }
                let hh = Line.height(newsFont) * CGFloat(lines)
                if h + hh + newsLeading > maxHeight && !L.news.isEmpty { break }
                L.news.append((n, hh))
                h += hh + newsLeading
            }
            h += 6
        }

        if !d.quote.isEmpty {
            L.quoteLabel = Line.height(labelFont)
            h += L.quoteLabel + 12
            let qLines = Line.wrap(d.quote, font: quoteFont, maxWidth: inner - 14, maxLines: 2)
            L.quote = Line.height(quoteFont) * CGFloat(qLines.count)
            h += L.quote
        }

        h += padBottom
        L.height = h
        return L
    }

    static func dateLine(_ d: Daily) -> String {
        var s = d.date
        if !d.weather.isEmpty { s += "　·　" + d.weather }
        if d.pending > 0 { s += "　·　待办 \(d.pending) 项" }
        return s
    }

    // MARK: - 绘制

    static func draw(_ d: Daily, layout L: L, rect: NSRect, inner: CGFloat) {
        let titleFont = Paper.font(Paper.song, 38, bold: true)
        let dateFont = Paper.font(Paper.kai, 15)
        let labelFont = Paper.font(Paper.song, 14, bold: true)
        let todoFont = Paper.font(Paper.song, 20)
        let timeFont = Paper.font(Paper.song, 15.5, bold: true)
        let newsFont = Paper.font(Paper.song, 14)
        let quoteFont = Paper.font(Paper.kai, 18)
        let mottoFont = Paper.font(Paper.kai, 15)

        let x = rect.minX + padX
        let w = inner

        // 顶部光标：所有内容自上而下排布
        var y = rect.maxY - padTop

        // —— 版面预算：先算内容总高，超版就砍新闻，超出的空再匀给条目和段间距 ——
        let headH = L.title + 10 + L.date + 18 + 1 + 24
        let todoH = L.todos.isEmpty ? 0 : L.todoLabel + 14 + L.todos.reduce(0) { $0 + $1.1 + 12 }
        let quoteH = d.quote.isEmpty ? 0 : L.quoteLabel + 12 + L.quote
        // 底部留给「吉祥话」的空间：吉祥话本体 + 它上面的细线 + 与正文的间距
        let mottoReserve = 44 + Line.height(mottoFont) + 12 + 20

        var newsItems = L.news
        func totalHeight(count: Int, itemGap: CGFloat, gapHead: CGFloat, gapTodo: CGFloat, gapNews: CGFloat) -> CGFloat {
            var newsPart: CGFloat = 0
            if count > 0 {
                newsPart = L.newsLabel + 14
                for (i, e) in newsItems.prefix(count).enumerated() {
                    newsPart += e.1 + newsLeading + (i == count - 1 ? 0 : itemGap)
                }
            }
            return padTop + headH + gapHead + todoH + gapTodo
                 + newsPart + (count > 0 ? gapNews : 0) + quoteH + mottoReserve
        }

        // 1) 先按最紧凑的排法试：装不下就砍掉末尾的新闻
        while newsItems.count > 0,
              totalHeight(count: newsItems.count, itemGap: 0,
                          gapHead: gapAfterHead, gapTodo: gapAfterTodo, gapNews: gapAfterNews) > rect.height {
            newsItems.removeLast()
        }
        // 2) 有富余就先匀给新闻条目（每条之间最多再松 30）
        var slack = rect.height - totalHeight(count: newsItems.count, itemGap: 0,
                                              gapHead: gapAfterHead, gapTodo: gapAfterTodo, gapNews: gapAfterNews)
        var itemGap: CGFloat = 0
        if newsItems.count > 1 {
            let room = min(max(0, slack) * 0.60, CGFloat(newsItems.count - 1) * 30)
            itemGap = room / CGFloat(newsItems.count - 1)
        }
        slack = rect.height - totalHeight(count: newsItems.count, itemGap: itemGap,
                                          gapHead: gapAfterHead, gapTodo: gapAfterTodo, gapNews: gapAfterNews)
        // 3) 剩下的空匀给三处段间距
        let rest = max(0, slack)
        let gapHead = gapAfterHead + rest * 0.30
        let gapTodo = gapAfterTodo + rest * 0.35
        let gapNews = gapAfterNews + rest * 0.35

        // —— 报头 ——
        y -= L.title
        Line.drawCentered("今日日报", font: titleFont, color: Paper.ink,
                          inX: x, width: w, baseline: y + titleFont.ascender)
        y -= 10 + L.date
        Line.drawCentered(dateLine(d), font: dateFont, color: Paper.label,
                          inX: x, width: w, baseline: y + dateFont.ascender)
        // 报头下的通栏细线
        y -= 18
        let mast = NSBezierPath()
        mast.move(to: NSPoint(x: x, y: y))
        mast.line(to: NSPoint(x: x + w, y: y))
        Paper.rule.setStroke()
        mast.lineWidth = 1
        mast.stroke()
        y -= 24 + gapHead

        // —— 待办 ——
        if !d.todos.isEmpty {
            y -= L.todoLabel
            drawSectionLabel("待办", font: labelFont, baseline: y + labelFont.ascender, x: x, w: w)
            y -= 14
            for (t, hh) in L.todos {
                y -= hh
                let base = y + todoFont.ascender
                // 宋体墨迹整体浮在基线之上，勾选框要对齐墨迹中心
                drawCheckbox(x: x, y: base + todoFont.capHeight - 7, done: t.done)
                var tx = x + 22
                if !t.time.isEmpty {
                    let ts = Line.fit(t.time, font: timeFont, maxWidth: 70, maxChars: 5)
                    Line.draw(ts, font: timeFont, color: Paper.seal, x: tx, baseline: base)
                    tx += Line.width(ts, font: timeFont) + 12
                }
                let text = Line.fit(t.text, font: todoFont, maxWidth: x + w - tx, maxChars: 14)
                Line.draw(text, font: todoFont,
                          color: t.done ? Paper.inkFaint : Paper.inkSoft, x: tx, baseline: base)
                if t.done {
                    let lw = Line.width(text, font: todoFont)
                    let line = NSBezierPath()
                    let ly = base - 4
                    line.move(to: NSPoint(x: tx, y: ly))
                    line.line(to: NSPoint(x: tx + lw, y: ly))
                    Paper.inkFaint.setStroke()
                    line.lineWidth = 1
                    line.stroke()
                }
                y -= 12
            }
            y -= gapTodo
        }

        // —— 今日新闻 ——
        if !newsItems.isEmpty {
            y -= L.newsLabel
            drawSectionLabel("今日新闻", font: labelFont, baseline: y + labelFont.ascender, x: x, w: w)
            y -= 14
            for (i, entry) in newsItems.enumerated() {
                let (n, hh) = entry
                y -= hh
                let lh = Line.height(newsFont)
                // 基线规则：首行基线在槽顶下方一行，其余逐行下移
                let base = y + hh - lh + newsFont.ascender
                Line.draw("·", font: newsFont, color: Paper.seal, x: x, baseline: base)
                let tx0 = x + 13
                let t = Line.fit(cleanTitle(n.title), font: newsFont, maxWidth: w * 0.5, maxChars: 13)
                Line.draw(t, font: newsFont, color: Paper.ink, x: tx0, baseline: base)
                var px = tx0 + Line.width(t, font: newsFont)
                if !n.detail.isEmpty {
                    Line.draw("｜", font: newsFont, color: Paper.seal, x: px, baseline: base)
                    px += Line.width("｜", font: newsFont)
                    let avail = x + w - px
                    let detLines = Line.width(n.detail, font: newsFont) <= avail
                        ? [n.detail]
                        : Line.wrap(n.detail, font: newsFont, maxWidth: avail, maxLines: 2)
                    for (k, ln) in detLines.enumerated() {
                        Line.draw(ln, font: newsFont, color: Paper.inkSoft,
                                  x: k == 0 ? px : tx0, baseline: base - CGFloat(k) * lh)
                    }
                }
                y -= newsLeading + (i == newsItems.count - 1 ? 0 : itemGap)
            }
            y -= gapNews
        }

        // —— 一句话 ——
        if !d.quote.isEmpty {
            y -= L.quoteLabel
            drawSectionLabel("一句话", font: labelFont, baseline: y + labelFont.ascender, x: x, w: w)
            y -= 12
            let qLines = Line.wrap(d.quote, font: quoteFont, maxWidth: w - 14, maxLines: 2)
            let lh = Line.height(quoteFont)
            y -= lh * CGFloat(qLines.count)
            let base = y + lh * CGFloat(qLines.count) - lh + quoteFont.ascender
            let bar = NSBezierPath()
            bar.move(to: NSPoint(x: x, y: base - 3))
            bar.line(to: NSPoint(x: x, y: base + quoteFont.capHeight + 3))
            Paper.seal.setStroke()
            bar.lineWidth = 2.5
            bar.lineCapStyle = .round
            bar.stroke()
            for (i, ln) in qLines.enumerated() {
                Line.draw(ln, font: quoteFont, color: Paper.blue,
                          x: x + 12, baseline: base - CGFloat(i) * lh)
            }
        }

        // —— 底部收尾：沿用壁纸的吉祥话 ——
        let motto = "所愿皆所得　·　所求皆所愿"
        let my = rect.minY + 44
        let mottoRule = NSBezierPath()
        mottoRule.move(to: NSPoint(x: x, y: my + Line.height(mottoFont) + 12))
        mottoRule.line(to: NSPoint(x: x + w, y: my + Line.height(mottoFont) + 12))
        Paper.rule.setStroke()
        mottoRule.lineWidth = 1
        mottoRule.stroke()
        Line.drawCentered(motto, font: mottoFont, color: Paper.blue,
                          inX: x, width: w, baseline: my + mottoFont.ascender)

        // —— 右上角朱红印章 ——
        drawDaySeal(in: rect, day: dayNumber(d.date))
    }

    /// 报纸栏线：小节标题 + 延伸到右缘的细线
    static func drawSectionLabel(_ s: String, font: NSFont, baseline: CGFloat, x: CGFloat, w: CGFloat) {
        let tw = Line.width(s, font: font)
        Line.draw(s, font: font, color: Paper.ink, x: x, baseline: baseline)
        let line = NSBezierPath()
        let ly = baseline + font.capHeight - 2
        line.move(to: NSPoint(x: x + tw + 10, y: ly))
        line.line(to: NSPoint(x: x + w, y: ly))
        Paper.rule.setStroke()
        line.lineWidth = 1
        line.stroke()
    }

    static func drawCheckbox(x: CGFloat, y: CGFloat, done: Bool) {
        let s: CGFloat = 14
        let r = NSRect(x: x, y: y, width: s, height: s)
        let path = NSBezierPath(roundedRect: r, xRadius: 2.5, yRadius: 2.5)
        if done {
            Paper.seal.setStroke()
            path.lineWidth = 1.4
            path.stroke()
            let check = NSBezierPath()
            check.move(to: NSPoint(x: r.minX + 3, y: r.midY + 0.5))
            check.line(to: NSPoint(x: r.minX + 5.6, y: r.minY + 3.2))
            check.line(to: NSPoint(x: r.minX + 11, y: r.maxY - 2.5))
            Paper.seal.setStroke()
            check.lineWidth = 1.6
            check.lineCapStyle = .round
            check.stroke()
        } else {
            Paper.inkFaint.setStroke()
            path.lineWidth = 1.1
            path.stroke()
        }
    }

    /// 右上角朱红日戳：正方印 + 内白文细线，像一枚印章而不是按钮
    static func drawDaySeal(in rect: NSRect, day: String) {
        guard let ctx = NSGraphicsContext.current else { return }
        let side: CGFloat = 38
        let sealRect = NSRect(x: rect.maxX - side - 22, y: rect.maxY - side - 16, width: side, height: side)
        ctx.saveGraphicsState()
        let t = NSAffineTransform()
        t.translateX(by: sealRect.midX, yBy: sealRect.midY)
        t.rotate(byRadians: -0.045)
        t.translateX(by: -sealRect.midX, yBy: -sealRect.midY)
        t.concat()

        Paper.seal.setFill()
        NSBezierPath(rect: sealRect).fill()

        // 内白文细线（印章的双边）
        let inner = sealRect.insetBy(dx: 3.5, dy: 3.5)
        let frame = NSBezierPath(rect: inner)
        NSColor(srgbRed: 0.973, green: 0.937, blue: 0.902, alpha: 0.85).setStroke()
        frame.lineWidth = 1
        frame.stroke()

        let f = Paper.font(Paper.song, 17, bold: true)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: f,
            .foregroundColor: NSColor(srgbRed: 0.973, green: 0.937, blue: 0.902, alpha: 1),
            .paragraphStyle: para
        ]
        NSAttributedString(string: day, attributes: attrs)
            .draw(in: NSRect(x: sealRect.minX, y: sealRect.minY + 6, width: sealRect.width, height: sealRect.height - 10))
        ctx.restoreGraphicsState()
    }

    /// 从日期里取出「日」
    static func dayNumber(_ date: String) -> String {
        let parts = date.split(separator: "-")
        guard parts.count >= 3 else { return "日" }
        return String(String(parts[2]).prefix(2))
    }
}
