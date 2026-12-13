"use strict";
const el=id=>document.getElementById(id);
async function api(path,data){
  const res=await fetch(path,data===undefined?{}:{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(data)});
  const value=await res.json();if(!res.ok)throw new Error(value.error||"请求失败");return value;
}
function status(text){el("status").textContent=text}
let current="", shown="";
let workspaceKey="", workspaceTrusted=false;
function permissionNote(){
  el("share-note").textContent=!el("pair-share").checked?"":
    "可查看设备、限制或撤销普通客户端访问。"+(el("pair-prompt").checked?"可授予提问权限。":"")+
    (workspaceTrusted?"":"配对后自动加入管理端的电脑列表，可邀请其他客户端访问。");
}
el("pair-prompt").onchange=el("pair-share").onchange=permissionNote;
function showWorkspace(space){
  const key=JSON.stringify(space);
  if(key===workspaceKey)return;
  workspaceKey=key;
  workspaceTrusted=!!space?.trusted;
  el("workspace").hidden=!space;
  if(!space)return;
  const trusted=!!space.trusted;
  el("workspace-code").textContent="工作空间指纹 "+space.code;
  el("workspace-message").textContent=trusted?
    (space.prompt?"已信任，可授予读取和提问权限。":"已信任，仅允许新客户端读取。"):
    "请核对管理端「设备与授权 → 高级设置」中的指纹。信任后，管理端可让现有及未来的客户端读取这台电脑的对话。";
  el("workspace-option").hidden=el("workspace-allow").hidden=trusted;
  el("workspace-prompt").checked=false;
  el("workspace-deny").textContent=trusted?"解除信任":"拒绝";
  async function decideSpace(approve){
    if(trusted&&!confirm("解除信任后，通过工作空间加入的客户端将无法访问这台电脑。继续吗？"))return;
    try{
      await api("/workspace",{id:space.id,approve,prompt:el("workspace-prompt").checked,disconnect:trusted});
      await refresh();
    }catch(e){status(e.message)}
  }
  el("workspace-allow").onclick=()=>decideSpace(true);
  el("workspace-deny").onclick=()=>decideSpace(false);
}
async function refresh(){
  const state=await api("/state");
  showWorkspace(state.workspace);
  const pending=state.pending?.id||"";
  if(current!==pending){
    el("pair-prompt").checked=el("pair-share").checked=false;
  }
  current=pending;
  el("approval").hidden=!current;
  if(current){
    permissionNote();
    el("qr").hidden=true;
    el("who").textContent=state.pending.name;el("code").textContent=state.pending.code;
  }
  const key=JSON.stringify([state.devices,state.workspace]);
  if(key!==shown){
    shown=key;el("devices").replaceChildren();
    if(!state.devices.length)el("devices").textContent="暂无已配对设备";
    for(const d of state.devices){
      const card=document.createElement("div");card.className="row";
      const title=document.createElement("strong");title.textContent=d.name+(d.workspaceKey?" · 受管理":d.canManage||state.workspace?.id===d.id?" · 管理端":"");
      const button=document.createElement("button");button.className="quiet";button.textContent="撤销访问";
      button.onclick=async()=>{if(state.workspace?.trusted && state.workspace.id===d.id && !confirm("撤销管理端也将解除本机的工作空间信任。继续吗？"))return;try{await api("/revoke",{id:d.id});await refresh()}catch(e){status(e.message)}};
      const permission=document.createElement("button");
      permission.textContent=d.canPrompt?"关闭提问权限":"允许提问";
      permission.onclick=async()=>{
        try{await api("/prompt-permission",{id:d.id,allow:!d.canPrompt});await refresh()}catch(e){status(e.message)}
      };
      const actions=document.createElement("div");actions.className="actions";actions.append(permission,button);
      if(!d.workspaceKey){
        const management=document.createElement("button");
        management.textContent=d.canManage?"关闭远程管理":"允许远程管理";
        management.onclick=async()=>{
          if(!d.canManage&&!confirm("允许此设备管理普通客户端授权，并在没有工作空间时自动共享这台电脑？"))return;
          try{await api("/management",{id:d.id,allow:!d.canManage});await refresh()}catch(e){status(e.message)}
        };
        actions.prepend(management);
      }
      card.append(title,actions);el("devices").append(card);
    }
  }
}
el("copy-link").onclick=async()=>{
  const field=el("link-text");
  try{
    await navigator.clipboard.writeText(el("link").href);
    status("已复制，请在 Orbit 添加设备时粘贴。");
  }catch{
    field.hidden=false;field.value=el("link").href;field.select();status("请手动复制选中的链接。");
  }
};
el("invite").onclick=async()=>{
  el("link-text").hidden=true;el("link-text").value="";
  try{const v=await api("/invite",{});el("image").src=v.image;el("link").href=v.link;el("qr").hidden=false;status("");await refresh()}catch(e){status(e.message)}
};
async function decide(approve){
  const id=current;if(!id)return;
  const prompt=approve&&el("pair-prompt").checked, manage=approve&&el("pair-share").checked;
  try{
    await api("/decision",{id,approve,prompt,manage});
    status(approve?"配对完成，已允许"+["读取",prompt&&"提问",manage&&"远程管理"].filter(Boolean).join("、")+"。":"已拒绝");
    await refresh();
  }catch(e){status(e.message)}
}
el("allow").onclick=()=>decide(true);el("deny").onclick=()=>decide(false);
async function tick(){try{await refresh()}catch(e){status(e.message)}finally{setTimeout(tick,1800)}}tick();
