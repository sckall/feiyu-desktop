#!/usr/bin/env python3
"""DesktopDaily 日报更新器

  1) 抓取新闻源（少数派 / IT之家 / 36氪），解析标题
  2) 调用 OpenAI 兼容的 LLM，把「新闻 + 原有待办」重写成日报栏格式
  3) 写回 日报.md，渲染器会自动刷新桌面壁纸

用法：
  python3 update_daily.py                 # 需要配置 API 环境变量
  python3 update_daily.py --no-llm        # 只抓新闻标题，不做 AI 改写
  python3 update_daily.py --dry-run       # 只打印结果，不写文件

环境变量（OpenAI 兼容接口）：
  DD_BASE_URL   例：https://api.minimax.chat/v1
  DD_API_KEY
  DD_MODEL      例：MiniMax-M2 / claude-sonnet-4 / deepseek-chat
"""

import argparse
import datetime
import json
import os
import re
import sys
import shutil
import subprocess
import urllib.parse
import urllib.request
import urllib.error
import xml.etree.ElementTree as ET
from pathlib import Path

def find_run_dir() -> Path:
    """定位运行目录（daily.md / wallpaper.png 所在处）

    优先用环境变量 DD_RUN_DIR（由 app 调用时传入），否则按脚本位置推断：
    - 脚本在运行目录里（DesktopDaily/）→ 就是它自己所在目录
    - 脚本在源码目录里（桌面日报/）→ 上一级的 DesktopDaily/
    """
    env = os.environ.get("DD_RUN_DIR")
    if env:
        return Path(env)
    here = Path(__file__).resolve().parent
    if (here / "桌面日报.app").exists() or (here / "wallpaper.png").exists():
        return here
    return here.parent / "DesktopDaily"


DAILY_MD = find_run_dir() / "daily.md"

FEEDS = [
    ("IT之家", "https://www.ithome.com/rss/"),
    ("钛媒体", "https://www.tmtpost.com/rss.xml"),
    ("Solidot", "https://www.solidot.org/index.rss"),
    ("少数派", "https://sspai.com/feed"),
]

UA = {"User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) DesktopDaily/1.0"}


def fetch(url: str, timeout: int = 12) -> str:
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read().decode("utf-8", errors="ignore")


def parse_feed(url: str, limit: int = 8) -> list:
    """尽量兼容 RSS 2.0 / Atom"""
    try:
        raw = fetch(url)
    except Exception as e:
        print(f"  ! 抓取失败 {url}: {e}", file=sys.stderr)
        return []
    try:
        root = ET.fromstring(raw)
    except ET.ParseError:
        titles = re.findall(r"<title[^>]*>(.*?)</title>", raw, re.S)
        out = []
        for t in titles[1:limit + 1]:
            t = re.sub(r"<!\[CDATA\[(.*?)\]\]>", r"\1", t, flags=re.S)
            t = re.sub(r"<[^>]+>", "", t).strip()
            if t:
                out.append((t, ""))
        return out

    result = []
    for item in root.iter():
        if item.tag.split("}")[-1] not in ("entry", "item"):
            continue
        title = (item.findtext("{*}title") or "").strip()
        if not title:
            continue
        link = ""
        for node in item.findall("{*}link"):
            if node.get("rel", "alternate") != "alternate":
                continue
            value = (node.get("href") or node.text or "").strip()
            if not value:
                continue
            try:
                target = urllib.parse.urljoin(url, value)
                parts = urllib.parse.urlsplit(target)
                if parts.scheme in ("https", "http") and parts.hostname and parts.username is None:
                    link = urllib.parse.quote(target, safe=":/?#@!$&'*+,;=%~-._")
                    break
            except ValueError:
                continue
        result.append((title, link))
        if len(result) >= limit:
            break
    return result


def collect_news(per_feed: int = 6) -> list:
    news = []
    for name, url in FEEDS:
        for title, link in parse_feed(url, per_feed):
            t = re.sub(r"\s+", " ", title).strip()
            if t:
                news.append((f"{name} · {t}", link))
    return news


def numbered(news):
    return [f"- [N{i}] {title}" for i, (title, _) in enumerate(news, 1)]


def attach_sources(body, news):
    """Only use links from the feed, even if the model rewrites or reorders titles."""
    output = []
    in_news = False
    for line in body.splitlines():
        if line.strip().startswith("## "):
            in_news = "新闻" in line or "news" in line.lower()
        if in_news and re.match(r"^\s*[-*] ", line):
            m = re.match(r"^\s*[-*] (?:\[N(\d{1,5})\]\s*)?(.+)$", line)
            if m:
                idx = int(m[1] or 0)
                label = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", m[2]).strip()
                href = news[idx-1][1] if 1 <= idx <= len(news) else ""
                line = f"- [{label}]({href})" if href else f"- {label}"
        output.append(line)
    return "\n".join(output)


def read_current() -> str:
    try:
        return DAILY_MD.read_text(encoding="utf-8")
    except Exception:
        return ""


def keep_todos(current: str) -> str:
    """把原有待办区块原样抽出，交给 AI 保留/整理"""
    lines = current.splitlines()
    out, grab = [], False
    for ln in lines:
        if ln.strip().startswith("## "):
            grab = "待办" in ln
        if grab:
            out.append(ln)
    return "\n".join(out)


