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

test("mobile reader resumes in order and ignores abandoned requests", async () => {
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
  let authorized = true;
  const fetch = async (url, options) => {
    if (url === "/v1/host") return response({name: "PC"}, authorized ? 200 : 401);
    return new Promise(resolve => {
      queries.push({url, cursor: JSON.parse(options.body).cursor, resolve, signal: options.signal});
    });
  };
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, "web/mobile.js"), "utf8"), {
    document, navigator, window: {...events, innerHeight: 600, scrollY: 0, scrollTo() {}},
    location, URLSearchParams, AbortController, fetch, sessionStorage: {getItem: () => null},
    setTimeout: fn => { timers.add(fn); return fn; }, clearTimeout: fn => timers.delete(fn)
  });
  const flush = () => new Promise(resolve => setImmediate(resolve));
  const texts = () => element("content").children.map(article => article.lastChild.data);
  const answer = (id, text, append = false) => ({id, text, role: "assistant", append});
  const batch = (cursor, reset, changes) => response({cursor, reset, changes});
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
  authorized = false;
  queries[7].resolve(response({}, 401));
  await flush();
  assert.deepEqual(texts(), []);
  assert.equal(element("heading").textContent, "连接到电脑");
  assert.equal(timers.size, 0);
});
