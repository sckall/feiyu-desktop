// Zones.swift — 壁纸上的分区（三个空面板）
//
// 《易经》壁纸本身预留了三个空面板当「分区」：常用软件 / 重要文件 / 正在進行。
// 原来这三个框占了画面一大半，桌面看起来空旷、呆板，所以这里把它们整体缩小，
// 给将来「自动吸附」的小挂件腾地方。
//
// 所有几何都是实测自壁纸原图（2560×1664），比例坐标、y 用左下原点（和画布一致）。
// 缩小方式不是重画，是把旧框连标题整块画面等比缩小贴回去——字体、边框、纸纹
// 一模一样，只是框变小了。

import AppKit

struct PanelZone {
    let title: String
    // 旧框
    let oldX0: CGFloat, oldX1: CGFloat, oldY0: CGFloat, oldY1: CGFloat
    // 缩小后的新框
    let newX0: CGFloat, newX1: CGFloat, newY0: CGFloat, newY1: CGFloat
}

enum Zones {
    /// 面板整体缩小的比例
    static let scale: CGFloat = 0.68

    /// 实测自原图的三个分区：
    ///   常用软件  x 0.0258–0.3695   y 0.0469–0.9567（左上到左下，占满左半屏）
    ///   重要文件  x 0.6270–0.9740   y 0.5553–0.9567（右上）
    ///   正在進行  x 0.6270–0.9740   y 0.0580–0.4712（右下）
    /// 缩小后统一 0.68 倍，并保持原来的对齐关系：
    ///   常用软件/重要文件 顶边与中栏齐平；正在進行 底边与中栏齐平
    static let panels: [PanelZone] = [
        PanelZone(title: "常用软件",
                  oldX0: 0.0258, oldX1: 0.3695, oldY0: 0.0469, oldY1: 0.9567,
                  newX0: 0.0258, newX1: 0.2595, newY0: 0.3381, newY1: 0.9567),
        PanelZone(title: "重要文件",
                  oldX0: 0.6270, oldX1: 0.9740, oldY0: 0.5553, oldY1: 0.9567,
                  newX0: 0.7379, newX1: 0.9740, newY0: 0.6837, newY1: 0.9567),
        PanelZone(title: "正在進行",
                  oldX0: 0.6270, oldX1: 0.9740, oldY0: 0.0580, oldY1: 0.4712,
                  newX0: 0.7379, newX1: 0.9740, newY0: 0.0580, newY1: 0.3390),
    ]

    /// 壁纸原图的像素尺寸（实测）
    static let baseSize = CGSize(width: 2560, height: 1664)

    /// 分区在某块屏幕上的位置（点，全局坐标，左下原点）
    ///
    /// 壁纸是按 aspect-fill 铺满屏幕的，所以分区坐标按同样规则换算：
    /// 原图比例坐标 → 原图像素 → 按 baseScale 缩到屏幕点 → 加屏幕原点。
    static func screenRects(on screenFrame: NSRect) -> [NSRect] {
        let scale = max(screenFrame.width / baseSize.width, screenFrame.height / baseSize.height)
        let offX = (screenFrame.width - baseSize.width * scale) / 2
        let offY = (screenFrame.height - baseSize.height * scale) / 2
        return panels.map { z in
            NSRect(x: screenFrame.minX + offX + z.newX0 * baseSize.width * scale,
                   y: screenFrame.minY + offY + z.newY0 * baseSize.height * scale,
                   width: (z.newX1 - z.newX0) * baseSize.width * scale,
                   height: (z.newY1 - z.newY0) * baseSize.height * scale)
        }
    }
}