def build_prompt(news_lines: list, todos_block: str, today: str) -> str:
    news = "\n".join(news_lines)
    return f"""你是桌面日报栏的内容编辑。今天是 {today}。

请根据下面的原始新闻标题，写出一份放在桌面壁纸上的「日报」，格式必须严格遵守：

# {today}
## 待办
- [ ] 09:30 事项            # 未完成，保留 HH:MM 时间
- [x] 08:00 已完成的事        # 已完成
## 今日新闻
- [N1] 标题｜要点            # 7 条；标题≤10字，｜后要点≤14字，必须能排在一行
## 一句话
今天最该关注的一件事（不超过 22 个字）

要求：
1. 只输出上面这四个区块的 Markdown，不要任何解释、不要代码块围栏。
2. 待办部分要**保留原有的全部条目**（不要丢、可以调整顺序或补充时间），原待办如下：
{todos_block if todos_block.strip() else "（暂无）"}
3. 新闻只从下面的原始标题里挑选并改写。每条保留对应原始编号 [N数字]，即使重排也不重新编号，不输出网址。
{news}
4. 「一句话」要具体，不要空话。
5. 新闻每条必须控制在「标题≤10字｜要点≤14字」，超长就换更短的表述，不要截断号。
6. 今日新闻给足 7 条，挑最有代表性的，宁可少说一句废话也不要凑数。

原始新闻标题：
{news}
"""


def call_llm(prompt: str) -> str:
    base = os.environ.get("DD_BASE_URL", "").rstrip("/")
    key = os.environ.get("DD_API_KEY", "")
    model = os.environ.get("DD_MODEL", "")
    if not (base and key and model):
        raise RuntimeError("缺少 DD_BASE_URL / DD_API_KEY / DD_MODEL 环境变量")

    payload = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "temperature": 0.4,
    }
    req = urllib.request.Request(
        f"{base}/chat/completions",
        data=json.dumps(payload).encode("utf-8"),
        headers={**UA, "Content-Type": "application/json", "Authorization": f"Bearer {key}"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=90) as r:
        data = json.loads(r.read().decode("utf-8"))
    return data["choices"][0]["message"]["content"].strip()


def find_claude() -> str:
    """launchd 后台环境的 PATH 很短，要自己找 claude 在哪"""
    env_path = os.environ.get("PATH", "")
    found = shutil.which("claude", path=env_path) if env_path else None
    if found:
        return found
    for p in [os.path.expanduser("~/.npm-global/bin/claude"),
              os.path.expanduser("~/.local/bin/claude"),
              "/usr/local/bin/claude",
              "/opt/homebrew/bin/claude"]:
        if os.path.isfile(p) and os.access(p, os.X_OK):
            return p
    raise RuntimeError("找不到 claude 命令")


def call_claude(prompt: str) -> str:
    """用本机已登录的 Claude Code 做改写，不需要额外 API key"""
    exe = find_claude()
    proc = subprocess.run([exe, "-p", prompt], capture_output=True, text=True, timeout=240)
    if proc.returncode != 0:
        raise RuntimeError(f"claude 退出码 {proc.returncode}: {proc.stderr[-300:]}")
    return proc.stdout.strip()


def strip_fences(text: str) -> str:
    text = re.sub(r"^```[a-zA-Z]*\n", "", text.strip())
    text = re.sub(r"\n```$", "", text)
    return text.strip()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--no-llm", action="store_true", help="只抓新闻，不调用大模型")
    ap.add_argument("--dry-run", action="store_true", help="只打印，不写文件")
    ap.add_argument("--api", action="store_true", help="强制用 OpenAI 兼容接口（需 DD_* 环境变量）")
    args = ap.parse_args()

    week = ["星期一", "星期二", "星期三", "星期四", "星期五", "星期六", "星期日"]
    today = datetime.date.today().strftime("%Y-%m-%d") + " " + week[datetime.date.today().weekday()]
    print(f"[{today}] 抓取新闻源…")
    news = collect_news()
    news_lines = numbered(news)
    print(f"  抓到 {len(news_lines)} 条原始标题")
    if not news_lines:
        print("  ! 没有抓到新闻，保留当前日报", file=sys.stderr)
        return

    current = read_current()
    todos = keep_todos(current)

    if args.no_llm:
        body = f"# {today}\n## 待办\n" + (todos.replace("## 待办", "").strip() or "- [ ] 暂无") \
               + "\n## 今日新闻\n" + "\n".join(news_lines[:10]) \
               + f"\n## 一句话\n{len(news_lines)} 条科技资讯已更新"
    else:
        prompt = build_prompt(news_lines, todos, today)
        backend = "claude"
        if os.environ.get("DD_BASE_URL") and os.environ.get("DD_API_KEY") and os.environ.get("DD_MODEL"):
            backend = "api"
        try:
            print(f"  调用 {'本机 Claude Code' if backend == 'claude' else os.environ.get('DD_MODEL')} 改写…")
            raw = call_llm(prompt) if backend == "api" else call_claude(prompt)
        except Exception as e:
            print(f"  ! 调用失败：{e}", file=sys.stderr)
            print("  改用原始标题兜底")
            raw = f"# {today}\n## 待办\n" + (todos.replace("## 待办", "").strip() or "- [ ] 暂无") \
                  + "\n## 今日新闻\n" + "\n".join(news_lines[:8])
        body = strip_fences(raw)

    body = attach_sources(body, news)
    if args.dry_run:
        print(body)
        return

    DAILY_MD.parent.mkdir(parents=True, exist_ok=True)
    DAILY_MD.write_text(body + "\n", encoding="utf-8")
    print(f"已写入 {DAILY_MD}")


if __name__ == "__main__":
    main()
