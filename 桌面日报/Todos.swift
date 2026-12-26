// Todos.swift — 待办的勾选写回、到点提醒、开发模式开关
//
// 这一层刻意「不产生任何屏幕上的界面」：
//   呈现  = 壁纸（印在纸上）
//   交互  = 菜单栏（勾选、查看）
//   提醒  = 系统通知中心（到点弹一条横幅）
// 三样都不画卡片、不加边框，跟你原来那句「不要卡片、边框改为无色」是一致的。

import AppKit
import Foundation
import UserNotifications

// MARK: - 开发模式

enum Dev {
    /// 启动参数带 `--dev` 就是开发模式。
    /// 开发模式里：不改壁纸、不重新贴壁纸、不跑 07:00 更新、不开吸附。
    /// 这样开发期间不会再次弄乱你的桌面。
    static let enabled = CommandLine.arguments.contains("--dev")

    /// 开发模式的预览图放临时目录，不碰运行目录里的 wallpaper.png
    static var previewPNG: URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("desktop-daily-dev-preview.png")
    }
}

// MARK: - 勾选写回

enum TodoEditor {
    static func adding(_ value: String, to md: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.rangeOfCharacter(from: .newlines) == nil else { return nil }
        var lines = md.components(separatedBy: "\n")
        if let section = lines.firstIndex(where: {
            let t = $0.trimmingCharacters(in: .whitespaces).lowercased()
            return t.hasPrefix("## ") && (t.contains("待办") || t.contains("todo"))
        }) {
            let next = lines.indices.dropFirst(section + 1).first {
                lines[$0].trimmingCharacters(in: .whitespaces).hasPrefix("## ")
            } ?? lines.count
            var index = next
            while index > section + 1 && lines[index-1].trimmingCharacters(in: .whitespaces).isEmpty { index -= 1 }
            lines.insert("- [ ] " + text, at: index)
        } else {
            lines.append(contentsOf: ["## 待办", "- [ ] " + text, ""])
        }
        return lines.joined(separator: "\n")
    }

    /// 把 daily.md 第 `line` 行的勾选状态改成 `done`，写回文件。
    /// 用行号定位，不靠文本匹配——重名的待办也不会勾错。
    @discardableResult
    static func setDone(line: Int, done: Bool) -> Bool {
        guard let text = try? String(contentsOf: Paths.dailyMD, encoding: .utf8) else {
            Log.write("[桌面日报] 读不到 daily.md")
            return false
        }
        var lines = text.components(separatedBy: "\n")
        guard line >= 0, line < lines.count else { return false }

        let old = lines[line]
        var newLine = ""
        if done {
            guard let r = old.range(of: "[ ]") else { return false }
            newLine = old.replacingCharacters(in: r, with: "[x]")
        } else {
            guard let r = old.range(of: "[x]", options: .caseInsensitive) else { return false }
            newLine = old.replacingCharacters(in: r, with: "[ ]")
        }
        guard newLine != old else { return false }

        lines[line] = newLine
        do {
            try lines.joined(separator: "\n").write(to: Paths.dailyMD,
                                                     atomically: true,
                                                     encoding: .utf8)
            return true
        } catch {
            Log.write("[桌面日报] 写回 daily.md 失败：\(error.localizedDescription)")
            return false
        }
    }
}

// MARK: - 到点提醒

final class Reminder: NSObject {
    static let shared = Reminder()
    static let didTap = Notification.Name("DesktopDailyReminderTapped")

    /// 系统通知必须在 .app bundle 里用：裸可执行文件调用
    /// UNUserNotificationCenter.current() 会直接抛异常崩掉
    /// （bundleProxyForCurrentProcess is nil）。
    static var canUseNotifications: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    private lazy var center: UNUserNotificationCenter = UNUserNotificationCenter.current()
    private let prefix = "dd.todo."

    private override init() {
        super.init()
        guard Reminder.canUseNotifications else {
            Log.write("[桌面日报] 不在 .app bundle 里，提醒功能跳过")
            return
        }
        center.delegate = self
    }

