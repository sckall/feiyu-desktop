'use strict';
const $=id=>document.getElementById(id);
const presets=[
 {id:"offline",label:"离线模式",base:"",model:""},
 {id:"deepseek",label:"DeepSeek",base:"https://api.deepseek.com/v1",model:"deepseek-chat"},
 {id:"minimax",label:"MiniMax",base:"https://api.minimaxi.com/v1",model:"MiniMax-M4-Highspeed"},
 {id:"openai",label:"OpenAI",base:"https://api.openai.com/v1",model:""},
 {id:"qwen",label:"通义千问",base:"https://dashscope.aliyuncs.com/compatible-mode/v1",model:"qwen-plus"},
 {id:"siliconflow",label:"硅基流动",base:"https://api.siliconflow.cn/v1",model:""},
 {id:"lmstudio",label:"LM Studio",base:"http://127.0.0.1:1234/v1",model:""},
 {id:"custom",label:"自定义接口",base:"",model:""}
];

let token='', settings={}, questions=[], provider='offline', serial=0, ctl=null, audioUrl='', ready=false;
let noticeSeen=false;
let state='', call=false, connecting=false, stream=null, ctx=null, capture=null, source=null, meterGain=null;
let turns=[], currentReply=null, pendingParts=null, pre=[], frames=[], speech=false, highMs=0, silenceMs=0, voicedMs=0, utterMs=0, noise=.0025, micGeneration=0, lastSpeechEnd=0;
const q=$('question'), player=$('voicePlayer'), form=$('settingsForm');
const labels={idle:'未接通',connecting:'正在接通…',waiting:'正在聆听',listening:'你正在说话',transcribing:'正在识别',thinking:'正在思考',preparing:'准备回答',speaking:'蓝鲸正在说话',done:'回答完成'};
function setPanel(open){$('workspace').dataset.panel=open?'open':'closed';$('transcriptBtn').setAttribute('aria-expanded',String(open));}
$('transcriptBtn').onclick=()=>setPanel($('workspace').dataset.panel!=='open');
$('closePanel').onclick=()=>setPanel(false);
function showCaption(text=''){$('liveCaption').textContent=text;$('liveCaption').hidden=!text;}
function setState(next){
 if(state===next&&$('stateText').textContent===labels[next]){updateControls();return;}
 state=next;document.body.dataset.call=call?'active':connecting?'connecting':'idle';
 const visible=next==='listening'||next==='waiting'?'listening':next==='transcribing'||next==='thinking'||next==='preparing'?'thinking':next==='speaking'?'speaking':'idle';
 $('avatarArea').dataset.state=visible;
 document.querySelectorAll('.pet').forEach(v=>{if(v.id==='pet-'+visible){v.classList.add('active');if(!document.body.classList.contains('wallpaper'))v.play().catch(()=>{});}else{v.classList.remove('active');v.pause();}});
 $('stateText').textContent=labels[next];$('wave').classList.toggle('active',next==='listening'||next==='speaking');
 if(next!=='speaking')showCaption();
 updateControls();
}
function updateControls(){
 const busy=['thinking','transcribing','preparing','speaking'].includes(state);
 $('dialBtn').disabled=!ready||call||connecting||busy;
 $('hangBtn').disabled=!call&&!connecting&&!busy;
 $('settingsBtn').disabled=call||connecting||busy;
 $('sendBtn').disabled=!ready||!q.value.trim()||connecting;
 $('callInfo').textContent=call?'通话中 · 麦克风已开启':connecting?'正在接通':'';
 $('callInfo').hidden=!call&&!connecting;
}
function error(s=''){$('error').textContent=s;}
function modeLabel(){return settings.provider==='offline'?'离线模式':(presets.find(p=>p.id===settings.provider)?.label||'自定义模型')+' · '+settings.model;}
async function getState(){
 const r=await fetch('/api/state');if(!r.ok)throw new Error('服务未启动');
 const j=await r.json();token=j.token;settings=j.settings;questions=j.questions;
 $('courseTitle').textContent=j.title.split(/[：:]/)[0];$('courseTitle').title=j.title;
 $('version').textContent=j.version;$('knowledgeCount').textContent='通用语音助手';
 $('modelBadge').textContent=modeLabel();if(settings.ccLinkError)error(settings.ccLinkError);
 $('asrStatus').textContent=j.asrReady?'本地 Whisper 已就绪，音频在本机转写。':'本地 Whisper 未就绪，可使用文字输入。';
 return j;
}
async function api(path,body,{signal,blob=false}={}){
 const isForm=body instanceof FormData,headers={'X-Defense-Token':token};
 if(!isForm)headers['Content-Type']='application/json';
 const r=await fetch('/api/'+path,{method:'POST',headers,body:isForm?body:JSON.stringify(body),signal});
 if(!r.ok){let j;try{j=await r.json();}catch{}throw new Error(j?.error||('服务返回 '+r.status));}
 return blob?r:r.json();
}
function scrollChat(){const e=$('chatLog');e.scrollTop=e.scrollHeight;}
function appendMessage(role,text,status=''){
 $('chatEmpty').hidden=true;
 const row=document.createElement('article');row.className='chat-row '+role;
 const head=document.createElement('div');head.className='chat-role';head.textContent=role==='user'?'你':'蓝鲸';
 const bubble=document.createElement('div');bubble.className='chat-bubble';bubble.textContent=text;
 const note=document.createElement('span');note.className='chat-note';note.textContent=status;note.hidden=!status;
 row.append(head,bubble,note);$('chatLog').append(row);scrollChat();
 const turn={role,text,status,at:new Date().toISOString(),row,bubble,note};turns.push(turn);return turn;
}
function mark(turn,status){if(!turn)return;turn.status=status;turn.note.textContent=status;turn.note.hidden=!status;}
function stopAudio(){player.pause();player.removeAttribute('src');player.load();if(audioUrl){URL.revokeObjectURL(audioUrl);audioUrl='';}showCaption();}
function interrupt(status='已打断'){
 if(currentReply){currentReply.text=currentReply.bubble.textContent;mark(currentReply,status);currentReply=null;}
 serial++;ctl?.abort();ctl=null;
 stopAudio();
}
function resetVAD(){pendingParts=null;pre=[];frames=[];speech=false;highMs=0;silenceMs=0;voicedMs=0;utterMs=0;noise=.0025;lastSpeechEnd=0;}
function hangup(){
 micGeneration++;call=false;connecting=false;noticeQueue.length=0;interrupt('通话已结束');
 if(capture){capture.port.onmessage=null;try{capture.disconnect();}catch{}capture=null;}
 if(source){try{source.disconnect();}catch{}source=null;}
 if(meterGain){try{meterGain.disconnect();}catch{}meterGain=null;}
 if(stream){stream.getTracks().forEach(t=>t.stop());stream=null;}
 if(ctx){ctx.close().catch(()=>{});ctx=null;}resetVAD();setState('idle');updateControls();
}
function rms(x){let s=0;for(let i=0;i<x.length;i++)s+=x[i]*x[i];return Math.sqrt(s/x.length);}
function wavBlob(parts,rate){
 const n=parts.reduce((sum,x)=>sum+x.length,0),buf=new ArrayBuffer(44+2*n),v=new DataView(buf),put=(o,s)=>{for(let i=0;i<s.length;i++)v.setUint8(o+i,s.charCodeAt(i));};
 put(0,'RIFF');v.setUint32(4,36+2*n,true);put(8,'WAVE');put(12,'fmt ');v.setUint32(16,16,true);v.setUint16(20,1,true);v.setUint16(22,1,true);v.setUint32(24,rate,true);v.setUint32(28,rate*2,true);v.setUint16(32,2,true);v.setUint16(34,16,true);put(36,'data');v.setUint32(40,n*2,true);
 let offset=44;for(const x of parts){for(let i=0;i<x.length;i++){const z=Math.max(-1,Math.min(1,x[i]));v.setInt16(offset,z<0?z*32768:z*32767,true);offset+=2;}}
 return new Blob([buf],{type:'audio/wav'});
}
function consumeAudio(data){
 if(!call||!ctx||$('desktopDialog').open)return;
 const rate=ctx.sampleRate,ms=data.length/rate*1000,level=rms(data),speaking=state==='speaking';
 // Echo cancellation is requested from the browser. A stricter sustained onset during playback reduces false interruptions.
 const threshold=Math.max(speaking?.020:.009,noise*(speaking?4.0:3.0));
 const loud=level>threshold;
 if(!speech){
  pre.push(data);while(pre.length>Math.ceil(360/ms))pre.shift();
  if(loud)highMs+=ms;else{highMs=Math.max(0,highMs-ms*1.8);if(!speaking)noise=Math.min(.015,noise*.97+Math.min(level,.02)*.03);}
  if(highMs>=(speaking?240:120)){
   // New human speech cancels audio and any outstanding generation, then keeps the pre-roll.
   const carry=state==='transcribing'&&pendingParts?pendingParts:[];pendingParts=null;interrupt(speaking?'已被打断':'已取消');error();frames=carry.concat(pre);pre=[];speech=true;utterMs=frames.length*ms;voicedMs=highMs;silenceMs=0;highMs=0;setState('listening');
  }
  return;
 }
 frames.push(data);utterMs+=ms;
 if(loud){voicedMs+=ms;silenceMs=0;}else{silenceMs+=ms;}
 // 850ms pause is the natural turn boundary; cap at 45s to keep local transcription bounded.
 if(silenceMs>=850||utterMs>=45000){
  const voiced=voicedMs,parts=frames;frames=[];speech=false;pre=[];highMs=0;silenceMs=0;voicedMs=0;utterMs=0;lastSpeechEnd=Date.now();
  if(voiced<220){setState('waiting');return;}
  // Stop collecting only the completed utterance, not the microphone.
  transcribeTurn(parts,rate);
 }
}
async function dial(){
 if(!ready||call||connecting)return;
 if(!noticeSeen){if(!window.confirm('通话期间麦克风会持续监听，挂断后立即关闭。请先告知现场提问者；录音仅在本机转写，不留存。开始通话？'))return;noticeSeen=true;}
 interrupt();error();resetVAD();connecting=true;setState('connecting');const generation=++micGeneration;
 try{
  if(!navigator.mediaDevices?.getUserMedia||!window.AudioContext)throw new Error('请使用 Chrome 浏览器');
  const newStream=await navigator.mediaDevices.getUserMedia({audio:{echoCancellation:true,noiseSuppression:true,autoGainControl:true,channelCount:1}});
  if(generation!==micGeneration){newStream.getTracks().forEach(t=>t.stop());return;}
  stream=newStream;ctx=new AudioContext();await ctx.resume();await ctx.audioWorklet.addModule('/static/mic-worklet.js');
  if(generation!==micGeneration){return;}
  source=ctx.createMediaStreamSource(stream);capture=new AudioWorkletNode(ctx,'whale-mic');
  meterGain=ctx.createGain();meterGain.gain.value=0;
  capture.port.onmessage=e=>consumeAudio(e.data);
  source.connect(capture);capture.connect(meterGain);meterGain.connect(ctx.destination);
  stream.getAudioTracks().forEach(t=>t.addEventListener('ended',()=>{if(call){hangup();error('麦克风已断开，请重新拨打。');}}));
  connecting=false;call=true;setPanel(true);setState('waiting');updateControls();
  api('asr-warm',{}).catch(()=>{});
 }catch(e){if(generation!==micGeneration)return;hangup();error('无法接通：'+e.message+'。可改用文字输入。');}
}
async function transcribeTurn(parts,rate){
 interrupt();pendingParts=parts;const seq=serial;ctl=new AbortController();setState('transcribing');const data=new FormData();data.append('audio',wavBlob(parts,rate),'utterance.wav');
 try{const result=await api('transcribe',data,{signal:ctl.signal});if(seq!==serial||!call)return;pendingParts=null;
  const text=result.text.trim();if(text)await routeTurn(text,seq);else setState('waiting');
 }catch(e){if(seq!==serial||e.name==='AbortError')return;pendingParts=null;error(e.message);setState(call?'waiting':'idle');}
}

