"use strict";

const el = (id) => document.getElementById(id);
const SVG_NS = "http://www.w3.org/2000/svg";

async function api(path, data) {
  const res = await fetch(
    path,
    data === undefined
      ? {}
      : {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(data),
        }
  );
  const value = await res.json();
  if (!res.ok) throw new Error(value.error || "请求失败");
  return value;
}

function status(text, tone = "") {
  const node = el("status");
  node.textContent = text;
  node.className = "status-banner" + (tone ? " is-" + tone : "");
}

function setServiceState(ok, count) {
  const pill = el("service-pill");
  const text = el("service-text");
  pill.classList.toggle("is-error", !ok);
  if (!ok) {
    text.textContent = "连接中断";
  } else if (typeof count === "number") {
    text.textContent = count ? `已连接 · ${count} 台设备` : "本机已连接";
  } else {
    text.textContent = "本机管理";
  }
}

const deviceLabels = {
  mac: "Mac",
  windows: "Windows",
  linux: "Linux",
  iphone: "iPhone",
  ipad: "iPad",
  android: "Android 手机",
  androidTablet: "Android 平板",
  phone: "手机",
  tablet: "平板",
  computer: "电脑",
  client: "客户端",
};

// The web page is running on the host. Only the paired device's own hint
// or its legacy display name can describe the client.
function deviceKind({ deviceKind: kind, name = "" }) {
  if (typeof kind === "string" && Object.hasOwn(deviceLabels, kind)) return kind;
  if (/iphone/i.test(name)) return "iphone";
  if (/ipad/i.test(name)) return "ipad";
  if (/android|安卓/i.test(name)) return /tablet|平板/i.test(name) ? "androidTablet" : "android";
  if (/^DT190[12]A$/i.test(name.trim())) return "android";
  if (/(?:^|[^a-z])i?mac(?:os|book(?:air|pro)?|mini|pro|studio)?(?![a-z])/i.test(name)) return "mac";
  if (/(?:^|[^a-z])win(?:dows)?(?![a-z])/i.test(name)) return "windows";
  if (/linux|ubuntu/i.test(name)) return "linux";
  if (/tablet|平板/i.test(name)) return "tablet";
  if (/phone|pixel|huawei|xiaomi|oppo|vivo|手机/i.test(name)) return "phone";
  if (/desktop|laptop|\bpc\b|电脑/i.test(name)) return "computer";
  return "client";
}

function createIcon(kind) {
  const svg = document.createElementNS(SVG_NS, "svg");
  svg.setAttribute("viewBox", "0 0 24 24");
  svg.setAttribute("aria-hidden", "true");
  const use = document.createElementNS(SVG_NS, "use");
  use.setAttribute("href", "#device-" + kind);
  use.setAttribute("width", "24");
  use.setAttribute("height", "24");
  svg.append(use);
  return svg;
}

function deviceIcon(device, manager) {
  const kind = deviceKind(device);
  const icon = document.createElement("div");
  icon.className = "device-icon";
  icon.dataset.kind = kind;
  icon.setAttribute("role", "img");
  icon.setAttribute("aria-label", deviceLabels[kind]);
  icon.title = (manager ? "管理端 · " : "") + deviceLabels[kind];
  // Keep a phone or tablet outline for legacy names that don't establish the OS.
  const symbol = kind === "phone" ? "iphone" : kind === "tablet" ? "ipad" : kind;
  icon.append(createIcon(symbol));
  if (manager) {
    const key = createIcon("key");
    key.classList.add("manager-key");
    icon.append(key);
  }
  return icon;
}

function createToggle(label, ariaLabel, checked, onToggle) {
  const button = document.createElement("button");
  button.type = "button";
  button.className = "toggle-chip";
  button.setAttribute("role", "switch");
  button.setAttribute("aria-checked", String(!!checked));
  button.setAttribute("aria-label", ariaLabel);

  const text = document.createElement("span");
  text.textContent = label;
  const track = document.createElement("span");
  track.className = "toggle-track";
  track.setAttribute("aria-hidden", "true");

  button.append(text, track);
  button.onclick = async () => {
    if (button.disabled) return;
    button.disabled = true;
    try {
      await onToggle();
    } finally {
      button.disabled = false;
    }
  };
  return button;
}

function renderEmptyDevices(container) {
  const wrap = document.createElement("div");
  wrap.className = "devices-empty";

  const icon = document.createElement("div");
  icon.className = "devices-empty-icon";
  icon.setAttribute("aria-hidden", "true");
  icon.append(createIcon("client"));

  const title = document.createElement("strong");
  title.textContent = "暂无已配对设备";

  const hint = document.createElement("p");
  hint.textContent = "点击上方「生成配对链接和二维码」即可开始配对。";

  wrap.append(icon, title, hint);
  container.append(wrap);
}