    /// 按今天的待办重排提醒。已经排过的先撤掉再排，避免重复。
    /// `includeOverdue` 关掉时不排「已超时」汇总（开发模式用，免得打扰）。
    func reschedule(_ daily: Daily, now: Date = Date(), includeOverdue: Bool = true) {
        guard Reminder.canUseNotifications else { return }
        center.removeAllPendingNotificationRequests()

        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: now)
        var overdue: [Todo] = []
        var scheduled = 0

        for t in daily.todos where !t.done {
            guard !t.time.isEmpty, let hm = parseHM(t.time) else { continue }
            guard let fire = cal.date(bySettingHour: hm.hour, minute: hm.minute,
                                      second: 0, of: startOfToday) else { continue }
            if fire <= now {
                overdue.append(t)
                continue
            }
            let content = UNMutableNotificationContent()
            content.title = "该做了：\(t.text)"
            content.body = t.time
            content.sound = .default

            var comps = DateComponents()
            comps.hour = hm.hour
            comps.minute = hm.minute
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            center.add(UNNotificationRequest(identifier: prefix + "line\(t.line)",
                                             content: content,
                                             trigger: trigger))
            scheduled += 1
        }

        // 已经过点的，5 分钟后汇总提醒一次（每天最多一次）
        if includeOverdue && !overdue.isEmpty {
            let content = UNMutableNotificationContent()
            content.title = "有 \(overdue.count) 项待办已超时"
            content.body = overdue.map { $0.time.isEmpty ? $0.text : "\($0.time)  \($0.text)" }
                .joined(separator: "\n")
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 300, repeats: false)
            center.add(UNNotificationRequest(identifier: prefix + "overdue",
                                             content: content,
                                             trigger: trigger))
        }
        Log.write("[桌面日报] 提醒已排期：定时 \(scheduled) 条，逾期 \(overdue.count) 条")
    }

    private func parseHM(_ s: String) -> (hour: Int, minute: Int)? {
        let parts = s.split(separator: ":")
        guard parts.count == 2,
              let h = Int(parts[0]), let m = Int(parts[1]),
              (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return (h, m)
    }

    /// 把已排期的提醒写进日志，用来确认排期真的生效了
    func logPending() {
        guard Reminder.canUseNotifications else { return }
        center.getPendingNotificationRequests { reqs in
            var s = "[桌面日报] 已排期提醒 \(reqs.count) 条"
            for r in reqs {
                let when = r.trigger.map { "\($0)" } ?? "?"
                s += "\n    \(r.identifier) · \(r.content.title) · \(when)"
            }
            Log.write(s)
        }
    }

    /// 把已经投递出去的通知写进日志，用来确认提醒真的送到了
    func logDelivered() {
        guard Reminder.canUseNotifications else { return }
        center.getDeliveredNotifications { notes in
            var s = "[桌面日报] 已投递通知 \(notes.count) 条"
            for n in notes {
                s += "\n    \(n.request.identifier) · \(n.request.content.title)"
            }
            Log.write(s)
        }
    }

    /// 开发模式专用：20 秒后弹一条测试通知，确认「到点提醒」这条通路真的通
    func scheduleSelfTest(after seconds: TimeInterval = 20) {
        guard Reminder.canUseNotifications else { return }
        let content = UNMutableNotificationContent()
        content.title = "桌面日报 · 提醒通路测试"
        content.body = "这条是开发模式的测试提醒；正式版到点才发。"
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        center.add(UNNotificationRequest(identifier: prefix + "selftest",
                                         content: content,
                                         trigger: trigger))
    }
}

// MARK: - 通知回调

extension Reminder: UNUserNotificationCenterDelegate {
    /// 常驻进程（LSUIElement）也要把横幅显示出来
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                 willPresent notification: UNNotification,
                                 withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    /// 点通知 → 激活 app，让用户直接看到菜单
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                 didReceive response: UNNotificationResponse,
                                 withCompletionHandler completionHandler: @escaping () -> Void) {
        NSApp.activate(ignoringOtherApps: true)
        NotificationCenter.default.post(name: Reminder.didTap, object: nil)
        completionHandler()
    }
}
