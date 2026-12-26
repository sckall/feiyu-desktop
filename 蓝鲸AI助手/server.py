from pathlib import Path
from urllib.parse import urlsplit
import argparse, io, json, os, re, secrets, sqlite3, subprocess, tempfile, threading, time
from flask import Flask, request, jsonify, send_from_directory, send_file, Response, stream_with_context
import requests

ROOT=Path(__file__).resolve().parent
SERVICE_ID='bluewhale-desktop-assistant'
SERVICE_VERSION='1.0'
TEST_OFFLINE=os.environ.get('BLUEWHALE_OFFLINE_TEST')=='1'
APP=Flask(__name__,static_folder=str(ROOT/'static'),static_url_path='/static')
APP.config['MAX_CONTENT_LENGTH']=20*1024*1024
TOKEN=secrets.token_urlsafe(24)
CFG={'provider':'offline','base':'','model':'','key':'','tts':'local','ttsKey':'','ttsEndpoint':'https://api.minimaxi.com/v1/t2a_v2','ttsModel':'speech-02-turbo','voice':'male-qn-qingse','localVoice':'Tingting','speed':1.0}
LOCK=threading.Lock()
ASR_LOCK=threading.Lock()
asr=None
asr_path=None
ASR_ERROR=''
CC_LINK_PATH=ROOT/'cc-switch-link.json'
MINIMAX_BASE='https://api.minimaxi.com/v1'
MINIMAX_TTS=MINIMAX_BASE+'/t2a_v2'
CC_LINK_DEFAULT={'llm':False,'tts':False,'provider_id':'minimax-provider','app_type':'opencode','model':'MiniMax-M3.1-Flash','ttsModel':'speech-02-turbo','voice':'female-shaonv','speed':1.05}
CC_LINK=dict(CC_LINK_DEFAULT)
CC_LINK_ERROR=''
def read_cc_minimax():
    db=Path.home()/'.cc-switch/cc-switch.db'
    with sqlite3.connect(f'file:{db}?mode=ro',uri=True,timeout=3) as conn:
        row=conn.execute("SELECT name, settings_config FROM providers WHERE id=? AND app_type=?",
                         (CC_LINK_DEFAULT['provider_id'], CC_LINK_DEFAULT['app_type'])).fetchone()
    if not row or row[0]!='MiniMax': raise ValueError('未找到对应的 MiniMax 配置')
    cfg=json.loads(row[1]); opts=cfg.get('options',{})
    if str(opts.get('baseURL','')).rstrip('/')!=MINIMAX_BASE:raise ValueError('MiniMax 地址不是已确认的官方接口')
    key=opts.get('apiKey')
    if not isinstance(key,str) or not key.strip():raise ValueError('MiniMax 配置没有可用密钥')
    return key.strip()
def store_cc_link():
    # Store only an authority reference and public model settings, not the API key.
    path=CC_LINK_PATH.with_suffix('.tmp')
    path.write_text(json.dumps({k:CC_LINK[k] for k in CC_LINK_DEFAULT},ensure_ascii=False,indent=2)+'\n',encoding='utf8')
    os.replace(path,CC_LINK_PATH)
def apply_cc_link():
    global CC_LINK_ERROR
    if not (CC_LINK['llm'] or CC_LINK['tts']):return
    try:
        key=read_cc_minimax()
        if CC_LINK['llm']:
            CFG.update(provider='minimax',base=MINIMAX_BASE,model=CC_LINK['model'],key=key)
        if CC_LINK['tts']:
            CFG.update(tts='minimax',ttsEndpoint=MINIMAX_TTS,ttsKey=key,ttsModel=CC_LINK['ttsModel'],
                       voice=CC_LINK['voice'],speed=float(CC_LINK['speed']))
        CC_LINK_ERROR=''
    except Exception:
        CC_LINK_ERROR='未能读取 CC Switch 的 MiniMax 配置；本次使用离线模式。'
def load_cc_link():
    if not CC_LINK_PATH.is_file():return
    try:
        cfg=json.loads(CC_LINK_PATH.read_text(encoding='utf8'))
        for k in ('llm','tts','model','ttsModel','voice','speed'):
            if k in cfg:CC_LINK[k]=cfg[k]
        apply_cc_link()
    except Exception:
        pass
