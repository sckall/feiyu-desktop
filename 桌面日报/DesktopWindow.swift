import SwiftUI
import Combine
import WebKit

private final class Report: ObservableObject {
    private let defaults = UserDefaults.standard
    @Published var enabled = UserDefaults.standard.object(forKey: "live.enabled") as? Bool ?? true
    @Published var position = UserDefaults.standard.string(forKey: "live.position") ?? "中间"
    @Published var news = UserDefaults.standard.object(forKey: "live.news") as? Bool ?? true
    @Published var quote = UserDefaults.standard.object(forKey: "live.quote") as? Bool ?? true
    @Published var daily = Daily()
    func persist() {
        defaults.set(enabled, forKey: "live.enabled")
        defaults.set(position, forKey: "live.position")
        defaults.set(news, forKey: "live.news")
        defaults.set(quote, forKey: "live.quote")
    }
    @Published var newTodo = ""
}

private struct NewsRow: View {
    let item: NewsItem
    var body: some View {
        Button {
            if let url = item.destination { NSWorkspace.shared.open(url) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).fontWeight(.medium).foregroundColor(.accentColor)
                    if !item.detail.isEmpty { Text(item.detail).foregroundColor(.secondary).font(.callout) }
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: item.source == nil ? "magnifyingglass" : "arrow.up.right")
                    .font(.caption).foregroundColor(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(item.source.map { "打开原文 · " + ($0.host ?? "") } ?? "没有原文链接，搜索相关新闻")
        .accessibilityLabel((item.source == nil ? "搜索新闻 " : "打开原文 ") + item.title)
    }
}

private struct ReportView: View {
    @ObservedObject var report: Report
    let wallpaper: Bool
    let configure: () -> Void
    let add: (String) -> Bool
    let edit: () -> Void
    private func submit() {
        if add(report.newTodo) { report.newTodo = "" }
    }
    let toggle: (Todo) -> Void
    let ask: (String) -> Void
    var daily: Daily { report.daily }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                if !wallpaper {
                    Text("智能壁纸").font(.headline)
                    Toggle("常驻桌面", isOn: $report.enabled).toggleStyle(.switch)
                    Picker("显示位置", selection: $report.position) {
                        ForEach(["左侧", "中间", "右侧"], id: \.self) { Text($0) }
                    }.pickerStyle(.segmented)
                    HStack {
                        Toggle("新闻", isOn: $report.news)
                        Toggle("一句话", isOn: $report.quote)
                    }
                    Text("关闭此窗口后，蓝鲸回到桌面。").font(.caption).foregroundColor(.secondary)
                    Divider()
                }
                HStack {
                    Text("桌面日报").font(.title.bold())
                    Spacer()
                    Button("编辑", action: edit).buttonStyle(.link)
                    if wallpaper {
                        Button(action: configure) { Image(systemName: "gearshape") }.buttonStyle(.plain).help("智能壁纸设置与完整对话")
                    }
                }
                Text([daily.date, daily.weather].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                    .font(.callout).foregroundColor(.secondary)
                Divider()
                HStack {
                    Text("待办").font(.headline)
                    Spacer()
                    Text("\(daily.todos.count - daily.pending) / \(daily.todos.count)").monospacedDigit().foregroundColor(.secondary)
                }
                HStack {
                    TextField("添加待办，如 15:00 备课", text: $report.newTodo).textFieldStyle(.roundedBorder).onSubmit(submit)
                    Button(action: submit) { Image(systemName: "plus.circle.fill").font(.title3) }
                        .buttonStyle(.plain).foregroundColor(.blue).help("添加到当前日报")
                        .disabled(report.newTodo.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if daily.todos.isEmpty { Text("暂无待办").foregroundColor(.secondary) }
                ForEach(daily.todos, id: \.line) { todo in
                    HStack(alignment: .top, spacing: 8) {
                        Button { toggle(todo) } label: {
                            Image(systemName: todo.done ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 17)).foregroundColor(todo.done ? .green : .secondary)
                        }.buttonStyle(.plain).help(todo.done ? "取消完成" : "标记完成")
                        VStack(alignment: .leading, spacing: 3) {
                            if !todo.time.isEmpty { Text(todo.time).font(.caption.monospacedDigit()).foregroundColor(.blue) }
                            Text(todo.text).strikethrough(todo.done).foregroundColor(todo.done ? .secondary : .primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 2)
                        Button("问蓝鲸") { ask("帮我安排这项待办的具体步骤：" + todo.text) }.buttonStyle(.link).font(.caption)
                    }
                }
                if daily.pending > 0 {
                    Button("请蓝鲸安排待办") {
                        ask("请根据以下未完成的待办，建议顺序与时间安排。\n" + daily.todos.filter { !$0.done }.map { $0.time + " " + $0.text }.joined(separator: "\n"))
                    }.buttonStyle(.bordered).help("只填入输入框，确认后再发送")
                }
                if !daily.news.isEmpty && (!wallpaper || report.news) {
                    Divider()
                    Text("新闻").font(.headline)
                    ForEach(daily.news.indices, id: \.self) { i in
                        NewsRow(item: daily.news[i])
                    }
                }
                if !daily.quote.isEmpty && (!wallpaper || report.quote) {
                    Divider()
                    Text(daily.quote).foregroundColor(.secondary).lineSpacing(4).textSelection(.enabled)
                }
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }.background(wallpaper ? Color(red: 0.984, green: 0.962, blue: 0.926) : Color(nsColor: .controlBackgroundColor))
    }
}

private final class LivePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class DesktopWindow: NSObject, NSWindowDelegate, WKUIDelegate, WKNavigationDelegate, WKDownloadDelegate {
    private unowned let owner: AppDelegate
    private let report = Report()
    private var window: NSWindow?
    private var panel: LivePanel?
    // 桌面图标下方常驻一份不接收事件的底图。切换空间时不依赖前景窗口或 WebKit 及时合成。
    private var backing: NSWindow?
    private let assistantStill = NSImageView()
    private let reportStill = NSImageView()
    private weak var dailyView: NSView?
    private var snapshotWork: DispatchWorkItem?
    private let liveSlot = NSView()
    private let appSlot = NSView()
    private var compact = false
    private var observer: AnyCancellable?
    private var liveMode = false
    private var web: WKWebView!
    private var process: Process?
    private var input: Pipe?
    private var origin: URL?
    private var checking = false
    private let status = NSTextField(labelWithString: "正在连接本机助手…")

