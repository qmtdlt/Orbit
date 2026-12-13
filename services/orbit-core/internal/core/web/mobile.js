"use strict";
const el = id => document.getElementById(id);
const content = el("content");
const initial = new URLSearchParams(location.hash.slice(1)).get("pair");
if (initial) history.replaceState(null, "", location.pathname);
let invite = initial;
let generation = 0;
let paired = false;
let follow = null;
let hostName = "";
let deviceId = "";
let chatDelivery = false;
async function api(path, data, signal, keepalive = false) {
  const res = await fetch(path, data === undefined ? {signal} : {
    method: "POST", headers: {"Content-Type":"application/json", "X-Orbit-Permissions":"1"}, body: JSON.stringify(data), signal, keepalive
  });
  const result = await res.json();
  if (!res.ok) throw Object.assign(new Error(result.error || "请求失败"), {status:res.status, code:result.code});
  return result;
}
function show(text) { if (el("status").textContent !== text) el("status").textContent = text; }
function node(tag, text) { const n = document.createElement(tag); n.textContent = text; return n; }
function row(title, detail, hash) {
  const a = document.createElement("a");
  a.className = "row"; a.href = hash;
  a.append(node("strong",title),node("small",detail));
  return a;
}
async function poll(ticket, code) {
  show("请在电脑上核对确认码 " + code + "，勾选权限后点击「确认配对」。");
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
    chatDelivery = host.chatDelivery === "1";
    paired=true; el("claim").hidden=true; hostName=host.name; deviceId=host.deviceId || "";
    document.querySelector(".mode").textContent=hostName+(host.mode==="prompt"?" · 可提问":" · 只读");
    await browse();
  } catch(err) {
    if(err.status!==401){fail(err);return}
    paired=false; content.replaceChildren();el("writer").hidden=true;el("question").value="";el("heading").textContent="连接到电脑";el("back").hidden=true;
    document.querySelector(".mode").textContent="只读工作区";
    const saved=sessionStorage.getItem("orbit-request");
    if (saved && !invite) {
      const r=JSON.parse(saved);
      try {await poll(r.ticket,r.code);}catch(e){if(e.status===403)sessionStorage.removeItem("orbit-request");fail(e)}return;
    }
    el("claim").hidden=!invite;
    show(invite ? "输入设备名称，随后在电脑上确认。" : "请在电脑上打开 Orbit 设备管理页，生成二维码并用手机扫描。");
  }
}

function canSend(view) {
  const state = view.writer?.state;
  return !view.loadingImage && (state === "available" || state === "ready" || (state === "busy" && chatDelivery));
}

function displayWriter(view) {
  const state = view.writer?.state;
  el("writer").hidden = !state;
  if (!state) return;
  document.querySelector(".mode").textContent = hostName + (state === "readOnly" ? " · 只读" : " · 可提问");
  el("compose").hidden = state === "readOnly";
  el("send").disabled = view.working || !canSend(view);
  el("steer").hidden = !chatDelivery || view.writer.serialDelivery || state !== "busy";
  el("steer").disabled = view.working || !!view.pending || view.loadingImage;
  el("media-controls").hidden = !chatDelivery;
  el("picture").disabled = view.working || !!view.pending;
  const picture = view.pending?.image || view.image;
  el("preview").hidden = !picture;
  if (picture) el("preview").src = "data:" + picture.mimeType + ";base64," + picture.data;
  else el("preview").removeAttribute?.("src");
  el("remove-picture").hidden = !picture || !!view.pending;
  const approvals = el("tool-permissions");
  approvals.replaceChildren();
  for (const item of view.writer.permissions || []) {
    const group = document.createElement("fieldset");
    group.append(node("legend", "待批准 · " + item.title));
    if (item.detail) group.append(node("pre", item.detail));
    const choices = [...item.options];
    if (!choices.some(choice => choice.kind.startsWith("reject"))) {
      choices.push({name:"取消这项操作", optionId:""});
    }
    for (const choice of choices) {
      const button = node("button", choice.name);
      button.type = "button";
      button.disabled = view.working;
      button.onclick = () => writeAction("permission", {id:item.id, optionId:choice.optionId});
      group.append(button);
    }
    approvals.append(group);
  }
  const list = el("outbox");
  list.replaceChildren();
  for (const item of view.writer?.outbox || []) {
    const delivering = view.writer.delivering === item.id;
    const row = node("li", (item.failed ? "投递未确认" : delivering ? "正在投递" : "待发送") + " · " + (item.text || item.files?.map(file => file.name).join("、") || "图片").slice(0,80) + " ");
    for (const action of item.failed ? ["retry","remove"] : ["remove"]) {
      const button = node("button", action === "retry" ? "重试" : "移除");
      button.type = "button"; button.className = "quiet"; button.disabled = delivering || view.working;
      button.onclick = () => writeAction("outbox", {id:item.id, action});
      row.append(button);
    }
    list.append(row);
  }
  el("question").readOnly = view.working || !!view.pending;
  el("send").textContent = view.pending && !view.working ? "重试同一条" : chatDelivery && state === "busy" ? "排队发送" : "发送";
  const hints = {
    readOnly:"此设备只读，请在电脑上开启提问权限。",
    opening:"正在连接会话…",
    occupied:"其他设备正在使用此对话，暂时无法发送。"
  };
  el("write-note").textContent = hints[state] || view.note ||
    (view.pending ? "上次发送尚未确认，可以用原编号重试。" : state === "busy" ? "正在回复…" : "");
}

