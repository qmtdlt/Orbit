// Run with node --test internal/core/mobile_test.cjs. Drive the shipped script
// with a virtual clock so lost responses and background tabs are reproducible.
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

class Element {
  children = [];
  append(...nodes) { this.children.push(...nodes); }
  get lastChild() { return this.children.at(-1); }
  replaceChildren(...nodes) { this.children = nodes; }
}

function mobilePage(chatDelivery = false) {
  const nodes = new Map();
  const element = id => {
    if (!nodes.has(id)) nodes.set(id, new Element());
    return nodes.get(id);
  };
  const handlers = {};
  const events = {addEventListener: (name, fn) => { handlers[name] = fn; }};
  const document = {
    ...events, hidden: false, getElementById: element, querySelector: element,
    createElement: () => new Element(), documentElement: {scrollHeight: 500},
    createTextNode: data => ({data, appendData(s) { this.data += s; }, get length() { return this.data.length; }})
  };
  const navigator = {onLine: true};
  const location = {hash: "#project/one"};
  const queries = [];
  const timers = new Set();
  const response = (value, status = 200) => ({ok: status === 200, status, json: async () => value});
  const access = {authorized:true};
  const fetch = async (url, options) => {
    if (url === "/v1/host") return response({name: "PC", chatDelivery: chatDelivery ? "1" : "0"}, access.authorized ? 200 : 401);
    return new Promise(resolve => {
      const body = JSON.parse(options.body);
      queries.push({url, body, cursor: body.cursor, resolve, signal: options.signal, keepalive:options.keepalive});
    });
  };
  const stored = new Map();
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, "web/mobile.js"), "utf8"), {
    document, navigator, window: {...events, innerHeight: 600, scrollY: 0, scrollTo() {}},
    location, URLSearchParams, AbortController, fetch, crypto: require("node:crypto"),
    sessionStorage: {getItem:key=>stored.get(key),setItem:(k,v)=>stored.set(k,v),removeItem:k=>stored.delete(k)},
    setTimeout: fn => { timers.add(fn); return fn; }, clearTimeout: fn => timers.delete(fn)
  });
  const flush = () => new Promise(resolve => setImmediate(resolve));
  const texts = () => element("content").children.map(article => article.lastChild.data);
  const answer = (id, text, append = false) => ({id, text, role: "assistant", append});
  const batch = (cursor, reset, changes) => response({cursor, reset, changes});
  const poll = (state, lease) => response({cursor:"A", reset:false, changes:[], writer:{state, lease}});
  const submit = () => element("compose").onsubmit({preventDefault(){}});
  return {flush, element, queries, response, batch, answer, timers, texts, document, handlers, navigator, location, access, poll, submit};
}

test("mobile reader resumes in order and ignores abandoned requests", async () => {
  const {flush, element, queries, response, batch, answer, timers, texts, document, handlers, navigator, location, access} = mobilePage();
  await flush();
  assert.equal(queries[0].cursor, "");
  queries[0].resolve(batch("A", true, [answer("q", "question")]));
  await flush();
  assert.equal(timers.size, 1);
  [...timers][0]();
  assert.equal(queries[1].cursor, "A");

  document.hidden = true;
  handlers.visibilitychange();
  assert.ok(queries[1].signal.aborted);
  navigator.onLine = false;
  document.hidden = false;
  handlers.visibilitychange();
  assert.equal(queries.length, 2);
  navigator.onLine = true;
  handlers.online();
  handlers.pageshow();
  assert.equal(queries.length, 3);
  assert.equal(queries[2].cursor, "A");
  queries[2].resolve(batch("B", false, [answer("a", "hello"), answer("b", "next")]));
  queries[1].resolve(batch("B", false, [answer("a", "stale", true)]));
  await flush();
  assert.deepEqual(texts(), ["question", "hello", "next"]);
  handlers.online();
  assert.equal(queries[3].cursor, "B");
  queries[3].resolve(batch("C", false, [answer("a", "!", true)]));
  await flush();
  assert.deepEqual(texts(), ["question", "hello!", "next"]);

  handlers.online();
  queries[4].resolve(batch("D", true, [answer("q", "replayed"), answer("a", "final")]));
  await flush();
  assert.deepEqual(texts(), ["replayed", "final"]);
  handlers.online();
  location.hash = "#project/two";
  handlers.hashchange();
  assert.equal(queries[6].url, "/v1/sessions/two/updates");
  assert.equal(queries[6].cursor, "");
  queries[5].resolve(batch("E", false, [answer("old", "old session")]));
  queries[6].resolve(batch("F", true, [answer("new", "new session")]));
  await flush();
  assert.deepEqual(texts(), ["new session"]);
  handlers.online();
  access.authorized = false;
  queries[7].resolve(response({}, 401));
  await flush();
  assert.deepEqual(texts(), []);
  assert.equal(element("heading").textContent, "连接到电脑");
  assert.equal(timers.size, 0);
});

test("reading and drafting never acquire a writer, and the composer recovers when another device leaves", async () => {
  const {flush, element, queries, poll, handlers, submit} = mobilePage();
  await flush();
  queries[0].resolve(poll("readOnly"));
  await flush();
  assert.equal(element("compose").hidden, true);
  handlers.online();
  queries[1].resolve(poll("occupied"));
  await flush();
  assert.equal(element("compose").hidden, false);
  assert.equal(element("question").readOnly, false);
  assert.equal(element("send").disabled, true);
  assert.match(element("write-note").textContent, /其他设备/);
  element("question").value = "draft";
  submit();
  handlers.online();
  queries[2].resolve(poll("available"));
  await flush();
  assert.equal(element("send").disabled, false);
  assert.equal(element("write-note").textContent, "");
  assert.equal(element("question").value, "draft");
  element("question").value = "  ";
  submit();
  assert.ok(queries.every(q => q.url.endsWith("/updates")));
});