    init(owner: AppDelegate) { self.owner = owner }
    func refresh(_ daily: Daily) {
        report.daily = daily
        if panel != nil { queueReportSnapshot() }
    }

    private func reportView(_ wallpaper: Bool) -> NSView {
        NSHostingView(rootView: ReportView(report: report, wallpaper: wallpaper, configure: { [weak self] in
            self?.show()
        }, add: { [weak self] in self?.add($0) ?? false }, edit: { [weak self] in
            self?.owner.openDaily()
        }, toggle: { [weak self] in self?.toggle($0) }, ask: { [weak self] in self?.draft($0) }))
    }

    func toggleLive() { report.enabled.toggle() }

    private func makeWallpaper() {
        let p = LivePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.title = "智能壁纸"
        p.isReleasedWhenClosed = false
        p.animationBehavior = .none
        p.isRestorable = false
        p.isExcludedFromWindowsMenu = true
        p.hidesOnDeactivate = false
        p.isFloatingPanel = false
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.isMovable = false
        p.hasShadow = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.appearance = NSAppearance(named: .aqua)
        let root = p.contentView!
        root.wantsLayer = true
        root.layer?.cornerRadius = 16
        root.layer?.masksToBounds = true
        root.layer?.backgroundColor = NSColor(red: 0.984, green: 0.962, blue: 0.926, alpha: 1).cgColor
        let daily = reportView(true)
        let note = NSTextField(labelWithString: "蓝鲸正在 App 中")
        note.textColor = .secondaryLabelColor
        for v in [liveSlot, daily, note] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        root.addSubview(liveSlot, positioned: .above, relativeTo: note)
        NSLayoutConstraint.activate([
            liveSlot.leadingAnchor.constraint(equalTo: root.leadingAnchor), liveSlot.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            liveSlot.topAnchor.constraint(equalTo: root.topAnchor), liveSlot.heightAnchor.constraint(equalToConstant: 244),
            note.centerXAnchor.constraint(equalTo: liveSlot.centerXAnchor), note.centerYAnchor.constraint(equalTo: liveSlot.centerYAnchor),
            daily.topAnchor.constraint(equalTo: liveSlot.bottomAnchor), daily.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            daily.leadingAnchor.constraint(equalTo: root.leadingAnchor), daily.trailingAnchor.constraint(equalTo: root.trailingAnchor)
        ])
        panel = p
        dailyView = daily
        makeBacking()
        observer = Publishers.CombineLatest4(report.$enabled, report.$position, report.$news, report.$quote)
            .dropFirst().debounce(for: .milliseconds(80), scheduler: RunLoop.main).sink { [weak self] _ in
            guard let self, !self.checking else { return }
            self.report.persist()
            self.layoutWallpaper()
            self.queueReportSnapshot()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(layoutWallpaper), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        layoutWallpaper()
        NotificationCenter.default.addObserver(self, selector: #selector(scrollEnded(_:)), name: NSScrollView.didEndLiveScrollNotification, object: nil)
        queueReportSnapshot()
    }

    private func makeBacking() {
        let w = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 2)
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        w.animationBehavior = .none
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.isExcludedFromWindowsMenu = true
        w.hasShadow = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.isRestorable = false
        let root = w.contentView!
        root.wantsLayer = true
        root.layer?.cornerRadius = 16
        root.layer?.masksToBounds = true
        root.layer?.backgroundColor = NSColor(red: 0.984, green: 0.962, blue: 0.926, alpha: 1).cgColor
        for image in [assistantStill, reportStill] {
            image.imageScaling = .scaleAxesIndependently
            root.addSubview(image)
        }
        backing = w
    }

    @objc private func scrollEnded(_ event: Notification) {
        if let scroll = event.object as? NSScrollView, scroll.window === panel { queueReportSnapshot() }
    }

    private func queueReportSnapshot() {
        snapshotWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let view = self.dailyView, self.report.enabled || self.checking, self.report.newTodo.isEmpty else { return }
            view.layoutSubtreeIfNeeded()
            guard view.bounds.width > 0, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let image = NSImage(size: view.bounds.size)
            image.addRepresentation(bitmap)
            self.reportStill.image = image
        }
        snapshotWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    // 只缓存蓝鲸和通话按钮所在区域，不截取对话、输入框或设置。
    private func cacheHeader() {
        guard compact, assistantStill.image == nil else { return }
        web.callAsyncJavaScript("""
            const image = new Image(); image.src='/static/pet/idle-live.webp'; await image.decode();
            return document.body.classList.contains('wallpaper') && !call && !connecting && state==='idle';
            """, arguments: [:], in: nil, in: .page) { [weak self] result in
            guard let self, self.compact, (try? result.get() as? Bool) == true else { return }
            let config = WKSnapshotConfiguration()
            config.rect = NSRect(x: 0, y: 0, width: self.web.bounds.width, height: 128)
            self.web.takeSnapshot(with: config) { [weak self] image, _ in
                guard let self, self.compact else { return }
                self.assistantStill.image = image
            }
        }
    }

    @objc private func layoutWallpaper() {
        guard let panel, let screen = NSScreen.screens.first else { return }
        guard report.enabled || checking else {
            if panel.isVisible && compact { releaseMic() }
            backing?.orderOut(nil)
            panel.orderOut(nil)
            return
        }
        let area = screen.visibleFrame
        let width = min(370, max(310, screen.frame.width * 0.24))
        let x = report.position == "左侧" ? area.minX + 20 : report.position == "右侧" ? area.maxX - width - 20 : screen.frame.midX - width/2
        let height = min(area.height - 22, 850)
        let frame = NSRect(x: x, y: area.midY - height/2, width: width, height: height).integral
        if panel.frame != frame {
            backing?.setFrame(frame, display: false)
            assistantStill.frame = NSRect(x: 0, y: frame.height - 128, width: frame.width, height: 128)
            reportStill.frame = NSRect(x: 0, y: 0, width: frame.width, height: frame.height - 244)
            panel.setFrame(frame, display: true)
            queueReportSnapshot()
        }
        if !checking && backing?.isVisible == false { backing?.orderFrontRegardless() }
        if !checking && !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func moveAssistant(_ toWallpaper: Bool) {
        compact = toWallpaper
        let slot = compact ? liveSlot : appSlot
        slot.superview?.layoutSubtreeIfNeeded()
        if web.superview !== slot {
            web.removeFromSuperview()
            web.translatesAutoresizingMaskIntoConstraints = true
            web.autoresizingMask = [.width, .height]
            web.frame = slot.bounds
            slot.addSubview(web)
        }
        web.evaluateJavaScript("window.wallpaperMode?.(" + (compact ? "true" : "false") + ")")
    }

    func show(check: Bool = false, onWallpaper: Bool = false) {
        if onWallpaper { liveMode = true }
        checking = check
        refresh(check ? Daily.parse("# 测试日报\n## 待办\n- [ ] 离线验证\n## 今日新闻\n- 测试｜本机") : Daily.parse(owner.readDaily()))
        if window == nil {
            let config = WKWebViewConfiguration()
            config.mediaTypesRequiringUserActionForPlayback = []
            web = WKWebView(frame: .zero, configuration: config)
            web.uiDelegate = self
            web.navigationDelegate = self
            let sidebar = reportView(false)
            if liveMode { makeWallpaper() }
            let size = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1300, height: 830)
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: min(1400, size.width * 0.94), height: min(880, size.height * 0.91)),
                styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "智能桌面   ·   桌面日报与蓝鲸助手"
            w.minSize = NSSize(width: 1020, height: 590)
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            let root = w.contentView!
            for v in [sidebar, appSlot, status] as [NSView] {
                v.translatesAutoresizingMaskIntoConstraints = false
                root.addSubview(v)
            }
            NSLayoutConstraint.activate([
                sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor), sidebar.topAnchor.constraint(equalTo: root.topAnchor),
                sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor), sidebar.widthAnchor.constraint(equalToConstant: 300),
                appSlot.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor), appSlot.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                appSlot.topAnchor.constraint(equalTo: root.topAnchor), appSlot.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                status.centerXAnchor.constraint(equalTo: appSlot.centerXAnchor), status.centerYAnchor.constraint(equalTo: appSlot.centerYAnchor)
            ])
            window = w
        }
        moveAssistant(onWallpaper)
        if !check && !onWallpaper { window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
        if process == nil { start() }
        if check { DispatchQueue.main.asyncAfter(deadline: .now()+18) { print("桌面验证超时"); exit(1) } }
    }