function clearPending(view, sent) {
  const pending = view.pending;
  if (!pending) return;
  const stored = JSON.parse(sessionStorage.getItem(view.storage) || "null");
  if (stored?.requestId === pending.requestId) sessionStorage.removeItem(view.storage);
  // The same session may have reopened while its request was in flight.
  if (follow?.storage === view.storage && follow.pending?.requestId === pending.requestId) {
    follow.pending = null;
    follow.image = sent ? null : pending.image;
    if (sent) {
      el("question").value = "";
      el("picture").value = "";
    }
    if (follow !== view && !follow.leaving) displayWriter(follow);
  }
  view.pending = null;
}

async function writeAction(action, extra = {}) {
  const view = follow;
  if (!view?.writer || view.working || view.leaving) return;
  if (action === "prompts" && (!canSend(view) || (!view.pending && !el("question").value.trim() && !view.image))) return;
  const acquiring = action === "prompts" && view.writer.state === "available";
  const retry = !!view.pending;
  view.working = true;
  view.note = acquiring ? "正在连接会话…" : action === "prompts" ? "正在发送…" : "";
  view.revision++;
  const request = new AbortController();
  const timeout = setTimeout(() => request.abort(), 90000);
  let submitted = false;
  try {
    if (action === "prompts" && !view.pending) {
      const pending = {requestId:crypto.randomUUID(), text:el("question").value.trim()};
      if (chatDelivery) pending.mode = extra.mode || "queue";
      if (view.image) pending.image = view.image;
      sessionStorage.setItem(view.storage, JSON.stringify(pending));
      view.pending = pending;
    }
    displayWriter(view);
    if (acquiring) {
      view.writer = await api(view.base + "/takeover", {}, request.signal);
      if (!view.pending) { view.note = ""; return; } // The previous attempt was acknowledged.
      if (!view.writer.lease || !canSend(view)) throw new Error("会话尚未就绪，请稍后发送。");
      view.note = "正在发送…";
      if (view === follow && !view.leaving) displayWriter(view);
    }
    const body = {lease:view.writer.lease, ...(action === "prompts" ? view.pending : extra)};
    submitted = true;
    const result = await api(view.base + "/" + action, body, request.signal);
    if (action === "prompts") {
      clearPending(view, true);
      view.note = result.id ? "电脑已接收。" : "已发送。";
    }
    if (action === "permission") view.writer.permissions = view.writer.permissions?.filter(p => p.id !== extra.id);
  } catch (err) {
    // A failed acquisition never submitted this draft. A lost prompt receipt
    // must retain the original request ID, even if a new lease is needed.
    if (action === "prompts" && (submitted ? [400,413,429,507].includes(err.status) : !retry)) clearPending(view, false);
    if (err.code === "session_occupied") {
      view.writer = {state:"occupied"};
    } else if (err.code === "thread_active_writer") {
      view.note = "电脑正在使用此对话，请稍后再发送。";
    } else {
      view.note = err.status || err.name === "Error" ? err.message : "连接中断，请恢复连接后重试。";
    }
  } finally {
    clearTimeout(timeout);
    view.working = false;
    view.revision++;
    if (view.leaving) releaseWriter(view);
    else if (view === follow) {
      displayWriter(view);
      syncFollow();
    }
  }
}
el("steer").onclick = () => writeAction("prompts", {mode:"steer"});
async function selectImage(file) {
  const view = follow;
  if (!view || !file || view.working || view.pending) return;
  const version = view.imageVersion = (view.imageVersion || 0) + 1;
  view.loadingImage = true; displayWriter(view);
  try {
    const bitmap = await createImageBitmap(file);
    const scale = Math.min(1, 2000 / Math.max(bitmap.width, bitmap.height));
    const canvas = document.createElement("canvas");
    canvas.width = Math.max(1, Math.round(bitmap.width * scale));
    canvas.height = Math.max(1, Math.round(bitmap.height * scale));
    const ctx = canvas.getContext("2d");
    ctx.fillStyle = "white"; ctx.fillRect(0, 0, canvas.width, canvas.height);
    ctx.drawImage(bitmap, 0, 0, canvas.width, canvas.height); bitmap.close();
    const data = canvas.toDataURL("image/jpeg", 0.8).split(",")[1];
    if (data.length > 3 * 1024 * 1024) throw new Error("图片过大，请裁剪后重试。");
    if (view.imageVersion === version) {view.image = {type:"image", mimeType:"image/jpeg", data}; view.note = "";}
  } catch (error) { view.note = error.message || "无法读取图片。"; }
  finally { if (view.imageVersion === version) view.loadingImage = false; if (view === follow) displayWriter(view); }
}
el("picture").onchange = e => selectImage(e.target.files[0]);
el("question").onpaste = e => {
  const image = Array.from(e.clipboardData?.files || []).find(file => file.type.startsWith("image/"));
  if (chatDelivery && image) {e.preventDefault(); selectImage(image);}
};
el("remove-picture").onclick = () => {
  if (!follow) return;
  follow.imageVersion = (follow.imageVersion || 0) + 1;
  follow.loadingImage = false; follow.image = null; el("picture").value = ""; displayWriter(follow);
};
el("compose").onsubmit = e => {e.preventDefault(); writeAction("prompts");};

