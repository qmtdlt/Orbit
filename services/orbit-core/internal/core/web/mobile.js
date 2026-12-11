"use strict";
const el = id => document.getElementById(id);
const content = el("content");
const initial = new URLSearchParams(location.hash.slice(1)).get("pair");
if (initial) history.replaceState(null, "", location.pathname);
let invite = initial;
let generation = 0;
let paired = false;
async function api(path, data) {
  const res = await fetch(path, data === undefined ? {} : {
    method: "POST", headers: {"Content-Type":"application/json"}, body: JSON.stringify(data)
  });
  const result = await res.json();
  if (!res.ok) throw Object.assign(new Error(result.error || "请求失败"), {status:res.status});
  return result;
}
function show(text) { el("status").textContent = text; }
function node(tag, text) { const n = document.createElement(tag); n.textContent = text; return n; }
function row(title, detail, hash) {
  const a = document.createElement("a");
  a.className = "row"; a.href = hash;
  a.append(node("strong",title),node("small",detail));
  return a;
}
async function poll(ticket, code) {
  show("请在电脑上核对确认码 " + code + "，点击「允许读取聊天」。");
  while (true) {
    const r = await api("/pair/status", {ticket});
    if (r.status === "paired") {
      sessionStorage.removeItem("orbit-request"); invite=null; await start(); return;
    }
    await new Promise(done => setTimeout(done, 1800));
  }
}
function fail(err) {
  show(err.message === "Failed to fetch" ? "连接中断。请检查 Tailscale 和电脑上的 Orbit Core。" : err.message);
  el("retry").hidden = false;
}
el("claim").onsubmit = async e => {
  e.preventDefault(); el("claim").hidden = true;
  try {
    const r = await api("/pair/request",{invite,name:el("name").value.trim()});
    sessionStorage.setItem("orbit-request", JSON.stringify(r));
    await poll(r.ticket,r.code);
  } catch(err) { if(err.status===403)sessionStorage.removeItem("orbit-request");fail(err); }
};
async function start() {
  el("retry").hidden = true;
  try {
    const host = await api("/v1/host");
    paired=true; el("claim").hidden=true; document.querySelector(".mode").textContent=host.name+" · 只读";
    await browse();
  } catch(err) {
    if(err.status!==401){fail(err);return}
    paired=false; content.replaceChildren();el("heading").textContent="连接到电脑";el("back").hidden=true;
    const saved=sessionStorage.getItem("orbit-request");
    if (saved && !invite) {
      const r=JSON.parse(saved);
      try {await poll(r.ticket,r.code);}catch(e){if(e.status===403)sessionStorage.removeItem("orbit-request");fail(e)}return;
    }
    el("claim").hidden=!invite;
    show(invite ? "输入设备名称，随后在电脑上确认。" : "请在电脑上打开 Orbit 设备管理页，生成二维码并用手机扫描。");
  }
}
async function browse() {
  const seq=++generation;
  const [project,session]=location.hash.slice(1).split("/").map(x=>x||"");
  el("back").hidden=!project; el("retry").hidden=true;content.replaceChildren();
  el("heading").textContent=session?"聊天记录":project?"会话":"项目";
  show("正在从本机 Codex 读取…");
  try {
    const path=session?"/v1/sessions/"+session+"/events":project?"/v1/projects/"+project+"/sessions":"/v1/projects";
    const rows=await api(path);
    if(seq!==generation)return;
    const frag=document.createDocumentFragment();
    for(const item of rows) {
      if(session){
        const article=document.createElement("article");article.className="message "+item.role;
        article.append(node("small",item.role==="user"?"你":"Codex"),document.createTextNode(item.text));
        frag.append(article);
      } else if(project){
        const when=new Date(item.updatedAt);
        frag.append(row(item.title,Number.isNaN(when.getTime())?"":when.toLocaleString(),"#"+project+"/"+encodeURIComponent(item.id)));
      } else frag.append(row(item.name,item.count+" 个会话 · "+item.path,"#"+encodeURIComponent(item.id)));
    }
    content.replaceChildren(frag);
    show(session ? rows.length+" 条文字消息，按时间顺序显示。" : project ? rows.length+" 个 Codex 会话" : rows.length+" 个项目");
  } catch(err){if(seq!==generation)return;if(err.status===401){await start();return}fail(err)}
}
el("back").onclick=()=>{const [p,s]=location.hash.slice(1).split("/");location.hash=s?p:""};
el("retry").onclick=start;
window.addEventListener("hashchange",()=>{if(paired)browse()});
start();
