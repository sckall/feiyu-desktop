"""Adapters for existing agent runtimes, using their documented headless protocols.
The UI's explicit task confirmation is not a replacement for each runtime's permission policy.
"""
from pathlib import Path
import os,shutil,json
ROOT=Path(__file__).resolve().parent
HOME=Path.home()
WORKBUDDY_ENTRY=Path('/Applications/WorkBuddy.app/Contents/Resources/app.asar.unpacked/cli/dist/codebuddy-lite-wb.mjs')
LABELS={'minimax':'Codex · MiniMax','gpt':'Codex · GPT','workbuddy':'WorkBuddy · 内置 CodeBuddy','mcode':'MiniMax Code · 原生 CLI'}
def which_mcode():
    choices=[os.environ.get('BLUEWHALE_MCODE_BIN'),shutil.which('mcode'),str(ROOT/'runtime/minimax-code/node_modules/.bin/mcode'),str(HOME/'.local/bin/mcode'),str(HOME/'.minimax/bin/mcode')]
    return next((x for x in choices if x and Path(x).is_file() and os.access(x,os.X_OK)),None)
def which_codex():
    return shutil.which('codex') or (str(HOME/'.local/bin/codex') if (HOME/'.local/bin/codex').is_file() else None)
def which_workbuddy():
    # The desktop bundle's bin shim tries a dist/codebuddy filename absent on this build;
    # use its installed WorkBuddy-specific ESM entry, not a separate agent or account token.
    node=shutil.which('node') or next((str(p) for p in [Path('/opt/homebrew/bin/node'),Path('/usr/local/bin/node')] if p.is_file()),None)
    if node and WORKBUDDY_ENTRY.is_file():return [node,str(WORKBUDDY_ENTRY)]
    cli=shutil.which('codebuddy')
    return [cli] if cli else None
def catalog():
    codex=bool(which_codex());wb=bool(which_workbuddy());mc=bool(which_mcode())
    return [
     {'id':'minimax','label':LABELS['minimax'],'available':codex,'permissions':['read-only','workspace-write'],'note':'复用 Codex 沙盒；MiniMax 官方接口'},
     {'id':'gpt','label':LABELS['gpt'],'available':codex,'permissions':['read-only','workspace-write'],'note':'使用 GPT 账号及配额'},
     {'id':'workbuddy','label':LABELS['workbuddy'],'available':wb,'permissions':['read-only','workspace-write'],'note':'调用本机 WorkBuddy 内置 CodeBuddy CLI，限制为文件工具；登录态及原生权限仍需验证' if wb else '未找到 WorkBuddy 内置 CLI'},
     {'id':'mcode','label':LABELS['mcode'],'available':mc,'permissions':['read-only','workspace-write'],'note':'采用官方 Smart 权限与显式 sandbox 配置，版本与登录态尚待实际验证' if mc else '已接入官方协议，需安装 MiniMax Code 的 mcode CLI；桌面应用不等于 CLI'}
    ]
def text_from(value):
    if isinstance(value,str):return value
    if isinstance(value,list):return ''.join(text_from(x) for x in value)
    if isinstance(value,dict):
        if value.get('type') in ('thinking','reasoning','tool_use','tool_result'):return ''
        return text_from(value.get('text') or value.get('content') or value.get('output') or '')
    return ''
