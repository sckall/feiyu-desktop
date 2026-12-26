import os, json, unittest
from unittest.mock import patch
os.environ["BLUEWHALE_OFFLINE_TEST"]="1"
import server, agent_bridge, agent_adapters

class AssistantTest(unittest.TestCase):
    def setUp(self):
        self.client=server.APP.test_client()
        self.host="http://127.0.0.1:18766"
        self.headers={"X-Defense-Token":server.TOKEN}
    def get(self,path,**kw):
        return self.client.get(path,base_url=self.host,**kw)
    def post(self,path,data,**kw):
        return self.client.post(path,base_url=self.host,json=data,headers=kw.pop("headers",self.headers),**kw)
    def test_entry(self):
        r=self.get("/")
        self.addCleanup(r.close)
        self.assertEqual(r.status_code,200)
        self.assertIn("智能桌面".encode(),r.data)
        self.assertNotIn("新年花展".encode(),r.data)
        s=self.get("/api/state").get_json()
        self.assertEqual(s["service"],"bluewhale-desktop-assistant")
        self.assertEqual(s["questions"],[])
        self.assertNotIn("key",s["settings"])
    def test_offline_and_no_course(self):
        with patch.object(server.requests,"post",side_effect=AssertionError("no network")):
            self.assertIn("蓝鲸",self.post("/api/answer",{"question":"你好"}).get_json()["answer"])
            r=self.post("/api/answer-stream",{"question":"花期调控数据"})
            events=[json.loads(x) for x in r.data.splitlines()]
            self.assertEqual(events[0]["sources"],[])
            self.assertTrue(any(x["type"]=="phrase" for x in events))
            self.assertEqual(events[-1]["type"],"done")
    def test_auth_and_origin(self):
        self.assertEqual(self.post("/api/answer",{"question":"你好"},headers={}).status_code,403)
        self.assertEqual(self.post("/api/answer",{"question":"你好"},headers={**self.headers,"Origin":"https://outside.example"}).status_code,403)
    def test_options_and_explicit_confirmation(self):
        opts=self.get("/api/agent/options",headers=self.headers).get_json()
        self.assertEqual({w["id"] for w in opts["workspaces"]},{"assistant","daily"})
        self.assertEqual(len(opts["backends"]),4)
        with patch.object(server.AGENT_MANAGER,"start",side_effect=AssertionError("not confirmed")):
            self.assertEqual(self.post("/api/agent/jobs",{"prompt":"test"}).status_code,400)
        self.assertEqual(self.get("/api/agent/jobs",headers=self.headers).get_json()["jobs"],[])
    def test_offline_guard(self):
        for route,data in [('settings',{'provider':'custom'}),('settings',{'tts':'minimax'}),
                           ('cc-switch',{}),('agent/jobs',{'confirmed':True}),
                           ('agent/followup',{'confirmed':True})]:
            with self.subTest(route=route):
                self.assertEqual(self.post('/api/'+route,data).status_code,403)
    def test_queue_simulated(self):
        m=agent_bridge.AgentManager(lambda:"fake-key")
        with patch.object(m,"_begin",side_effect=lambda j:m._update(j,status="running")):
            j=m.start("测试任务","assistant","gpt","read-only")
            self.assertEqual(j["status"],"running")
            nextj=m.followup(j["id"],"追加测试","append")
            self.assertEqual(nextj["status"],"pending")
            self.assertEqual(nextj["root_id"],j["root_id"])
            self.assertEqual(len(m.list()),2)
            self.assertEqual(m.cancel(j["id"])["status"],"cancelling")
            self.assertEqual(m.jobs[nextj["id"]]["status"],"cancelled")
    def test_general_model_payload(self):
        cfg={"base":"https://model.invalid/v1","provider":"custom","model":"fake","key":""}
        url,headers,payload,sources=server.model_request("hello",cfg,stream=True)
        self.assertEqual(sources,[])
        self.assertTrue(payload["stream"])
        self.assertNotIn("课程",payload["messages"][0]["content"])
        self.assertNotIn("Authorization",headers)

class DesktopToolTest(unittest.TestCase):
    def setUp(self):
        import tempfile
        from pathlib import Path
        from desktop_tools import DesktopTools
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base=Path(tmp.name)
        self.root=self.base/'Desktop'
        self.root.mkdir()
        self.tools=DesktopTools(self.root,self.base/'state')
        self.pic=self.root/'相片.JPG'
        self.pic.write_bytes(b'photo')
        (self.root/'课程.pdf').write_bytes(b'document')
        (self.root/'项目').mkdir()
        (self.root/'项目'/'子目录.png').touch()
        (self.root/'快捷.png').symlink_to(self.pic)
        for name in ['.私密.pdf','~$临时.docx','下载.crdownload','启动.command']:
            (self.root/name).touch()

    def test_preview_move_and_restart_undo(self):
        p=self.tools.preview('organize')
        self.assertEqual({x['name'] for x in p['items']},{'相片.JPG','课程.pdf'})
        self.assertFalse((self.root/'蓝鲸整理').exists())
        idx=next(i for i,x in enumerate(p['items']) if x['name']==self.pic.name)
        self.assertEqual(self.tools.apply(p['plan'],[idx])['moved'],1)
        self.assertTrue((self.root/'课程.pdf').exists())
        self.assertFalse(self.pic.exists())
        self.assertEqual((self.root/'蓝鲸整理/图片/相片.JPG').read_bytes(),b'photo')
        with self.assertRaises(ValueError):
            self.tools.apply(p['plan'],[idx])
        tools=type(self.tools)(self.root,self.base/'state')
        back=tools.preview('undo')
        self.assertEqual(tools.apply(back['plan'],[0])['moved'],1)
        self.assertEqual(self.pic.read_bytes(),b'photo')
        self.assertFalse(tools.preview('undo')['items'])

    def test_changed_and_conflicting_files(self):
        plan=self.tools.preview('organize','图片')
        self.pic.write_bytes(b'longer photo')
        self.assertEqual(self.tools.apply(plan['plan'],[0])['moved'],0)
        plan=self.tools.preview('organize','图片')
        folder=self.root/'蓝鲸整理/图片'
        folder.mkdir(parents=True)
        (folder/self.pic.name).write_bytes(b'original')
        self.assertEqual(self.tools.apply(plan['plan'],[0])['moved'],0)
        self.assertEqual((folder/self.pic.name).read_bytes(),b'original')
        self.assertTrue(self.pic.exists())

    def test_symlink_destination(self):
        p=self.tools.preview('organize','文档')
        (self.root/'蓝鲸整理').symlink_to(self.base)
        self.assertEqual(self.tools.apply(p['plan'],[0])['moved'],0)
        self.assertFalse((self.base/'文档').exists())

    def test_api_guards(self):
        client=server.APP.test_client()
        def post(action,body,headers=None):
            return client.post('/api/desktop/'+action,json=body,headers=headers if headers is not None else {'X-Defense-Token':server.TOKEN})
        self.assertEqual(post('organize',{}).status_code,403)
        with patch.object(server,'DESKTOP_TOOLS',self.tools):
            self.assertEqual(post('list',{},{}).status_code,403)
            self.assertEqual(post('remove',{}).status_code,400)
            p=post('organize',{'group':'图片'}).get_json()
            payload={'plan':p['plan'],'selected':[0]}
            self.assertEqual(post('apply',payload).status_code,400)
            self.assertEqual(post('apply',dict(payload,confirmed=True,selected=['../x'])).status_code,400)
            self.assertTrue(self.pic.exists())
            self.assertNotIn('stamp',str(p))

if __name__=="__main__":unittest.main()