def path_for_asr():
    if os.environ.get('DEFENSE_WHISPER_MODEL'):
        p=Path(os.environ['DEFENSE_WHISPER_MODEL']).expanduser()
        return p if (p/'model.bin').is_file() else None
    dirs=[Path.home()/'.cache/huggingface/hub',Path.home()/'Library/Application Support/MinerUWorkbench/models/huggingface/hub']
    for variant in ('small','base','medium','tiny'):
        for d in dirs:
            for p in (d/f'models--Systran--faster-whisper-{variant}'/'snapshots').glob('*'):
                if (p/'model.bin').is_file() and (p/'tokenizer.json').is_file():
                    return p
    return None
def general_info():
    """No course profile or old conversation storage is read by the desktop assistant."""
    return {'title':'蓝鲸 · AI助手','version':SERVICE_VERSION,'entries':[]}
def offline_answer(question):
    if re.match(r'^(你好|您好|蓝鲸|嗨|谢谢)[！!。？?]*$',question.strip()):
        answer='你好呀！我是蓝鲸，智能桌面的语音助手。你可以和我聊天，也可以切到电脑助手模式，确认后交给后台智能体执行任务。'
    else:
        answer='当前未连接在线对话模型。你可以在设置中接入模型，或者切换电脑助手并确认一项任务。'
    return {'answer':answer,'sources':[],'mode':'offline'}
def endpoint(url, kind):
    u=urlsplit(url.strip())
    if u.username or u.password or u.fragment or not u.netloc or u.query:
        raise ValueError('地址不可包含账号、密码、查询参数或片段')
    if u.scheme!='https' and not (u.scheme=='http' and u.hostname in ('127.0.0.1','localhost','::1')):
        raise ValueError('远程 API 必须使用 HTTPS；本地 API 可使用 HTTP')
    return url.rstrip('/') if kind=='tts' else (url.rstrip('/') if url.rstrip('/').endswith('/chat/completions') else url.rstrip('/')+'/chat/completions')
def model_request(question, cfg, context='', stream=False):
    url=endpoint(cfg['base'],'llm')
    system='你是蓝鲸，智能桌面的语音对话前台。可以回答用户的普通问题或闲聊，简明口语化，最多120个汉字。电脑任务由独立后台智能体执行，你不能声称已执行任何电脑操作；需要执行任务时提示用户切到电脑助手并明确确认任务。不要输出思考或 Markdown。'
    messages=[{'role':'system','content':system}]
    if context: messages.append({'role':'user','content':'上一轮问题与回答（仅供理解追问）：'+context[:450]})
    messages.append({'role':'user','content':question})
    headers={'Content-Type':'application/json','Accept-Encoding':'identity'}
    if cfg['key']:headers['Authorization']='Bearer '+cfg['key']
    payload={'model':cfg['model'],'messages':messages,'stream':stream,'max_tokens':1000}
    if cfg['provider']=='minimax' and cfg['model'].startswith(('MiniMax-M3.1','MiniMax-M4')):
        payload['reasoning_effort']='low'
    return url,headers,payload,[]
def model_reply(question, cfg, context=''):
    url,headers,payload,sources=model_request(question,cfg,context)
    response=requests.post(url,headers=headers,json=payload,timeout=(5,22),allow_redirects=False)
    if response.status_code!=200:raise RuntimeError('模型接口 HTTP '+str(response.status_code))
    body=response.json()
    ans=body['choices'][0]['message'].get('content') or ''
    if isinstance(ans,list): ans=''.join(x.get('text','') for x in ans if isinstance(x,dict))
    ans=re.sub(r'<think>.*?</think>','',ans,flags=re.S).strip()
    ans=re.sub(r'\[\d{1,2}\]','',ans).replace('**','').replace('###','').strip()
    if not ans or len(ans)>220:raise RuntimeError('模型返回空白或超长回答')
    # Explicit source listing is a retrieval trace, not claiming model quotation.
    return {'answer':ans,'sources':[e['source'] for score,e in sources if score>=3.5][:3],'mode':'llm'}
def get_cfg():
    with LOCK:return dict(CFG)
def get_asr():
    global asr,asr_path
    if asr is None:
        from faster_whisper import WhisperModel
        p=path_for_asr()
        if p is None:raise RuntimeError('本机未检测到完整的 Whisper 模型；请使用文字提问，或配置本地模型路径。')
        asr=WhisperModel(str(p),device='cpu',compute_type='int8',cpu_threads=4,local_files_only=True)
        asr_path=p
    return asr
