"""Run in this directory with python3 -B -m unittest test_news."""
import unittest
from unittest.mock import patch
import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "DesktopDaily"))
import update_daily as daily


class NewsTest(unittest.TestCase):
    def test_rss_atom_and_untrusted_links(self):
        rss = """<rss><channel>
        <item><title>甲</title><link>https://example.org/a?x=1&amp;y=2</link></item>
        <item><title>乙</title><link>file:///private/example</link></item>
        <item><title>丙</title><link>javascript:bad()</link></item>
        <item><title>丁</title></item></channel></rss>"""
        with patch.object(daily, 'fetch', return_value=rss):
            self.assertEqual(daily.parse_feed('https://example.org/feed'),
                             [('甲', 'https://example.org/a?x=1&y=2'), ('乙', ''), ('丙', ''), ('丁', '')])
        atom = """<feed xmlns="http://www.w3.org/2005/Atom"><entry><title>甲</title>
        <link rel="self" href="/feed" /><link rel="alternate" href="/news(1)"/></entry></feed>"""
        with patch.object(daily, 'fetch', return_value=atom):
            self.assertEqual(daily.parse_feed('https://example.org/feed'),
                             [('甲', 'https://example.org/news%281%29')])

    def test_order_and_missing_source(self):
        news = [('甲', 'https://a.example.org'), ('乙', 'https://b.example.org')]
        text = '## 待办\n- [ ] 任务\n## 今日新闻\n- [N2] 乙｜详情\n- [N1] 甲\n- [N3] 丙\n- [丁](https://wrong.example)\n## 一句话\n原样'
        self.assertEqual(daily.attach_sources(text, news),
                         '## 待办\n- [ ] 任务\n## 今日新闻\n- [乙｜详情](https://b.example.org)\n- [甲](https://a.example.org)\n- 丙\n- 丁\n## 一句话\n原样')
        self.assertEqual(daily.attach_sources('## 新闻\n'+'\n'.join(daily.numbered(news)),news),
                         '## 新闻\n- [甲](https://a.example.org)\n- [乙](https://b.example.org)')