let current = "";
let shown = "";
let workspaceKey = "";
let workspaceTrusted = false;
let copyTimer = 0;
let connectionFailed = false;

function permissionNote() {
  el("share-note").textContent = !el("pair-share").checked
    ? ""
    : "可查看设备、限制或撤销普通客户端访问。" +
      (el("pair-prompt").checked ? "可授予提问权限。" : "") +
      (workspaceTrusted ? "" : "配对后自动加入管理端的电脑列表，可邀请其他客户端访问。");
}

el("pair-prompt").onchange = el("pair-share").onchange = permissionNote;

function showWorkspace(space) {
  const key = JSON.stringify(space);
  if (key === workspaceKey) return;
  workspaceKey = key;
  workspaceTrusted = !!space?.trusted;

  const section = el("workspace");
  section.hidden = !space;
  if (!space) return;

  const trusted = !!space.trusted;
  section.classList.toggle("is-trusted", trusted);
  section.classList.toggle("is-pending", !trusted);

  const badge = el("workspace-badge");
  badge.textContent = trusted ? "已信任" : "等待确认";
  badge.className = "badge " + (trusted ? "badge-trusted" : "badge-pending");

  el("workspace-code").textContent = space.code;
  el("workspace-message").textContent = trusted
    ? space.prompt
      ? "已信任，可授予读取和提问权限。"
      : "已信任，仅允许新客户端读取。"
    : "请核对管理端「设备与授权 → 高级设置」中的指纹。信任后，管理端可让现有及未来的客户端读取这台电脑的对话。";

  el("workspace-option").hidden = el("workspace-allow").hidden = trusted;
  el("workspace-prompt").checked = false;
  el("workspace-deny").textContent = trusted ? "解除信任" : "拒绝";

  async function decideSpace(approve) {
    if (trusted && !confirm("解除信任后，通过工作空间加入的客户端将无法访问这台电脑。继续吗？")) return;
    el("workspace-allow").disabled = el("workspace-deny").disabled = true;
    try {
      await api("/workspace", {
        id: space.id,
        approve,
        prompt: el("workspace-prompt").checked,
        disconnect: trusted,
      });
      status(trusted ? "已解除工作空间信任。" : approve ? "已信任该工作空间。" : "已拒绝工作空间请求。", trusted || !approve ? "" : "ok");
      await refresh();
    } catch (e) {
      status(e.message, "error");
    } finally {
      el("workspace-allow").disabled = el("workspace-deny").disabled = false;
    }
  }

  el("workspace-allow").onclick = () => decideSpace(true);
  el("workspace-deny").onclick = () => decideSpace(false);
}

function summarizePermissions(d) {
  const parts = ["可读取"];
  if (d.canPrompt) parts.push("允许提问");
  if (d.canManage) parts.push("远程管理");
  return parts.length === 1 ? "仅允许读取" : parts.join(" · ");
}