def transcribe(path):
    with ASR_LOCK:
        model=get_asr()
        segments,info=model.transcribe(str(path),language='zh',beam_size=3,vad_filter=True,condition_on_previous_text=False,initial_prompt='蓝鲸，智能桌面，语音助手，电脑任务，智能体，Codex，WorkBuddy，MiniMax。')
        return ''.join(s.text for s in segments).strip()
def local_speech(text,cfg):
    with tempfile.TemporaryDirectory(prefix='fish-tts-') as td:
        a=Path(td)/'voice.aiff'; b=Path(td)/'voice.mp3'; speed=cfg['speed']
        subprocess.run(['/usr/bin/say','-v',cfg['localVoice'],'-r',str(int(200*speed)),'-o',str(a),text],check=True,capture_output=True,timeout=20)
        subprocess.run(['ffmpeg','-v','error','-y','-i',str(a),'-codec:a','libmp3lame','-q:a','4',str(b)],check=True,capture_output=True,timeout=20)
        return b.read_bytes()
def minimax_speech(text,cfg):
    url=endpoint(cfg['ttsEndpoint'],'tts')
    response=requests.post(url,headers={'Authorization':'Bearer '+cfg['ttsKey'],'Content-Type':'application/json','Accept-Encoding':'identity'},json={'model':cfg['ttsModel'],'text':text,'stream':False,'voice_setting':{'voice_id':cfg['voice'],'speed':cfg['speed'],'vol':1,'pitch':0},'audio_setting':{'sample_rate':32000,'bitrate':128000,'format':'mp3','channel':1},'output_format':'hex'},timeout=(5,25),allow_redirects=False)
    if response.status_code!=200:raise RuntimeError('语音接口 HTTP '+str(response.status_code))
    b=response.json()
    if b.get('base_resp',{}).get('status_code',0)!=0:raise RuntimeError('MiniMax语音服务返回错误')
    audio=bytes.fromhex(b.get('data',{}).get('audio',''))
    if not audio:raise RuntimeError('MiniMax未返回音频')
    return audio
@APP.before_request
def secure():
    if request.host.split(':')[0] not in ('127.0.0.1','localhost'):
        return jsonify(error='仅允许访问本机服务'),403
    if request.path.startswith('/api/') and (request.method=='POST' or request.path.startswith('/api/agent/')):
        origin=request.headers.get('Origin')
        if origin and origin not in (request.host_url.rstrip('/'), 'http://localhost:'+request.host.split(':')[-1]):
            return jsonify(error='请求来源不匹配'),403
        if request.headers.get('X-Defense-Token')!=TOKEN:
            return jsonify(error='请刷新页面后重试'),403
@APP.after_request
def no_cache(r):
    if request.path.startswith('/api/') or request.path=='/':
        r.headers['Cache-Control']='no-store'
    r.headers['X-Content-Type-Options']='nosniff'
    r.headers['Referrer-Policy']='no-referrer'
    return r
@APP.get('/')
def index():return send_from_directory(ROOT/'static','index.html')
@APP.get('/api/state')
def state():
    cfg=get_cfg(); public={k:v for k,v in cfg.items() if k not in ['key','ttsKey']}
    public.update(keySet=bool(cfg['key']),ttsKeySet=bool(cfg['ttsKey']),llmLinked=bool(CC_LINK['llm'] and cfg['key'] and cfg['provider']=='minimax'),ttsLinked=bool(CC_LINK['tts'] and cfg['ttsKey'] and cfg['tts']=='minimax'),ccLinkError=CC_LINK_ERROR)
    info=general_info()
    return jsonify(service=SERVICE_ID,token=TOKEN,settings=public,title=info['title'],version=info['version'],count=0,asrReady=bool(path_for_asr()),questions=[])