    private func add(_ text: String) -> Bool {
        guard !checking, let md = try? String(contentsOf: Paths.dailyMD, encoding: .utf8),
              let next = TodoEditor.adding(text, to: md) else { return false }
        do {
            try next.write(to: Paths.dailyMD, atomically: true, encoding: .utf8)
            owner.renderAndApply()
            owner.rebuildTodoMenu()
            Reminder.shared.reschedule(Daily.parse(next), includeOverdue: !Dev.enabled)
            return true
        } catch {
            owner.showAlert("未能保存待办", error.localizedDescription)
            return false
        }
    }

    private func toggle(_ todo: Todo) {
        guard !checking else { return }
        let latest = Daily.parse(owner.readDaily())
        guard latest.todos.contains(where: { $0.line == todo.line && $0.text == todo.text && $0.time == todo.time && $0.done == todo.done }) else {
            refresh(latest)
            return
        }
        let item = NSMenuItem()
        item.representedObject = NSNumber(value: todo.line)
        owner.toggleTodo(item)
    }

    private func draft(_ text: String) {
        web.callAsyncJavaScript("return window.prepareDailyQuestion(text)", arguments: ["text": text], in: nil, in: .page) { [weak self] result in
            if (try? result.get() as? Bool) != true {
                self?.owner.showAlert("尚未填入待办", "请等助手就绪、结束通话、关闭弹窗并处理已有草稿后再试。")
            }
        }
    }

