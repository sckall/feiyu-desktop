# 肥鱼桌面

在 macOS 桌面上放一只会动的蓝鲸。可以直接记待办、点新闻、发文字或发起语音通话，也可以先预览分类，再让它帮你整理桌面文件。

> **蓝色大肥鱼动画署名与使用限制**
>
> 动画引用自 [PC2005-cloud/dsh-pet](https://github.com/PC2005-cloud/dsh-pet) 0.4.7。角色原型“溟月”出自 B 站 @上善无形，DeepSeek 版女仆鲸鱼娘由 B 站 @ZipZipPipe 设计，非 DeepSeek 官方形象。原 WebM 与本项目转换的 WebP 动画遵循 [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/)，须署名、仅限非商业用途、相同方式共享。详见[素材清单与改动](蓝鲸AI助手/static/pet/ASSET-LICENSE.md)和[上游声明](https://github.com/PC2005-cloud/dsh-pet#许可)。

## 从源码运行

面向 macOS。验证环境为 Apple Silicon、macOS 26、Swift 命令行工具和 Python 3.12。需要 Xcode Command Line Tools、Python 3.12 和 ffmpeg。若使用 Homebrew，可用 `brew install python@3.12 ffmpeg` 安装后两项。

```bash
git clone https://github.com/sckall/feiyu-desktop.git
cd feiyu-desktop
python3.12 -m venv .venv
.venv/bin/python -m pip install -r 蓝鲸AI助手/requirements.txt
./桌面日报/build.sh --check
./启动智能桌面.command
```

如果只用文字、日报和文件整理，可将安装命令中的 `requirements.txt` 换成 `requirements-core.txt`，跳过语音识别依赖。以后可随时按完整命令补装。

首次构建生成本地签名的 `DesktopDaily/桌面日报.app`，仅在文件缺失时从示例创建 `daily.md` 和 `config.json`。请保留目录结构，应用需要同级项目里的 Python 服务和网页资源。修改 Swift 源码后先退出应用，重新构建。

启动脚本使用 `--dev`，默认在现有壁纸上显示可交互的桌面层，不改写系统壁纸、不自动整理、不安装开机任务、不定时调用 AI。菜单栏或日报齿轮可打开完整对话和设置。关闭窗口可回到桌面，退出 App 会停止本机服务。旧式静态壁纸功能会修改系统壁纸设置，默认不启用。

## 使用

- **日报**　直接添加和勾选待办，输入“15:00 备课”可指定时间。新闻右侧箭头打开原文，放大镜用默认浏览器搜索标题和要点。可先用 `.venv/bin/python DesktopDaily/update_daily.py --no-llm --dry-run` 联网预览订阅源，去掉 `--dry-run` 会写回日报。
- **桌面工具**　输入“帮我整理桌面”“查看桌面文件”或“撤销上次整理”。仅处理桌面顶层可识别的图片、文档、视频、音频和压缩包。逐项勾选并确认后才会移动到桌面下的“蓝鲸整理”。遇到同名目标或文件变化会跳过。操作记录保存在本机应用支持目录中。建议先用测试文件体验，云同步目录里的移动也会同步。
- **语音**　接通后才请求麦克风。转写使用本地 faster-whisper 模型，需自行准备模型目录并设置 `DEFENSE_WHISPER_MODEL` 或使用已有的本地模型缓存。没有模型仍可使用文字和桌面工具。系统配音需要 macOS 语音和 ffmpeg。
- **模型与隐私**　首次启动默认离线，仅有基础提示。通用问答需在设置中选择服务，填入自己的配置或主动关联 CC Switch。在线问答、配音和日报 AI 改写可能发送相应文字并产生费用。日报 AI 改写会包含原待办，启用前请确认内容合适。
- **电脑助手**　可选装 Codex、WorkBuddy、MiniMax Code 并自行登录。先选工作目录、权限和后端，再确认执行。目录选择不构成绝对隔离，操作前请核对任务，避免提交敏感内容。可从 PATH 查找 mcode，也可配置 `BLUEWHALE_MCODE_BIN`。第三方程序、模型权重及厂商 Logo 未随仓库发布。
- **仅使用浏览器**　运行 `./蓝鲸AI助手/启动蓝鲸AI助手.command`，默认监听本机 18766 端口。App 版本自行分配本机端口，无需另启浏览器服务。

## 目录与维护

| 位置 | 内容 |
| --- | --- |
| 桌面日报 | Swift 窗口、桌面层、提醒、渲染和构建脚本 |
| DesktopDaily | 新闻更新器、配置样例和日报样例 |
| 蓝鲸AI助手 | 本地 Flask 服务、对话页面、桌面工具、智能体适配器和动画 |
| PUBLIC_FILES | 发布白名单，每行一个相对路径 |

`./桌面日报/build.sh --check` 会编译并运行离线测试，包括临时目录内的文件操作、新闻解析及 WebKit 桌面视图检查。它不会接通真实麦克风、调用收费模型或启动智能体任务。

同步上游工作目录的修改时，只将白名单中的源码和可再分发素材合入本仓库，保留公开版的路径、构建和隐私设置。新增文件先审查来源并更新白名单。提交前使用 `git add --pathspec-from-file=PUBLIC_FILES`，检查 `git diff --cached`。请勿提交真实日报、模型配置、任务、日志、私有壁纸和构建产物。

## 许可范围

本仓库公开提供源码供查阅。原创代码尚未另行授予开源许可。上游软件 MIT 声明保存在[原许可文件](蓝鲸AI助手/static/pet/LICENSE)，仅适用于相应上游代码。角色和动画按上方列出的素材许可使用。