function pauseFollow() {
  if (!follow) return;
  clearTimeout(follow.timer);
  if (follow.request) follow.request.abort();
  follow.request = null;
}

function releaseWriter(view) {
  const lease = view.writer?.lease;
  view.writer = null;
  if (!lease) return;
  // A dropped pagehide request still has Core's idle timeout as a fallback.
  api(view.base + "/release", {lease, whenIdle:true}, undefined, true).catch(() => {});
}

function closeFollow() {
  if (!follow) return;
  pauseFollow();
  follow.leaving = true;
  el("writer").hidden = true;
  // Do not let a release overtake a prompt still being submitted.
  if (!follow.working) releaseWriter(follow);
}

function applyBatch(view, batch) {
  const nearBottom = window.innerHeight + window.scrollY >= document.documentElement.scrollHeight - 80;
  const first = !view.loaded;
  if (batch.reset) {
    content.replaceChildren();
    view.articles.clear();
  }
  for (const change of batch.changes) {
    let article = view.articles.get(change.id);
    if (!article) {
      article = document.createElement("article");
      article.className = "message " + change.role;
      article.append(node("small", change.role === "user" ? "你" : "Codex"), document.createTextNode(""));
      content.append(article);
      view.articles.set(change.id, article);
    }
    const body = article.lastChild;
    if (change.append) body.appendData(change.text);
    else body.data = change.text;
    if (!change.append) article.querySelectorAll?.("img, .attachment-name").forEach(item => item.remove());
    for (const name of change.files || []) {
      const label = node("div", "📎 " + name);
      label.className = "attachment-name";
      article.insertBefore(label, body);
    }
    for (const ref of change.images || []) {
      if (!/^[0-9a-f]{64}$/.test(ref)) continue;
      const img = document.createElement("img");
      img.src = view.base + "/images/" + ref; img.alt = "聊天图片"; img.loading = "lazy";
      article.insertBefore(img, body);
    }
    article.hidden = !body.length && !article.querySelector?.("img, .attachment-name");
  }
  view.loaded = true;
  view.cursor = batch.cursor;
  if (batch.changes.length && (first || nearBottom)) window.scrollTo(0, document.documentElement.scrollHeight);
}