async function refresh() {
  const state = await api("/state");
  const notice = state.launcher;
  el("launcher").hidden = !notice?.message;
  el("launcher-message").textContent = notice?.message || "";
  const enable = el("launcher-enable");
  enable.hidden = !notice?.url?.startsWith("https://login.tailscale.com/f/");
  if (enable.hidden) enable.removeAttribute("href");
  else enable.href = notice.url;
  const devices = state.devices || [];
  if (connectionFailed) {
    connectionFailed = false;
    status("");
  }
  setServiceState(true, devices.length);
  showWorkspace(state.workspace);

  const pending = state.pending?.id || "";
  if (current !== pending) {
    el("pair-prompt").checked = el("pair-share").checked = false;
  }
  current = pending;
  el("approval").hidden = !current;
  if (current) {
    permissionNote();
    el("qr").hidden = true;
    el("who").textContent = state.pending.name;
    el("code").textContent = state.pending.code;
  }

  const countBadge = el("devices-count");
  countBadge.hidden = !devices.length;
  countBadge.textContent = String(devices.length);

  const key = JSON.stringify([devices, state.workspace]);
  if (key !== shown) {
    shown = key;
    const list = el("devices");
    list.replaceChildren();

    if (!devices.length) {
      renderEmptyDevices(list);
      return;
    }

    for (const d of devices) {
      const row = document.createElement("div");
      row.className = "device-row";

      const meta = document.createElement("div");
      meta.className = "device-meta";

      const info = document.createElement("div");
      info.className = "device-info";

      const titleLine = document.createElement("div");
      titleLine.className = "device-title";

      const nameNode = document.createElement("strong");
      nameNode.dir = "auto";
      nameNode.textContent = d.name;
      titleLine.append(nameNode);

      const isManaged = !!d.workspaceKey;
      const isManager = !isManaged && (d.canManage || state.workspace?.id === d.id);
      if (isManaged || isManager) {
        const badge = document.createElement("span");
        badge.className = "badge " + (isManaged ? "badge-managed" : "badge-manager");
        badge.textContent = isManaged ? "受管理" : "管理端";
        titleLine.append(badge);
      }

      const summary = document.createElement("span");
      summary.className = "device-summary";
      summary.textContent = summarizePermissions(d);

      info.append(titleLine, summary);
      meta.append(deviceIcon(d, isManager), info);

      const controls = document.createElement("div");
      controls.className = "device-controls";

      if (!d.workspaceKey) {
        controls.append(
          createToggle("远程管理", `${d.name} 远程管理`, d.canManage, async () => {
            if (!d.canManage && !confirm("允许此设备管理普通客户端授权，并在没有工作空间时自动共享这台电脑？")) {
              return;
            }
            try {
              await api("/management", { id: d.id, allow: !d.canManage });
              await refresh();
            } catch (e) {
              status(e.message, "error");
            }
          })
        );
      }

      controls.append(
        createToggle("提问权限", `${d.name} 提问权限`, d.canPrompt, async () => {
          try {
            await api("/prompt-permission", { id: d.id, allow: !d.canPrompt });
            await refresh();
          } catch (e) {
            status(e.message, "error");
          }
        })
      );

      const sep = document.createElement("span");
      sep.className = "control-sep";
      sep.setAttribute("aria-hidden", "true");

      const revoke = document.createElement("button");
      revoke.type = "button";
      revoke.className = "btn-revoke";
      revoke.textContent = "撤销";
      revoke.title = "撤销访问";
      revoke.setAttribute("aria-label", `撤销 ${d.name} 的访问权限`);
      revoke.onclick = async () => {
        if (
          state.workspace?.trusted &&
          state.workspace.id === d.id &&
          !confirm("撤销管理端也将解除本机的工作空间信任。继续吗？")
        ) {
          return;
        }
        revoke.disabled = true;
        try {
          await api("/revoke", { id: d.id });
          await refresh();
        } catch (e) {
          status(e.message, "error");
        } finally {
          revoke.disabled = false;
        }
      };

      controls.append(sep, revoke);
      row.append(meta, controls);
      list.append(row);
    }
  }
}

el("close-qr").onclick = () => {
  el("qr").hidden = true;
};

el("copy-link").onclick = async () => {
  const field = el("link-text");
  const btn = el("copy-link");
  try {
    await navigator.clipboard.writeText(el("link").href);
    status("已复制，请在 Orbit 添加设备时粘贴。", "ok");
    clearTimeout(copyTimer);
    btn.textContent = "已复制链接";
    copyTimer = window.setTimeout(() => {
      btn.textContent = "复制配对链接";
    }, 1800);
  } catch {
    field.hidden = false;
    field.value = el("link").href;
    field.select();
    status("请手动复制选中的链接。");
  }
};

el("invite").onclick = async () => {
  const btn = el("invite");
  el("link-text").hidden = true;
  el("link-text").value = "";
  btn.disabled = true;
  try {
    const v = await api("/invite", {});
    el("image").src = v.image;
    el("link").href = v.link;
    el("qr").hidden = false;
    status("");
    await refresh();
  } catch (e) {
    status(e.message, "error");
  } finally {
    btn.disabled = false;
  }
};

async function decide(approve) {
  const id = current;
  if (!id) return;
  const prompt = approve && el("pair-prompt").checked;
  const manage = approve && el("pair-share").checked;
  el("allow").disabled = el("deny").disabled = true;
  try {
    await api("/decision", { id, approve, prompt, manage });
    status(
      approve
        ? "配对完成，已允许" + ["读取", prompt && "提问", manage && "远程管理"].filter(Boolean).join("、") + "。"
        : "已拒绝",
      approve ? "ok" : ""
    );
    await refresh();
  } catch (e) {
    status(e.message, "error");
  } finally {
    el("allow").disabled = el("deny").disabled = false;
  }
}

el("allow").onclick = () => decide(true);
el("deny").onclick = () => decide(false);

async function tick() {
  try {
    await refresh();
  } catch (e) {
    connectionFailed = true;
    setServiceState(false);
    status(e.message, "error");
  } finally {
    setTimeout(tick, 1800);
  }
}

tick();