@APP.post('/api/settings')
def settings():
    body=request.get_json(force=True); cfg=get_cfg()
    if TEST_OFFLINE and (body.get('provider','offline')!='offline' or body.get('tts','local')!='local'):
        return jsonify(error='离线测试仅允许本地模式'),403
    for k in ['provider','base','model','tts','ttsEndpoint','ttsModel','voice','localVoice']:
        if k in body:cfg[k]=str(body[k]).strip()[:400]
    # A CC Switch credential must never be carried to a different provider or URL.
    llm_link=bool(CC_LINK['llm'])
    tts_link=bool(CC_LINK['tts'])
    if llm_link and (cfg['provider']!='minimax' or cfg['base'].rstrip('/') not in (MINIMAX_BASE,MINIMAX_BASE+'/chat/completions') or body.get('clear_key') or body.get('key')):
        cfg['key']=''
        llm_link=False
    if tts_link and (cfg['tts']!='minimax' or cfg['ttsEndpoint'].rstrip('/')!=MINIMAX_TTS or body.get('clear_ttsKey') or body.get('ttsKey')):
        cfg['ttsKey']=''
        tts_link=False
    for k in ['key','ttsKey']:
        if body.get(k):cfg[k]=str(body[k]).strip()[:2000]
        if body.get('clear_'+k):cfg[k]=''
    try:cfg['speed']=min(1.3,max(.7,float(body.get('speed',cfg['speed']))))
    except (ValueError,TypeError):return jsonify(error='语速不正确'),400
    try:
        if cfg['provider']!='offline':
            endpoint(cfg['base'],'llm')
            if not cfg['model']:raise ValueError('请填写模型ID')
            if not cfg['key'] and not urlsplit(cfg['base']).hostname in ('127.0.0.1','localhost','::1'):raise ValueError('请填写模型 API Key')
        if cfg['tts']=='minimax':
            endpoint(cfg['ttsEndpoint'],'tts')
            if not cfg['ttsKey']:raise ValueError('请填写 MiniMax API Key')
            if not cfg['voice'] or not cfg['ttsModel']:raise ValueError('请填写语音模型和音色')
    except ValueError as e:return jsonify(error=str(e)),400
    with LOCK:
        CFG.update(cfg)
        CC_LINK.update(llm=llm_link,tts=tts_link)
        if llm_link:CC_LINK['model']=cfg['model']
        if tts_link:CC_LINK.update(ttsModel=cfg['ttsModel'],voice=cfg['voice'],speed=cfg['speed'])
        if not TEST_OFFLINE and CC_LINK_PATH.is_file():store_cc_link()
    return jsonify(ok=True)
@APP.post('/api/cc-switch')
def link_cc_switch():
    global CC_LINK_ERROR
    if TEST_OFFLINE:return jsonify(error='离线测试不读取凭据'),403
    try:
        key=read_cc_minimax()
        with LOCK:
            CC_LINK.update(CC_LINK_DEFAULT)
            CC_LINK.update(llm=True,tts=True)
            CFG.update(provider='minimax',base=MINIMAX_BASE,model=CC_LINK['model'],key=key,
                       tts='minimax',ttsEndpoint=MINIMAX_TTS,ttsKey=key,ttsModel=CC_LINK['ttsModel'],
                       voice=CC_LINK['voice'],speed=CC_LINK['speed'])
            CC_LINK_ERROR=''
            store_cc_link()
        return jsonify(ok=True)
    except Exception:return jsonify(error='无法读取 CC Switch 中的官方 MiniMax 配置。'),422
@APP.post('/api/answer')
def answer():
    b=request.get_json(force=True); q=str(b.get('question','')).strip()[:1000]
    if not q:return jsonify(error='请先输入问题'),400
    cfg=get_cfg(); start=time.monotonic()
    result=offline_answer(q)
    if cfg['provider']!='offline':
        try:result=model_reply(q,cfg,str(b.get('context','')))
        except (requests.RequestException,ValueError,KeyError,IndexError,RuntimeError):
            result['warning']='在线对话模型暂不可用。'
    result['elapsed']=round(time.monotonic()-start,2)
    return jsonify(result)

def clean_segment(text):
    return re.sub(r'\[\d{1,2}\]|[*#]+','',text).strip()

def split_speech(buffer, flush=False):
    """Short complete clauses; never split Latin identifiers arbitrarily."""
    out=[]
    while buffer:
        cut=0
        for i,ch in enumerate(buffer):
            if ch in '。？！；!?;\n' and i>=5:
                cut=i+1;break
            if ch in '，、：,' and i>=21:
                cut=i+1;break
        if not cut and len(buffer)>=64:
            cut=next((i+1 for i in range(min(58,len(buffer)-1),15,-1) if buffer[i] in '，、：,。； '),0) or 64
        if not cut and flush:cut=len(buffer)
        if not cut:break
        s=clean_segment(buffer[:cut]);buffer=buffer[cut:]
        if s:out.append(s)
    return out,buffer

