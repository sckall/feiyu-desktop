// Both speech transcripts and typed turns pass through this local router first.
function desktopCommand(text){
 let s=text.replace(/[\s，,！!。？?、]/g,'').replace(/^(?:小?蓝鲸)?(?:请你|请)?(?:能不能|可以|能)?(?:帮我|给我|替我)?/,'').replace(/(?:好吗|可以吗|吧|吗|一下)$/, '');
 s=s.replace(/^把((?:我的|电脑的|电脑|Mac)?桌面(?:上)?(?:的)?(?:所有|全部)?(?:图片|照片|文档|视频|音频|音乐|压缩包|文件)?)(整理|收拾|分类|归类|归档)(?:好|一下|下)?$/i,'$2$1');
 if(/^(撤销|撤回|恢复|还原)(上次|上一次|刚才的|最近一次)?(的)?(桌面整理|整理桌面|整理|桌面文件)$/.test(s))return {action:'undo'};
 const m=s.match(/^(整理整理|整理|收拾|分类|归类|归档|查看|列出|看看|看下|显示)(?:一下|下)?(?:我的|电脑的|电脑|Mac)?桌面(?:上)?(?:的)?(?:所有|全部)?(图片|照片|文档|视频|音频|音乐|压缩包|文件)?$/i);
 if(!m)return null;
 const g=m[2]||'';
 return {action:/^(查看|列出|看看|看下|显示)$/.test(m[1])?'list':'organize',group:({照片:'图片',音乐:'音频',文件:''})[g]??g};
}

let desktopGeneration=0, desktopBusy=false;
async function openDesktopTool(action='',group=''){
 if(desktopBusy)return;
 const dialog=$('desktopDialog'), title=$('desktopTitle'),files=$('desktopFiles'),summary=$('desktopSummary');
 const apply=$('desktopApply'),select=$('desktopSelect'),nav=$('desktopActions'),close=$('desktopClose');
 const generation=++desktopGeneration;
 const current=()=>generation===desktopGeneration && dialog.open;
 const undo=action==='undo',list=action==='list';
 files.replaceChildren();select.hidden=apply.hidden=true;nav.hidden=!!action;
 close.disabled=false;
 $('desktopHang').hidden=!call;
 title.textContent=({organize:'整理预览',undo:'撤销上次整理',list:'桌面文件'})[action]||'桌面工具';
 if(!dialog.open){resetVAD();dialog.showModal();}
 summary.textContent=action?'正在读取本机文件名…':'仅查看桌面顶层的图片、文档、视频、音频与压缩包。文件留在本机，移动前可逐项勾选。';
 if(!action)return;
 try{
  const data=await api('desktop/'+action,{group});
  if(!current())return;
  const count=data.items.length;
  summary.textContent=(count?(list?'可分类文件 '+count+' 项':undo?'移回桌面，共 '+count+' 项':'移至桌面 / 蓝鲸整理 / 对应分类'):(undo?'没有可还原的文件':'没有符合条件的文件'))+(data.skipped?' · 已跳过 '+data.skipped+' 项':'');
  if(!count){nav.hidden=false;return;}
  const checks=[];
  function update(){
   const n=checks.filter(x=>x.checked).length;
   apply.textContent=(undo?'确认还原':'确认移动')+' '+n+' 项';apply.disabled=!n;
   select.textContent=n===count?'取消全选':'全选';
  }
  data.items.forEach(({name,group},index)=>{
   const row=document.createElement('label'),label=document.createElement('span'),kind=document.createElement('small');
   if(!list){
    const check=document.createElement('input');check.type='checkbox';check.checked=true;check.onchange=update;
    checks.push(check);row.append(check);
   }
   label.textContent=name;label.title=name;kind.textContent=group;
   row.append(label,kind);files.append(row);
  });
  if(list)return;
  apply.hidden=select.hidden=false;update();
  select.onclick=()=>{const all=checks.every(x=>x.checked);checks.forEach(x=>x.checked=!all);update();};
  apply.onclick=async()=>{
   if(desktopBusy||!current())return;
   const selected=checks.flatMap((x,i)=>x.checked?[i]:[]);
   if(!selected.length)return;
   desktopBusy=true;apply.disabled=select.disabled=close.disabled=true;checks.forEach(x=>x.disabled=true);
   try{
    const result=await api('desktop/apply',{confirmed:true,plan:data.plan,selected});
    const message=(undo?'已还原 ':'已整理 ')+result.moved+' 个文件'+(result.skipped.length?'，跳过 '+result.skipped.length+' 个冲突或变更的文件':'')+'。';
    appendMessage('assistant',message).task=true;
    summary.textContent=message+(undo?'':'可从桌面工具撤销。');
    files.replaceChildren();
    for(const name of result.skipped){const row=document.createElement('div');row.textContent='跳过 · '+name;files.append(row);}
   }catch(e){summary.textContent=e.message;files.replaceChildren();}
   finally{desktopBusy=false;apply.hidden=select.hidden=true;nav.hidden=false;close.disabled=select.disabled=false;}
  };
 }catch(e){if(current()){summary.textContent=e.message;nav.hidden=false;}}
}

document.getElementById('desktopTools').onclick=()=>openDesktopTool();
document.getElementById('desktopHang').onclick=()=>{hangup();$('desktopHang').hidden=true;};
document.getElementById('desktopClose').onclick=()=>$('desktopDialog').close();
document.getElementById('desktopDialog').oncancel=e=>{if(desktopBusy)e.preventDefault();};
document.getElementById('desktopDialog').onclose=()=>{if(!$('desktopDialog').open){desktopGeneration++;resetVAD();}};
document.querySelectorAll('#desktopActions button').forEach(b=>b.onclick=()=>openDesktopTool(b.dataset.tool));