async function playText(text,seq=serial,{preview=false}={}){
 try{
  stopAudio();const r=await api('tts',{text},{signal:ctl?.signal,blob:true});const data=await r.blob();if(seq!==serial)return;
  if(r.headers.get('X-Voice-Fallback')==='1')error('已切换本机语音。');
  audioUrl=URL.createObjectURL(data);player.src=audioUrl;await player.play();
 }catch(e){if(seq!==serial||e.name==='AbortError')return;if(preview)$('settingsStatus').textContent='试听失败：'+e.message;}
}
function streamAudio(job,signal,seq){
 return new Promise(resolve=>{
  if(signal.aborted||seq!==serial){resolve(false);return;}
  let started=false,finished=false,priorOffset=currentReply?.text.length||0;
  const cleanup=()=>{for(const [ev,fn] of listeners)player.removeEventListener(ev,fn);signal.removeEventListener('abort',onAbort);};
  const finish=(ok)=>{if(finished)return;finished=true;cleanup();resolve(ok);};
  const showProgress=()=>{
   if(!started||!currentReply||seq!==serial)return;
   const total=Array.from(job.text);
   const ratio=Number.isFinite(player.duration)&&player.duration>0?Math.min(1,player.currentTime/player.duration):0;
   const count=Math.max(1,Math.ceil(ratio*total.length));
   currentReply.bubble.textContent=currentReply.text.slice(0,priorOffset)+total.slice(0,count).join('');scrollChat();
  };
  const onPlaying=()=>{
   if(started||seq!==serial||signal.aborted)return;
   started=true;
   if(!currentReply)currentReply=appendMessage('assistant','','正在播报');if(job.task)currentReply.task=true;
   priorOffset=currentReply.text.length;currentReply.text+=job.text;
   mark(currentReply,'正在播报');setState('speaking');showCaption(job.text);showProgress();
  };
  const onEnded=()=>{
   if(started&&currentReply&&seq===serial){currentReply.bubble.textContent=currentReply.text;scrollChat();}
   finish(true);
  };
  const onError=()=>finish(false);
  const onAbort=()=>{
   // Keep only the approximate portion actually played, never reveal queued unspoken text.
   if(started&&currentReply&&seq===serial){currentReply.text=currentReply.bubble.textContent;}
   finish(false);
  };
  const listeners=[['playing',onPlaying],['timeupdate',showProgress],['ended',onEnded],['error',onError]];
  for(const [ev,fn] of listeners)player.addEventListener(ev,fn);signal.addEventListener('abort',onAbort,{once:true});
  if(audioUrl)URL.revokeObjectURL(audioUrl);audioUrl=URL.createObjectURL(job.blob);player.src=audioUrl;
  player.play().catch(()=>finish(false));
 });
}
async function readAnswerStream(text,previous,signal,onEvent,general=false){
 const r=await fetch('/api/answer-stream',{method:'POST',headers:{'Content-Type':'application/json','X-Defense-Token':token},body:JSON.stringify({question:text,context:previous,mode:"general"}),signal});
 if(!r.ok)throw new Error('流式回答接口返回 '+r.status);
 const reader=r.body.getReader(), decoder=new TextDecoder();let pending='';
 try{
  while(true){const {value,done}=await reader.read();if(done)break;pending+=decoder.decode(value,{stream:true});const lines=pending.split('\n');pending=lines.pop();for(const line of lines){if(line.trim())onEvent(JSON.parse(line));}}
  pending+=decoder.decode();if(pending.trim())onEvent(JSON.parse(pending));
 }finally{reader.releaseLock();}
}
async function answerTurn(text,seq=serial,general=false){
 if(seq!==serial)return;setPanel(true);appendMessage('user',text);
 const previous=turns.slice(0,-1).filter(t=>!t.task).slice(-4).map(t=>(t.role==='user'?'提问：':'回答：')+t.text).join('\n');
 const signal=ctl.signal;setState('thinking');
 let queue=[],cursor=0,downloads=0,nextFetch=0,done=false,wakeup=null,sources=[],warnings=[],streamError=null;
 const wake=()=>{if(wakeup){wakeup();wakeup=null;}};
 const wait=()=>new Promise(resolve=>{wakeup=resolve;});
 const onAbort=()=>wake();signal.addEventListener('abort',onAbort,{once:true});
 // Synthesis is bounded and concurrent; playback remains in exact text order.
 function schedule(){
  if(signal.aborted||seq!==serial)return;
  while(downloads<2&&nextFetch<queue.length&&nextFetch<cursor+3){
   const item=queue[nextFetch++];downloads++;
   (async()=>{try{
     const r=await api('tts',{text:item.text},{signal,blob:true});item.blob=await r.blob();
     if(r.headers.get('X-Voice-Fallback')==='1'&&!signal.aborted)error('已切换本机语音。');
    }catch(e){item.error=e.message;}finally{item.ready=true;downloads--;wake();schedule();}})();
  }
 }
 const producer=(async()=>{
  try{await readAnswerStream(text,previous,signal,event=>{
    if(signal.aborted||seq!==serial)return;
    if(event.type==='meta')sources=event.sources||[];
    else if(event.type==='warning'){warnings.push(event.message);error(event.message);}
    else if(event.type==='phrase'&&event.text?.trim()){queue.push({text:event.text,ready:false});schedule();wake();}
   },general);
  }catch(e){if(!signal.aborted)streamError=e.message;}
  finally{done=true;wake();}
 })();
 try{
  while(!signal.aborted&&seq===serial){
   if(cursor>=queue.length){if(done)break;await wait();continue;}
   const item=queue[cursor];if(!item.ready){if(currentReply)mark(currentReply,'准备下一句');setState('preparing');await wait();continue;}
   if(item.error||!item.blob){
    if(!currentReply)currentReply=appendMessage('assistant','','仅文字');
    currentReply.text+=item.text;currentReply.bubble.textContent=currentReply.text;mark(currentReply,'部分语音不可用');error('部分文字无法播报，已保留在记录中。');
   }else{
    const ok=await streamAudio(item,signal,seq);if(signal.aborted||seq!==serial)return;
    if(!ok){if(!currentReply)currentReply=appendMessage('assistant','','仅文字');if(!currentReply.text.endsWith(item.text))currentReply.text+=item.text;currentReply.bubble.textContent=currentReply.text;mark(currentReply,'部分语音不可用');error('音频播放失败，可阅读右侧文字。');}
   }
   cursor++;schedule();
  }
  await producer;if(seq!==serial||signal.aborted)return;
  if(currentReply){currentReply.sources=sources;mark(currentReply,streamError?'回答未完成':currentReply.status==='部分语音不可用'?'部分语音不可用':'');currentReply=null;}
  if(streamError)error('回答流中断：'+streamError);else if(!queue.length)error('未获得回答，请重试。');
  setState(call?'waiting':'idle');
 }finally{signal.removeEventListener('abort',onAbort);}
}
function sendTyped(){const text=q.value.trim();if(!text||!ready)return;if(speech){resetVAD();}interrupt();error();q.value='';ctl=new AbortController();routeTurn(text,serial);updateControls();}
$('dialBtn').onclick=dial;$('hangBtn').onclick=hangup;$('sendBtn').onclick=sendTyped;q.oninput=updateControls;q.addEventListener('keydown',e=>{if(e.key==='Enter'&&!e.shiftKey&&!e.isComposing){e.preventDefault();sendTyped();}});
$('historyBtn').onclick=()=>{const list=$('historyList');list.replaceChildren();for(const t of turns){const row=document.createElement('div');row.className='history-row';const h=document.createElement('strong');h.textContent=(t.role==='user'?'你':'蓝鲸')+(t.status?' · '+t.status:'');const p=document.createElement('p');p.textContent=t.text;row.append(h,p);if(t.sources?.length){const src=document.createElement('p');src.textContent='参考：'+t.sources.join('；');row.append(src);}list.append(row);}if(!turns.length)list.textContent='暂时没有对话。';$('historyDialog').showModal();};
$('exportBtn').onclick=()=>{if(!turns.length)return;const txt=turns.map(t=>(t.role==='user'?'你':'蓝鲸')+(t.status?'（'+t.status+'）':'')+'：'+t.text+(t.sources?.length?'\n参考：'+t.sources.join('；'):'')).join('\n\n');const link=document.createElement('a');link.href=URL.createObjectURL(new Blob([txt],{type:'text/plain;charset=utf-8'}));link.download='蓝鲸-通话记录.txt';link.click();setTimeout(()=>URL.revokeObjectURL(link.href),3000);};
$('fullBtn').onclick=async()=>{try{if(document.fullscreenElement)await document.exitFullscreen();else await document.documentElement.requestFullscreen();}catch{error('浏览器不允许全屏。');}};
document.querySelectorAll('[data-close]').forEach(b=>b.onclick=()=>$(b.dataset.close).close());
function fillSettings(){
 provider=settings.provider||'offline';
 ['base','model','tts','ttsEndpoint','ttsModel','voice','localVoice','speed'].forEach(k=>{if(form.elements[k])form.elements[k].value=settings[k]??'';});
 ['key','ttsKey'].forEach(k=>{form.elements[k].value='';form.elements[k].placeholder=settings[k==='key'?'llmLinked':'ttsLinked']?'已从 CC Switch 读取，留空保持关联':settings[k+'Set']?'已配置，留空保持不变':'输入 API Key（不保存到磁盘）';form.elements['clear_'+k].checked=false;});
 $('speedVal').textContent=Number(form.elements.speed.value).toFixed(2);
 updateProvider();updateTts();
}
function updateProvider(){
 $('llmFields').hidden=provider==='offline';
 document.querySelectorAll('.provider').forEach(b=>b.classList.toggle('active',b.dataset.provider===provider));
}
function updateTts(){
 const v=form.elements.tts.value;
 $('ttsFields').hidden=v!=='minimax';$('localFields').hidden=v==='minimax';
}
function createProviders(){
 const list=$('providerList');list.replaceChildren();
 presets.forEach(p=>{
   const b=document.createElement('button');b.type='button';b.className='provider';b.dataset.provider=p.id;
   const label=document.createElement('span');label.textContent=p.label;b.append(label);
   b.onclick=()=>{if(provider===p.id)return;provider=p.id;form.elements.base.value=p.base;form.elements.model.value=p.model;form.elements.key.value='';form.elements.clear_key.checked=!!settings.keySet;form.elements.key.placeholder='请填写新提供商密钥';updateProvider();};list.append(b);
 });
}
function settingPayload(){
 const values={provider};
 ['base','model','key','tts','ttsEndpoint','ttsModel','voice','ttsKey','localVoice','speed'].forEach(k=>values[k]=form.elements[k].value);
 values.clear_key=form.elements.clear_key.checked;values.clear_ttsKey=form.elements.clear_ttsKey.checked;
 if(values.key)values.clear_key=false;if(values.ttsKey)values.clear_ttsKey=false;
 return values;
}
async function save(show=true){
 $('settingsStatus').textContent='';
 try{await api('settings',settingPayload());await getState();fillSettings();if(show)$('settingsDialog').close();return true;}
 catch(e){$('settingsStatus').textContent=e.message;return false;}
}
$('settingsBtn').onclick=()=>{createProviders();fillSettings();$('settingsStatus').textContent='';$('settingsDialog').showModal();};
form.elements.tts.onchange=updateTts;
form.elements.speed.oninput=()=>$('speedVal').textContent=Number(form.elements.speed.value).toFixed(2);
$('saveSettings').onclick=()=>save(true);
$('ccSwitchBtn').onclick=async()=>{try{await api('cc-switch',{});await getState();fillSettings();$('settingsStatus').textContent='已关联 CC Switch 的 MiniMax 模型与语音。';}catch(e){$('settingsStatus').textContent=e.message;}};
$('verifyBtn').onclick=async()=>{if(!await save(false))return;$('settingsStatus').textContent='正在测试模型…';try{const a=await api('verify',{});$('settingsStatus').textContent=a.message;}catch(e){$('settingsStatus').textContent=e.message;}};
$('voiceTestBtn').onclick=async()=>{if(!await save(false))return;$('settingsStatus').textContent='正在生成试听音频…';await playText('你好，我是蓝鲸，智能桌面的语音助手。',serial,{preview:true});$('settingsStatus').textContent='试听请求已处理。';};
$('settingsDialog').addEventListener('close',()=>{form.elements.key.value='';form.elements.ttsKey.value='';if(state!=='speaking')stopAudio();});