def model_segments(question,cfg,context=''):
    url,headers,payload,sources=model_request(question,cfg,context,stream=True)
    # OpenAI-compatible streams return user-facing content separately from reasoning_content.
    # Also handle older providers that emit <think> tags, including tags split across deltas.
    buffer=''; pending=''; thinking=False; count=0
    with requests.post(url,headers=headers,json=payload,timeout=(5,25),allow_redirects=False,stream=True) as response:
        if response.status_code!=200:raise RuntimeError('模型接口 HTTP '+str(response.status_code))
        for line in response.iter_lines(chunk_size=64):
            if not line:continue
            if not line.startswith(b'data:'):continue
            data=line[5:].strip()
            if data==b'[DONE]':break
            body=json.loads(data)
            if body.get('error'):raise RuntimeError('流式模型返回错误')
            choices=body.get('choices') or []
            if not choices:continue
            delta=choices[0].get('delta') or {}
            part=delta.get('content') or ''
            if isinstance(part,list):part=''.join(x.get('text','') for x in part if isinstance(x,dict))
            if not isinstance(part,str) or not part:continue
            pending+=part
            while pending:
                tag='</think>' if thinking else '<think>'
                pos=pending.lower().find(tag)
                if pos>=0:
                    if not thinking:buffer+=pending[:pos]
                    pending=pending[pos+len(tag):];thinking=not thinking;continue
                keep=0
                for n in range(min(len(pending),len(tag)-1),0,-1):
                    if tag.startswith(pending[-n:].lower()):keep=n;break
                clean=pending[:-keep] if keep else pending
                if not thinking:buffer+=clean
                pending=pending[-keep:] if keep else ''
                break
            segments,buffer=split_speech(buffer)
            for s in segments:
                if count+len(s)>240:raise RuntimeError('模型返回超长回答')
                count+=len(s);yield s
        if not thinking:buffer+=pending
        segments,_=split_speech(buffer,True)
        for s in segments:
            if count+len(s)>240:raise RuntimeError('模型返回超长回答')
            count+=len(s);yield s
        if count==0:raise RuntimeError('流式模型未返回回答')

@APP.post('/api/answer-stream')
def answer_stream():
    b=request.get_json(force=True); q=str(b.get('question','')).strip()[:1000]
    if not q:return jsonify(error='请先输入问题'),400
    cfg=get_cfg();context=str(b.get('context',''))
    offline=offline_answer(q)
    def event(kind,**value):
        return json.dumps({'type':kind,**value},ensure_ascii=False)+'\n'
    def generate():
        sent=0;start=time.monotonic()
        if cfg['provider']!='offline':
            try:
                yield event('meta',mode='llm',sources=[])
                for phrase in model_segments(q,cfg,context):
                    sent+=1;yield event('phrase',text=phrase)
                yield event('done',elapsed=round(time.monotonic()-start,2));return
            except (requests.RequestException,ValueError,KeyError,IndexError,RuntimeError):
                if sent:
                    yield event('warning',message='模型流中断，已保留生成的回答。');yield event('done',elapsed=round(time.monotonic()-start,2));return
                yield event('warning',message='在线对话模型暂不可用。')
        yield event('meta',mode='offline',sources=offline['sources'])
        phrases,_=split_speech(offline['answer'],True)
        for phrase in phrases:yield event('phrase',text=phrase)
        yield event('done',elapsed=round(time.monotonic()-start,2))
    return Response(stream_with_context(generate()),mimetype='application/x-ndjson',headers={'Cache-Control':'no-store','X-Accel-Buffering':'no'})

@APP.post('/api/asr-warm')
def asr_warm():
    if asr is not None:return jsonify(ok=True)
    try:
        with ASR_LOCK:get_asr()
        return jsonify(ok=True)
    except Exception:return jsonify(error='本地语音模型未就绪'),422

@APP.post('/api/transcribe')
def speech_in():
    f=request.files.get('audio')
    if not f:return jsonify(error='没有收到录音'),400
    try:
        with tempfile.TemporaryDirectory(prefix='fish-asr-') as td:
            file=Path(td)/'input.audio'; f.save(file)
            wav=Path(td)/'input.wav'
            subprocess.run(['ffmpeg','-v','error','-y','-i',str(file),'-t','60','-ar','16000','-ac','1',str(wav)],check=True,capture_output=True,timeout=15)
            txt=transcribe(wav)
        if not txt:return jsonify(error='没有听清，请靠近麦克风或输入文字'),422
        return jsonify(text=txt)
    except Exception as e:return jsonify(error='本地语音识别失败，可改用文字输入。'+str(e)[:180]),422