def build(backend,permission,path,instruction,env,key_loader):
    """Return argv, optional stdin payload, secret for redaction; never pass credentials via argv."""
    secret=None;stdin_data=None
    if backend in ('minimax','gpt'):
        exe=which_codex()
        if not exe:raise RuntimeError('未找到 Codex CLI')
        argv=[exe,'-a','never','-s',permission,'exec','--json','--ephemeral','--ignore-user-config','--skip-git-repo-check','-C',str(path),'-c','shell_environment_policy.exclude=["*KEY*","*TOKEN*","*SECRET*"]']
        if backend=='minimax':
            secret=key_loader();env['BLUEWHALE_MINIMAX_KEY']=secret
            argv+=['-c','model_provider="bluewhale_minimax"','-c','model_providers.bluewhale_minimax.name="MiniMax"','-c','model_providers.bluewhale_minimax.base_url="https://api.minimaxi.com/v1"','-c','model_providers.bluewhale_minimax.env_key="BLUEWHALE_MINIMAX_KEY"','-c','model_providers.bluewhale_minimax.wire_api="responses"','-c','model_reasoning_effort="low"','-m','MiniMax-M3.1-Flash']
        argv.append('-');stdin_data=instruction
    elif backend=='workbuddy':
        exe=which_workbuddy()
        if not exe:raise RuntimeError('未找到 WorkBuddy CLI')
        tools='Read,Glob,Grep' if permission=='read-only' else 'Read,Glob,Grep,Write,Edit,MultiEdit'
        # No bypassPermissions or -y. Explicitly disable other configured MCP tools; use existing auth only.
        argv=exe+['-p','--output-format','stream-json','--verbose','--permission-mode','dontAsk','--tools',tools,'--allowedTools',tools,'--strict-mcp-config','--mcp-config','{"mcpServers":{}}','--no-session-persistence',instruction]
    elif backend=='mcode':
        exe=which_mcode()
        if not exe:raise RuntimeError('MiniMax Code CLI 尚未安装')
        if permission not in ('read-only','workspace-write'):raise RuntimeError('请明确选择 MiniMax Code 的目录权限')
        config=ROOT/'runtime'/('mcode-read-only.json' if permission=='read-only' else 'mcode-workspace-write.json')
        if not config.is_file():raise RuntimeError('缺少 MiniMax Code 沙盒配置')
        argv=[exe,'exec','--output-format=stream-json','--input=-','--input-format=json','--cwd='+str(path),'--permission=smart','--config='+str(config),'--prompt-mode=work','--timeout=600000ms','--max-steps=20']
        stdin_data=json.dumps({'prompt':instruction},ensure_ascii=False)
        env['MCODE_DISABLE_TELEMETRY']='1';env['DO_NOT_TRACK']='1'
    else:raise RuntimeError('未知任务后端')
    return argv,stdin_data,secret
def interpret(backend,event):
    """Normalize only real user-facing events, never surface reasoning/tool payloads."""
    typ=event.get('type');item=event.get('item') or {};kind=item.get('type')
    out={}
    if backend in ('minimax','gpt'):
        if typ=='thread.started':out['detail']='连接智能体完成'
        elif typ=='item.started' and kind in ('command_execution','file_change','mcp_tool_call'):out['detail']='正在核查文件或执行已授权操作'
        elif typ=='item.completed' and kind=='agent_message':out['final']=text_from(item.get('text'))
        elif typ in ('error','turn.failed'):out['failure']=text_from(event.get('message') or (event.get('error') or {}).get('message'))
    elif backend=='workbuddy':
        if typ=='system' and event.get('subtype')=='init':out['detail']='WorkBuddy 已开始会话'
        if typ=='assistant':
            blocks=(event.get('message') or {}).get('content') or []
            if isinstance(blocks,list) and any(isinstance(x,dict) and x.get('type')=='tool_use' for x in blocks):out['detail']='WorkBuddy 正在处理文件'
        if typ=='result':
            if event.get('is_error') or event.get('subtype') not in ('success',None):out['failure']=text_from(event.get('result') or event.get('errors')) or 'WorkBuddy 未完成该任务'
            else:out['final']=text_from(event.get('result'));out['terminal']='succeeded'
    elif backend=='mcode':
        if typ in ('session.started','turn.started'):out['detail']='MiniMax Code 已开始会话'
        elif typ.startswith('item.') if isinstance(typ,str) else False:
            if kind=='agent_message' and item.get('content') is not None:out['candidate']=text_from(item.get('content'))
            elif kind in ('tool_call','command_execution','file_change'):out['detail']='MiniMax Code 正在执行任务'
        if typ=='turn.failed':out['failure']=text_from(event.get('error') or event.get('message')) or 'MiniMax Code 任务失败'
        if typ=='exec.completed':
            r=event.get('result') or {};out['terminal']=r.get('status','failed')
            if out['terminal']=='succeeded':out['final']=text_from(r.get('output'))
            else:out['failure']=text_from(r.get('error') or r.get('message')) or 'MiniMax Code 未完成：'+str(out['terminal'])
    return out