let agentMode=false,agentDraft=null,agentOptions=[],agentBackends=[],agentJobs=[],agentPollBusy=false,agentSeen=new Map(),noticeQueue=[];
const statusNames={pending:'已排队',queued:'待启动',running:'执行中',cancelling:'正在停止',cancelled:'已停止',complete:'已完成',failed:'未完成',blocked:'待重新确认'};
const permissionNames={'read-only':'仅查看','workspace-write':'按批准范围修改文件','native-smart':'Smart 原生权限'};
function taskActive(){return agentJobs.find(j=>['queued','running','cancelling'].includes(j.status));}
function pendingJobs(){return agentJobs.filter(j=>j.status==='pending');}
function setMode(mode){
 agentMode=mode==='computer';document.body.dataset.mode=agentMode?'computer':'defense';if(agentMode)$('computerMode').classList.remove('task-notice');
 $('defenseMode').setAttribute('aria-pressed',String(!agentMode));$('computerMode').setAttribute('aria-pressed',String(agentMode));
 $('agentArea').hidden=!agentMode;$('question').placeholder=agentMode?'说出电脑任务、补充要求或继续聊天…':'也可以输入文字…';
 if(agentMode){setPanel(true);loadAgentOptions().catch(e=>error(e.message));pollJobs(true);}
}
$('defenseMode').onclick=()=>setMode('defense');$('computerMode').onclick=()=>setMode('computer');
async function agentGet(path){
 const r=await fetch('/api/agent/'+path,{headers:{'X-Defense-Token':token}});if(!r.ok)throw new Error('无法连接后台智能体');return r.json();
}
async function loadAgentOptions(){
 if(!ready)return;
 const data=await agentGet('options');agentOptions=data.workspaces||[];agentBackends=data.backends||[];
 const sel=$('agentSpace'),prior=sel.value;sel.replaceChildren();
 for(const w of agentOptions){const opt=document.createElement('option');opt.value=w.id;opt.textContent=w.name;opt.title=w.path;sel.append(opt);}
 if(agentOptions.some(w=>w.id===prior))sel.value=prior;
 const b=$('agentBackend'),previous=b.value;b.replaceChildren();
 for(const a of agentBackends){const op=document.createElement('option');op.value=a.id;op.textContent=a.label+(a.available?'':'（待安装）');op.disabled=!a.available;op.title=a.note||'';b.append(op);}
 if(agentBackends.some(a=>a.id===previous&&a.available))b.value=previous;else b.value=agentBackends.find(a=>a.available)?.id||'';
 updateDraftUI();
}
$('agentSpace').onchange=updateDraftUI;$('agentBackend').onchange=updateDraftUI;
function updateDraftUI(){
 const target=agentDraft?.target;
 $('agentSpace').disabled=!!target;$('agentBackend').disabled=!!target;$('agentPermission').disabled=!!target;
 if(target){$('agentSpace').value=target.space_id;$('agentBackend').value=target.backend;}
 const w=agentOptions.find(x=>x.id===$('agentSpace').value),backend=agentBackends.find(a=>a.id===$('agentBackend').value),sel=$('agentPermission'),old=sel.value;
 sel.replaceChildren();
 if(target){const opt=document.createElement('option');opt.value=target.permission;opt.textContent=permissionNames[target.permission]||target.permission;sel.append(opt);sel.value=target.permission;}
 else{for(const id of backend?.permissions||[]){const opt=document.createElement('option');opt.value=id;opt.textContent=permissionNames[id]||id;sel.append(opt);}if(backend?.permissions?.includes(old))sel.value=old;}
 $('agentSpace').title=w?.path||'';$('agentPath').textContent=w?.path||'';
 $('agentBackendNote').textContent=target?'追加要求继承原任务目录、后台和权限。':backend?.note||'';
 $('followupOptions').hidden=!target;
 if(target){$('followupAction').value=agentDraft.action;const redirect=agentDraft.action==='redirect';
  $('agentHeading').textContent=redirect?'确认立即调整':'确认追加要求';
  $('followupHint').textContent=redirect?'停止旧轮次后按新要求继续，已执行操作不会回滚。':'当前轮次结束后继续，按确认顺序执行，不重复已经完成的工作。';
  $('draftApprove').textContent=redirect?'确认调整':'确认追加';
  $('draftApprove').disabled=!agentDraft.text.trim();
 }else{
  $('agentHeading').textContent='确认电脑任务';$('draftApprove').textContent='确认并执行';
  $('draftApprove').disabled=!!taskActive()||pendingJobs().length>0||!backend?.available||!agentDraft?.text?.trim();
 }
}
$('followupAction').onchange=()=>{if(agentDraft?.target){agentDraft.action=$('followupAction').value;updateDraftUI();}};
function makeText(tag,cls,txt){const el=document.createElement(tag);el.className=cls;el.textContent=txt;return el;}
function renderJobs(){
 const box=$('agentJobs'),openIds=new Set([...box.querySelectorAll('details[open]')].map(e=>e.dataset.id));box.replaceChildren();
 if(!agentJobs.length){box.append(makeText('p','agent-empty','请直接说出要电脑执行的任务。'));updateDraftUI();return;}
 const active=taskActive(),pending=pendingJobs();
 if(active||pending.length){const hdr=makeText('div','task-queue-summary',active?('正在执行 · '+pending.length+' 项追加排队'):pending.length+' 项追加等待执行');box.append(hdr);}
 // Show active task and all pending items first; keep recently finished results beneath them.
 const live=agentJobs.filter(j=>['queued','running','cancelling','pending'].includes(j.status)).sort((a,b)=>a.created-b.created);
 const old=agentJobs.filter(j=>!live.includes(j)).slice(0,4);
 for(const j of [...live,...old]){
  const card=document.createElement('details');card.className='agent-job';card.dataset.status=j.status;card.dataset.id=j.id;
  card.open=openIds.has(j.id)||j.id===active?.id||(!active&&j.id===agentJobs[0]?.id);
  const title=(j.kind==='append'?'追加 · ':j.kind==='redirect'?'调整 · ':'')+j.prompt;
  const summary=document.createElement('summary');summary.append(makeText('span','agent-title',title),makeText('span','agent-status',statusNames[j.status]||j.status));card.append(summary);
  card.append(makeText('p','agent-detail',j.space+' · '+(agentBackends.find(a=>a.id===j.backend)?.label||j.backend)+' · '+j.detail));
  if(j.result)card.append(makeText('p','agent-result',j.result));
  const controls=document.createElement('div');controls.className='agent-job-actions';
  if(['queued','running','cancelling'].includes(j.status)){
   const add=makeText('button','secondary','追加要求');add.disabled=j.status==='cancelling';add.onclick=()=>proposeTask('',j,'append',true);controls.append(add);
   const stop=makeText('button','secondary','停止任务');stop.onclick=()=>stopTask(j.id);controls.append(stop);
  }else if(j.status==='pending'){
   const stop=makeText('button','secondary','取消此追加');stop.onclick=()=>stopTask(j.id);controls.append(stop);
  }else if(j.status==='complete'&&!active&&j.id===agentJobs[0]?.id){const add=makeText('button','secondary','接着做');add.onclick=()=>proposeTask('',j,'append',true);controls.append(add);}
  if(controls.childNodes.length)card.append(controls);box.append(card);
 }
 updateDraftUI();
}
async function pollJobs(force=false){
 if(!ready||agentPollBusy||(!force&&!agentMode&&!taskActive()&&!pendingJobs().length))return;
 agentPollBusy=true;
 try{
  const data=await agentGet('jobs');const next=data.jobs||[];let changed=JSON.stringify(next)!==JSON.stringify(agentJobs);
  for(const j of next){
   const before=agentSeen.get(j.id);agentSeen.set(j.id,j.status);
   if(before&&before!==j.status&&['complete','failed','cancelled','blocked'].includes(j.status)){
    const continuing=next.some(k=>k.root_id===j.root_id&&k.id!==j.id&&['queued','running','pending','cancelling'].includes(k.status));
    let msg='';
    if(j.status==='complete')msg=continuing?'上一轮任务完成，后台正在继续已确认的追加要求。':'电脑任务已完成，结果在右侧记录中。';
    else if(j.status==='cancelled')msg=continuing?'旧轮次已停止，按新的要求继续。':'电脑任务已停止。';
    else if(j.status==='failed')msg='当前任务未完成，后续要求已暂停，请查看原因。';
    else msg='追加要求已暂停，请重新确认。';
    if(call&&msg&&!noticeQueue.includes(msg))noticeQueue.push(msg);
    if(!agentMode)$('computerMode').classList.add('task-notice');
   }
  }
  agentJobs=next;if(changed)renderJobs();maybeNotice();
 }catch(e){if(agentMode&&!agentJobs.length)error(e.message);}
 finally{agentPollBusy=false;}
}
setInterval(pollJobs,1000);
function maybeNotice(){
 if(!noticeQueue.length||!call||state!=='waiting'||speech)return;
 const msg=noticeQueue.shift();speakLocal(msg);
}
setInterval(maybeNotice,300);
async function speakLocal(text){
 if(['speaking','thinking','preparing','transcribing'].includes(state))interrupt();
 const seq=serial;ctl=new AbortController();const signal=ctl.signal;
 if(!call){appendMessage('assistant',text).task=true;setState('idle');return;}
 try{
  setState('preparing');const r=await api('tts',{text},{signal,blob:true});const blob=await r.blob();
  if(seq!==serial)return;await streamAudio({text,blob,task:true},signal,seq);
  if(seq===serial){if(currentReply){currentReply.task=true;mark(currentReply,'');currentReply=null;}setState(call?'waiting':'idle');}
 }catch(e){if(seq!==serial||signal.aborted)return;appendMessage('assistant',text,'仅文字').task=true;setState(call?'waiting':'idle');}
}
function proposeTask(text,target=null,action='append',focus=false){
 agentDraft={text,target,action};$('agentPrompt').value=text;$('agentDraft').hidden=false;$('agentArea').hidden=false;setPanel(true);updateDraftUI();
 if(focus)$('agentPrompt').focus();
}
function resetDraft(){agentDraft=null;$('agentDraft').hidden=true;updateDraftUI();}
$('agentPrompt').oninput=()=>{if(agentDraft){agentDraft.text=$('agentPrompt').value;updateDraftUI();}};
$('draftReject').onclick=resetDraft;
$('draftApprove').onclick=async()=>{
 if(!agentDraft||!agentDraft.text.trim())return;const draft=agentDraft;
 if(!draft.target&&(taskActive()||pendingJobs().length||!agentBackends.find(a=>a.id===$('agentBackend').value)?.available))return;
 const w=agentOptions.find(x=>x.id===$('agentSpace').value);
 if(!draft.target&&!w){error('请选择工作目录');return;}
 $('draftApprove').disabled=true;
 try{
  const payload=draft.target?{id:draft.target.id,prompt:draft.text,action:draft.action,confirmed:true}:{prompt:draft.text,space:w.id,backend:$('agentBackend').value,permission:$('agentPermission').value,confirmed:true};
  const {job}=await api(draft.target?'agent/followup':'agent/jobs',payload);
  resetDraft();agentJobs=[job,...agentJobs.filter(j=>j.id!==job.id)];agentSeen.set(job.id,job.status);renderJobs();pollJobs(true);
  const msg=draft.target?(draft.action==='redirect'?'已确认调整，旧轮次停止后再执行新要求。':'已确认追加，将按顺序继续执行。'):'任务已交给后台智能体，我还可以继续和你通话。';
  if(!speech&&(state==='waiting'||state==='idle'))speakLocal(msg);
  else appendMessage('assistant',msg).task=true;
 }catch(e){error(e.message);updateDraftUI();}
};
async function stopTask(id){
 try{const {job}=await api('agent/cancel',{id});agentJobs=agentJobs.map(j=>j.id===id?job:j);renderJobs();pollJobs(true);}
 catch(e){error(e.message);}
}
function routeTurn(text,seq=serial){
 const tool=desktopCommand(text);
 if(tool){
  appendMessage('user',text).task=true;
  setState(call?'waiting':'idle');
  return openDesktopTool(tool.action,tool.group);
 }
 if(!agentMode)return answerTurn(text,seq);
 if(/^(普通问答|语音聊天)[:：，,]/.test(text))return answerTurn(text.replace(/^[^:：，,]+[:：，,]\s*/,''),seq);
 if(/^(聊天|闲聊)[:：，,]/.test(text))return answerTurn(text.replace(/^[^:：，,]+[:：，,]\s*/,''),seq,true);
 const j=taskActive(),last=agentJobs[0],clean=text.trim();
 const statusQ=/(任务|后台|智能体).{0,12}(进度|状态|怎么样|完成|做到哪|还有多久)|^(进度如何|任务进度|做到哪了|完成了吗|好了吗|还要多久)[？?。！!]*$/;
 const stopQ=/^(请|帮我|蓝鲸[，, ]*)?(停止|取消|中止|结束)(这个|该|电脑|当前|后台)?任务[。！!？?]*$/;
 const redirectQ=/^(立即调整|调整任务|改成|改为|换成|不要做原来的|停止当前改做)[：:，, ]*/;
 const appendQ=/^(补充要求|补充|追加要求|追加|再加一个要求|再补充|另外|再帮我)[：:，, ]*/;
 if(statusQ.test(clean)){
  appendMessage('user',clean).task=true;return speakLocal(j?'当前任务'+(statusNames[j.status]||j.status)+'，'+(pendingJobs().length?'还有'+pendingJobs().length+'项追加要求排队。':'你可以继续通话。'):last?'最近的任务'+(statusNames[last.status]||last.status)+'，结果在右侧。':'目前没有电脑任务。');
 }
 if(stopQ.test(clean)){
  appendMessage('user',clean).task=true;if(j){stopTask(j.id);return speakLocal('已请求停止后台任务，同时取消已排队的追加。');}return speakLocal('目前没有运行中的电脑任务。');
 }
 const target=j||((appendQ.test(clean)||redirectQ.test(clean))&&last?.status==='complete'?last:null);
 if(target&&(appendQ.test(clean)||redirectQ.test(clean)||/^(请|帮我|你帮我|你去|把|打开|修改|整理|继续做|再做|查找|读取|创建|输出|检查)/.test(clean))){
  appendMessage('user',clean).task=true;const action=redirectQ.test(clean)?'redirect':'append';const detail=clean.replace(action==='redirect'?redirectQ:appendQ,'').trim();
  proposeTask(detail,target,action,!detail);
  return speakLocal(action==='redirect'?'请确认立即调整；旧任务会先停止，再按新要求继续。':'已准备追加，请确认。当前任务继续执行。');
 }
 if(j||/^(你好|您好|谢谢|你是谁|你觉得|你能做什么|什么是|为什么|你喜欢)/.test(clean))return answerTurn(text,seq,true);
 appendMessage('user',clean).task=true;proposeTask(clean);return speakLocal('请确认右侧的任务内容、目录和权限，再让智能体执行。');
}

window.addEventListener('beforeunload',hangup);
(async()=>{try{await getState();ready=true;setState('idle');updateControls();pollJobs(true);}catch(e){error('服务器未启动，请双击启动蓝鲸AI助手.command。');setState('idle');}})();

// 只预填草稿。用户手动发送后才进入对话。
window.prepareDailyQuestion = text => {
 if(!ready || call || connecting || q.value.trim() || agentDraft || document.querySelector('dialog[open]')) return false;
 setMode('defense');setPanel(true);
 q.value = text; updateControls();q.focus();
 return true;
};

// 壁纸与完整窗口复用一个页面，切换时保留对话和未发出的草稿。
window.wallpaperMode = compact => {
 document.body.classList.toggle('wallpaper',compact);
 if(compact){
  document.querySelectorAll('dialog[open]:not(#desktopDialog)').forEach(d=>d.close());
  setMode('defense');setPanel(true);
 }
 const active=document.querySelector('.pet.active');
 if(compact)active?.pause();else active?.play().catch(()=>{});
 $('chatEmpty').textContent=compact?'可以直接打电话，或在下方输入问题':'通话记录会自动显示在这里';
 const log=$('chatLog');log.scrollTop=log.scrollHeight;
};