@APP.post('/api/tts')
def speech_out():
    b=request.get_json(force=True); txt=str(b.get('text','')).strip()[:500]
    if not txt:return jsonify(error='没有需要播报的内容'),400
    cfg=get_cfg(); engine='本机语音'
    try:
        if cfg['tts']=='minimax':
            try: audio=minimax_speech(txt,cfg);engine='MiniMax'
            except Exception:audio=local_speech(txt,cfg);engine='本机语音（MiniMax不可用）'
        else: audio=local_speech(txt,cfg)
        resp=send_file(io.BytesIO(audio),mimetype='audio/mpeg');resp.headers['X-Voice-Engine']='minimax' if engine=='MiniMax' else 'local';resp.headers['X-Voice-Fallback']='1' if '不可用'in engine else '0';return resp
    except Exception:return jsonify(error='无法合成语音，可阅读回答或更换音色。'),422
@APP.post('/api/verify')
def verify():
    cfg=get_cfg()
    if cfg['provider']=='offline':return jsonify(ok=True,message='离线模式已就绪；可在设置中接入在线模型')
    try:
        r=model_reply('你好，请仅回答“连接成功”',cfg,'')
        return jsonify(ok=True,message='模型请求成功',sample=r['answer'][:60])
    except Exception as e:return jsonify(error='连接失败，请检查 API 地址、模型、密钥和网络。'),422

from desktop_tools import DesktopTools
DESKTOP_TOOLS = None if TEST_OFFLINE else DesktopTools(Path.home() / 'Desktop', Path.home() / 'Library/Application Support/BlueWhaleDesktop')

@APP.post('/api/desktop/<action>')
def desktop_tool(action):
    if DESKTOP_TOOLS is None:
        return jsonify(error='离线测试不操作真实桌面'), 403
    body = request.get_json(silent=True)
    if not isinstance(body, dict):
        return jsonify(error='无效请求'), 400
    try:
        if action == 'apply':
            if body.get('confirmed') is not True or not isinstance(body.get('plan'), str):
                return jsonify(error='请先预览并确认'), 400
            return jsonify(DESKTOP_TOOLS.apply(body['plan'], body.get('selected')))
        return jsonify(DESKTOP_TOOLS.preview(action, str(body.get('group', ''))))
    except ValueError as exc:
        return jsonify(error=str(exc)), 400
    except (OSError, sqlite3.Error):
        return jsonify(error='桌面或整理记录不可用，请检查文件权限并重新预览'), 409

from agent_bridge import AgentManager,options as agent_options
from agent_adapters import catalog as agent_catalog
AGENT_MANAGER=AgentManager(read_cc_minimax)
@APP.get('/api/agent/options')
def agent_opts():
    return jsonify(workspaces=agent_options(),backends=agent_catalog())
@APP.get('/api/agent/jobs')
def agent_jobs():
    return jsonify(jobs=AGENT_MANAGER.list())
@APP.post('/api/agent/jobs')
def agent_start():
    b=request.get_json(force=True)
    if b.get('confirmed') is not True:return jsonify(error='请在本机确认任务后执行'),400
    if TEST_OFFLINE:return jsonify(error='离线测试禁止启动真实任务'),403
    try:return jsonify(job=AGENT_MANAGER.start(b.get('prompt',''),b.get('space',''),b.get('backend','minimax'),b.get('permission','read-only'))),202
    except ValueError as e:return jsonify(error=str(e)),400
@APP.post('/api/agent/followup')
def agent_followup():
    b=request.get_json(force=True)
    if b.get('confirmed') is not True:return jsonify(error='请确认追加或调整的任务'),400
    if TEST_OFFLINE:return jsonify(error='离线测试禁止追加真实任务'),403
    try:return jsonify(job=AGENT_MANAGER.followup(str(b.get('id','')),b.get('prompt',''),b.get('action','append'))),202
    except ValueError as e:return jsonify(error=str(e)),400
@APP.post('/api/agent/cancel')
def agent_cancel():
    try:return jsonify(job=AGENT_MANAGER.cancel(str(request.get_json(force=True).get('id',''))))
    except ValueError as e:return jsonify(error=str(e)),404

if not TEST_OFFLINE:load_cc_link()
if __name__=='__main__':
    parser=argparse.ArgumentParser();parser.add_argument('--port',type=int,default=18766);args=parser.parse_args()
    APP.run(host='127.0.0.1',port=args.port,debug=False,threaded=True)