async function syncFollow() {
  const view = follow;
  if (!view || view.leaving || view.request || document.hidden) return;
  clearTimeout(view.timer);
  if (!navigator.onLine) {
    show("网络已断开，联网后自动补齐。");
    return;
  }
  const request = new AbortController();
  const revision = view.revision;
  view.request = request;
  const timeout = setTimeout(() => request.abort(), 110000);
  try {
    const batch = await api(view.path, {cursor: view.cursor}, request.signal);
    if (view !== follow || view.request !== request) return;
    if (!view.working && revision === view.revision) {
      if (view.writer?.state !== batch.writer?.state) view.note = "";
      view.writer = batch.writer;
      displayWriter(view);
    }
    applyBatch(view, batch);
    show("跟读中 · 自动显示电脑已保存的消息");
    view.delay = 3000;
  } catch (err) {
    if (view !== follow || view.request !== request) return;
    if (err.status === 401) {
      follow = null;
      paired = false;
      el("writer").hidden=true;el("question").value="";
      content.replaceChildren();
      await start();
      return;
    }
    if (err.status === 404) {
      closeFollow();
      follow = null;
      el("writer").hidden=true;
      content.replaceChildren();
      fail(err);
      return;
    }
    show("同步中断，正在重试。连接恢复后会自动补齐。");
    view.delay = Math.min(view.delay * 2, 15000);
  } finally {
    clearTimeout(timeout);
    if (view === follow && view.request === request) {
      view.request = null;
      view.timer = setTimeout(syncFollow, view.delay);
    }
  }
}

function wakeFollow() {
  if (!follow) return;
  if (document.hidden || !navigator.onLine) {
    pauseFollow();
    if (!navigator.onLine) show("网络已断开，联网后自动补齐。");
  } else {
    syncFollow();
  }
}

async function browse() {
  closeFollow();
  follow = null;
  el("writer").hidden=true;
  el("question").value=""; el("picture").value="";
  const seq=++generation;
  const [project,session]=location.hash.slice(1).split("/").map(x=>x||"");
  el("back").hidden=!project; el("retry").hidden=true;content.replaceChildren();
  el("heading").textContent=session?"聊天记录":project?"会话":"项目";
  show("正在从本机 Codex 读取…");
  try {
    if (session) {
      const base = "/v1/sessions/"+session;
      const storage = "orbit-pending:"+deviceId+":"+session;
      const pending = JSON.parse(sessionStorage.getItem(storage) || "null");
      if (pending) el("question").value = pending.text;
      follow = {base, storage, pending, path: base+"/updates", cursor: "", articles: new Map(),
        loaded: false, delay: 3000, timer: null, request: null, revision:0, working:false, note:""};
      await syncFollow();
      return;
    }
    const path=project?"/v1/projects/"+project+"/sessions":"/v1/projects";
    const rows=await api(path);
    if(seq!==generation)return;
    const frag=document.createDocumentFragment();
    for(const item of rows) {
      if(project){
        const when=new Date(item.updatedAt);
        frag.append(row(item.title,Number.isNaN(when.getTime())?"":when.toLocaleString(),"#"+project+"/"+encodeURIComponent(item.id)));
      } else frag.append(row(item.name,item.count+" 个会话 · "+item.path,"#"+encodeURIComponent(item.id)));
    }
    content.replaceChildren(frag);
    show(project ? rows.length+" 个 Codex 会话" : rows.length+" 个项目");
  } catch(err){if(seq!==generation)return;if(err.status===401){await start();return}fail(err)}
}
el("back").onclick=()=>{const [p,s]=location.hash.slice(1).split("/");location.hash=s?p:""};
el("retry").onclick=start;
window.addEventListener("hashchange",()=>{if(paired)browse()});
document.addEventListener("visibilitychange", wakeFollow);
window.addEventListener("pagehide", closeFollow);
window.addEventListener("pageshow", () => {
  if (follow) follow.leaving = false;
  wakeFollow();
});
window.addEventListener("online", wakeFollow);
window.addEventListener("offline", wakeFollow);
start();