test("send acquires a writer on demand and a lost receipt keeps the same request ID across leases", async () => {
  const {flush, element, queries, response, poll, submit} = mobilePage();
  await flush();
  queries[0].resolve(poll("available"));
  await flush();
  assert.equal(element("compose").hidden, false);
  element("question").value = "hello";
  submit();
  submit();
  assert.equal(queries.length, 2);
  assert.ok(queries[1].url.endsWith("/takeover"));
  queries[1].resolve(response({state:"ready",lease:"owned"}));
  await flush();
  const first = queries[2];
  assert.ok(first.url.endsWith("/prompts") && first.body.requestId);
  assert.equal(first.body.lease, "owned");
  first.resolve(response({error:"response lost"},502));
  await flush();
  queries[3].resolve(poll("available"));
  await flush();
  assert.equal(element("question").readOnly,true);
  submit();
  queries[4].resolve(response({state:"ready",lease:"next"}));
  await flush();
  assert.deepEqual(queries[5].body, {...first.body, lease:"next"});
  queries[5].resolve(response({messageId:"one"}));
  await flush();
  assert.equal(element("question").value,"");
  queries[6].resolve(poll("busy","next"));
  await flush();
  assert.equal(element("send").disabled,true);
});

for (const code of ["session_occupied","thread_active_writer"]) {
  test("a send conflict keeps an editable draft and never auto-submits: " + code, async () => {
    const {flush, element, queries, response, poll, handlers, submit} = mobilePage();
    await flush();
    queries[0].resolve(poll("available"));
    await flush();
    element("question").value = "/review";
    submit();
    queries[1].resolve(response({code, error:"occupied"},409));
    await flush();
    assert.match(element("write-note").textContent, /正在使用/);
    assert.equal(element("question").readOnly, false);
    assert.equal(element("question").value, "/review");
    assert.equal(element("send").disabled, code === "session_occupied");
    queries[2].resolve(poll("available"));
    await flush();
    handlers.online();
    queries[3].resolve(poll("available"));
    await flush();
    assert.equal(queries.length, 4);
    assert.equal(element("send").disabled, false);
    element("question").value = "revised";
    submit();
    queries[4].resolve(response({state:"ready", lease:"mine"}));
    await flush();
    assert.equal(queries[5].body.text, "revised");
  });
}

test("pagehide releases an owned writer once, backgrounding alone does not", async () => {
  const {flush, queries, handlers, poll, document, element} = mobilePage();
  await flush();
  queries[0].resolve(poll("ready","mine"));
  await flush();
  document.hidden = true;
  handlers.visibilitychange();
  assert.equal(queries.length, 1);
  handlers.pagehide();
  handlers.pagehide();
  assert.equal(queries.length, 2);
  assert.equal(queries[1].url, "/v1/sessions/one/release");
  assert.deepEqual(queries[1].body, {lease:"mine", whenIdle:true});
  assert.equal(queries[1].keepalive, true);
  document.hidden = false;
  handlers.pageshow();
  queries[2].resolve(poll("occupied"));
  await flush();
  assert.equal(element("send").disabled, true);
});

test("switching chats during send releases only the original writer after submission", async () => {
  const {flush, element, queries, response, handlers, location, poll, submit} = mobilePage(true);
  await flush();
  queries[0].resolve(poll("available"));
  await flush();
  element("question").value = "first";
  submit();
  location.hash = "#project/two";
  handlers.hashchange();
  queries[2].resolve(poll("available"));
  await flush();
  element("question").value = "second";
  queries[1].resolve(response({state:"ready",lease:"first-lease"}));
  await flush();
  assert.equal(queries[3].url, "/v1/sessions/one/prompts");
  assert.equal(queries[3].body.text, "first");
  assert.equal(queries[3].body.mode, "queue");
  queries[3].resolve(response({id:queries[3].body.requestId}));
  await flush();
  assert.equal(queries[4].url, "/v1/sessions/one/release");
  assert.deepEqual(queries[4].body, {lease:"first-lease", whenIdle:true});
  assert.equal(element("question").value, "second");
});

test("busy web composer queues by default and preserves the selected steering mode on retry", async () => {
  const {flush, element, queries, response} = mobilePage(true);
  await flush();
  const busy = response({cursor:"A", reset:false, changes:[], writer:{state:"busy", lease:"owned"}});
  queries[0].resolve(busy);
  await flush();
  assert.equal(element("send").textContent, "排队发送");
  assert.equal(element("steer").hidden, false);
  element("question").value = "next";
  element("compose").onsubmit({preventDefault(){}});
  await flush();
  assert.equal(queries[1].body.mode, "queue");
  queries[1].resolve(response({id:queries[1].body.requestId}));
  await flush();
  queries[2].resolve(busy);
  await flush();
  element("question").value = "change direction";
  element("steer").onclick();
  await flush();
  const steered = queries[3];
  assert.equal(steered.body.mode, "steer");
  steered.resolve(response({error:"disconnected"},502));
  await flush();
  queries[4].resolve(busy);
  await flush();
  element("compose").onsubmit({preventDefault(){}});
  await flush();
  assert.deepEqual(queries[5].body, steered.body);
});
