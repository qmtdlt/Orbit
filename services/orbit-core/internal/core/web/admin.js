"use strict";
const el=id=>document.getElementById(id);
async function api(path,data){
  const res=await fetch(path,data===undefined?{}:{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(data)});
  const value=await res.json();if(!res.ok)throw new Error(value.error||"请求失败");return value;
}
function status(text){el("status").textContent=text}
let current="", shown="";
async function refresh(){
  const state=await api("/state");
  current=state.pending?.id||"";
  el("approval").hidden=!current;
  if(current){
    el("qr").hidden=true;
    el("who").textContent=state.pending.name;el("code").textContent=state.pending.code;
  }
  const key=JSON.stringify(state.devices);
  if(key!==shown){
    shown=key;el("devices").replaceChildren();
    if(!state.devices.length)el("devices").textContent="暂无已配对设备";
    for(const d of state.devices){
      const card=document.createElement("div");card.className="row";
      const title=document.createElement("strong");title.textContent=d.name;
      const button=document.createElement("button");button.className="quiet";button.textContent="撤销访问";
      button.onclick=async()=>{try{await api("/revoke",{id:d.id});await refresh()}catch(e){status(e.message)}};
      const permission=document.createElement("button");
      permission.textContent=d.canPrompt?"关闭提问权限":"允许提问";
      permission.onclick=async()=>{
        try{await api("/prompt-permission",{id:d.id,allow:!d.canPrompt});await refresh()}catch(e){status(e.message)}
      };
      const actions=document.createElement("div");actions.className="actions";actions.append(permission,button);
      card.append(title,actions);el("devices").append(card);
    }
  }
}
el("invite").onclick=async()=>{
  try{const v=await api("/invite",{});el("image").src=v.image;el("link").href=v.link;el("qr").hidden=false;status("");await refresh()}catch(e){status(e.message)}
};
async function decide(approve){
  const id=current;if(!id)return;
  try{await api("/decision",{id,approve});status(approve?"配对完成，手机现在可以读取聊天。":"已拒绝");await refresh()}catch(e){status(e.message)}
}
el("allow").onclick=()=>decide(true);el("deny").onclick=()=>decide(false);
async function tick(){try{await refresh()}catch(e){status(e.message)}finally{setTimeout(tick,1800)}}tick();