    private func start() {
        let p = Process(), output = Pipe(), control = Pipe()
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        if checking { env["BLUEWHALE_OFFLINE_TEST"] = "1" }
        let python = env["BLUEWHALE_PYTHON"] ?? Paths.dir.deletingLastPathComponent()
            .appendingPathComponent(".venv/bin/python").path
        p.environment = env
        p.currentDirectoryURL = Paths.assistantLauncher.deletingLastPathComponent()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = [FileManager.default.isExecutableFile(atPath: python) ? python : "python3", "-B", "desktop_host.py"]
        p.standardInput = control
        p.standardOutput = output
        input = control
        process = p
        status.isHidden = false
        status.stringValue = "正在连接本机助手…"
        p.terminationHandler = { [weak self] child in
            DispatchQueue.main.async {
                guard let self, self.process === child else { return }
                self.failed()
            }
        }
        do { try p.run() } catch { failed(); return }
        DispatchQueue.global().async { [weak self] in
            let data = output.fileHandleForReading.availableData
            let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                guard let self, self.process === p, let port = UInt16(line),
                      let url = URL(string: "http://127.0.0.1:\(port)/") else { return }
                self.origin = url
                self.web.load(URLRequest(url: url))
            }
        }
    }

    func stop() {
        input?.fileHandleForWriting.closeFile()
        input = nil
        process = nil
        origin = nil
    }
    private func failed() {
        stop()
        status.isHidden = false
        status.stringValue = "助手启动失败，请检查 Python 依赖后重新打开智能桌面。"
        if checking { print(status.stringValue); exit(1) }
    }
    func windowWillClose(_ notification: Notification) {
        releaseMic()
        if liveMode { moveAssistant(true); cacheHeader() }
    }
    private func releaseMic() {
        web.evaluateJavaScript("hangup()")
        web.setMicrophoneCaptureState(.none)
    }
    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        status.isHidden = true
        moveAssistant(compact)
        cacheHeader()
        guard checking else { return }
        let example = Daily.parse("## 新闻\n- [标题｜详情](https://example.org/news?a=1&b=2)\n- 旧闻｜相关\n- [无效](file:///tmp/example)").news
        guard example.count == 3, example[0].title == "标题", example[0].detail == "详情",
              example[0].destination?.absoluteString == "https://example.org/news?a=1&b=2",
              example[1].source == nil, example[1].destination?.host == "www.bing.com",
              example[2].source == nil else { exit(1) }
        print("新闻链接与搜索验证通过")
        view.callAsyncJavaScript("""
          for(let i=0;i<80 && !ready;i++) await new Promise(resolve=>setTimeout(resolve,100));
          if(!ready || settings.provider!=='offline' || stream || call) return false;
          if(!prepareDailyQuestion('离线验证') || q.value!=='离线验证' || turns.length) return false;
          if(prepareDailyQuestion('覆盖草稿')) return false;
          const pet=document.getElementById('pet-idle');
          for(let i=0;i<50 && !pet.videoWidth;i++) await new Promise(resolve=>setTimeout(resolve,100));
          hangup();
          if(document.body.classList.contains('wallpaper')){
            const box=q.getBoundingClientRect();
            const art = new Image();art.src="/static/pet/idle-live.webp"; await art.decode();
            await new Promise(resolve=>setTimeout(resolve,450));
            if(box.width<100 || box.bottom>innerHeight || innerHeight>250 || innerWidth<300) return false;
          }
          return !!navigator.mediaDevices?.getUserMedia && !stream && !call && pet.videoWidth>0 && document.body.scrollWidth<=innerWidth;
          """, arguments: [:], in: nil, in: .page) { result in
            let fixture = "## 待办\n- [ ] 同名\n\n## 今日新闻\n- 测试｜详情\n"
            let added = Daily.parse(TodoEditor.adding("15:00 同名", to: fixture) ?? "")
            guard added.pending == 2, added.todos.last?.time == "15:00", added.news.first?.detail == "详情",
                  TodoEditor.adding("内容\n## 其他", to: fixture) == nil else { exit(1) }
            print("桌面离线验证", result)
            guard (try? result.get() as? Bool) == true, self.report.daily.pending == 1 else { exit(1) }
            guard self.compact else { self.stop(); exit(0) }
            guard self.reportStill.image != nil, self.assistantStill.image != nil,
                  self.backing?.frame == self.panel?.frame, self.backing?.ignoresMouseEvents == true else {
                print("壁纸缓存检查失败", self.reportStill.image != nil, self.assistantStill.image != nil)
                exit(1)
            }
            print("壁纸底图与桌面层尺寸验证通过")
            view.takeSnapshot(with: nil) { image, _ in
                if let file = ProcessInfo.processInfo.environment["LIVE_TEST_PREVIEW"],
                   let data = image?.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) {
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
                    if let tiff = self.reportStill.image?.tiffRepresentation, let reportBitmap = NSBitmapImageRep(data: tiff) {
                        try? reportBitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file + ".report.png"))
                    }
                }
                self.moveAssistant(false)
                view.evaluateJavaScript("!document.body.classList.contains('wallpaper') && q.value==='离线验证'") { ok, _ in
                    guard ok as? Bool == true else { exit(1) }
                    self.moveAssistant(true)
                    view.evaluateJavaScript("document.body.classList.contains('wallpaper') && q.value==='离线验证' && !call && !stream") { returned, _ in
                        self.stop()
                        print("壁纸与 App 切换", returned as? Bool == true)
                        exit(returned as? Bool == true ? 0 : 1)
                    }
                }
            }
        }
    }
    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.shouldPerformDownload && action.request.url?.scheme == "blob" { decisionHandler(.download); return }
        decisionHandler(origin != nil && action.request.url == origin ? .allow : .cancel)
    }
    func webView(_ view: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "蓝鲸-通话记录.txt"
        completionHandler(panel.runModal() == .OK ? panel.url : nil)
    }
    func webView(_ view: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = "接通蓝鲸语音"
        alert.informativeText = message
        alert.addButton(withTitle: "接通")
        alert.addButton(withTitle: "取消")
        completionHandler(alert.runModal() == .alertFirstButtonReturn)
    }
}
