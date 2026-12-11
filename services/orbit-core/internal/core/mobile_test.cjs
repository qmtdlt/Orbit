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
      queries.push({url, body, cursor: body.cursor, resolve, signal: options.signal});
    });
  };
  const stored = new Map();
  let now = 100000;
  const advance = ms => { now += ms; };
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, "web/mobile.js"), "utf8"), {
    document, navigator, window: {...events, innerHeight: 600, scrollY: 0, scrollTo() {}},
    location, URLSearchParams, AbortController, fetch, crypto: require("node:crypto"),
    Date: class extends Date { static now() { return now; } },
    sessionStorage: {getItem:key=>stored.get(key),setItem:(k,v)=>stored.set(k,v),removeItem:k=>stored.delete(k)},
    setTimeout: fn => { timers.add(fn); return fn; }, clearTimeout: fn => timers.delete(fn)
  });
  const flush = () => new Promise(resolve => setImmediate(resolve));
  const texts = () => element("content").children.map(article => article.lastChild.data);
  const answer = (id, text, append = false) => ({id, text, role: "assistant", append});
  const batch = (cursor, reset, changes) => response({cursor, reset, changes});
  return {flush, element, queries, response, batch, answer, timers, texts, document, handlers, navigator, location, access, advance};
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

test("a lost send receipt keeps the same question and request ID", async () => {
  const {flush,element,queries,response} = mobilePage();
  await flush();
  const poll = state => response({cursor:"A",reset:false,changes:[],writer:{state,lease:"owned"}});
  queries[0].resolve(poll("available"));
  await flush();
  element("take").onclick();
  assert.ok(queries[1].url.endsWith("/takeover"));
  queries[1].resolve(response({state:"ready",lease:"owned"}));
  await flush();
  queries[2].resolve(poll("ready"));
  await flush();
  assert.equal(element("compose").hidden,false);
  element("question").value = "hello";
  element("compose").onsubmit({preventDefault(){}});
  const first = queries[3];
  assert.ok(first.url.endsWith("/prompts") && first.body.requestId);
  first.resolve(response({error:"response lost"},502));
  await flush();
  queries[4].resolve(poll("ready"));
  await flush();
  assert.equal(element("question").readOnly,true);
  element("compose").onsubmit({preventDefault(){}});
  assert.deepEqual(queries[5].body, first.body);
  queries[5].resolve(response({messageId:"one"}));
  await flush();
  assert.equal(element("question").value,"");
  queries[6].resolve(poll("busy"));
  await flush();
  assert.equal(element("release").disabled,true);
});

test("takeover waits for actual release while following the original chat", async () => {
  const {flush,element,queries,response,handlers,advance} = mobilePage();
  const available = () => response({cursor:"c",changes:[],writer:{state:"available"}});
  await flush();
  queries[0].resolve(available());
  await flush();
  element("take").onclick();
  queries[1].resolve(response({code:"thread_active_writer",error:"occupied"},409));
  await flush();
  assert.equal(element("take").textContent,"取消等待");
  queries[2].resolve(available());
  await flush();
  assert.equal(queries.length,3);
  advance(6000);
  handlers.online();
  queries[3].resolve(available());
  await flush();
  assert.equal(queries[4].url,"/v1/sessions/one/takeover");
  queries[4].resolve(response({state:"ready",lease:"original"}));
  await flush();
  assert.equal(element("compose").hidden,false);
  assert.equal(queries.filter(q => q.url.endsWith("/prompts")).length,0);
});

for (const end of ["cancel","hidden","timeout","other conflict"]) {
  test("takeover stops retrying: " + end, async () => {
    const {flush,element,queries,response,handlers,advance,document} = mobilePage();
    const available = () => response({cursor:"c",changes:[],writer:{state:"available"}});
    await flush();
    queries[0].resolve(available());
    await flush();
    element("take").onclick();
    queries[1].resolve(response({code:end==="other conflict" ? undefined : "thread_active_writer",error:"occupied"},409));
    await flush();
    queries[2].resolve(available());
    await flush();
    if (end==="cancel") element("take").onclick();
    if (end==="hidden") {
      document.hidden=true;
      handlers.visibilitychange();
      document.hidden=false;
    }
    advance(end==="timeout" ? 91000 : 10000);
    handlers.online();
    queries[3].resolve(available());
    await flush();
    assert.equal(queries.filter(q=>q.url.endsWith("/takeover")).length,1);
    assert.equal(element("take").textContent,"接着问");
  });
}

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
