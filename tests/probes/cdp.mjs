// Talks to a throwaway Chrome started with --remote-debugging-port, for the drop lab and the e2e.
//   node tests/probes/cdp.mjs PORT eval URL_PART EXPRESSION   evaluates in the first page whose URL contains URL_PART
//   node tests/probes/cdp.mjs PORT open URL                     opens URL in a new tab
//   node tests/probes/cdp.mjs PORT window URL_PART              the page's screen geometry: where its viewport starts
//   node tests/probes/cdp.mjs PORT newwindow URL LEFT TOP W H   opens URL in a new window at that place and size
// Prints the result as JSON.
const [port, command, ...rest] = process.argv.slice(2);
const base = `http://127.0.0.1:${port}`;

async function page(part) {
  const targets = await (await fetch(`${base}/json/list`)).json();
  const target = targets.find((t) => t.type === "page" && t.url.includes(part));
  if (!target) throw new Error(`no page with ${part} in ${targets.map((t) => t.url).join(", ")}`);
  return target;
}

/// Sends CDP commands over one socket, in order, and returns each result.
async function session(url, commands) {
  const socket = new WebSocket(url);
  await new Promise((resolve, reject) => { socket.onopen = resolve; socket.onerror = reject; });
  const pending = new Map();
  socket.onmessage = (message) => {
    const data = JSON.parse(message.data);
    if (pending.has(data.id)) { pending.get(data.id)(data); pending.delete(data.id); }
  };
  const results = [];
  let id = 0;
  for (const make of commands) {
    const [method, params] = make(results);
    id += 1;
    const reply = await new Promise((resolve) => { pending.set(id, resolve); socket.send(JSON.stringify({ id, method, params })); });
    if (reply.error) throw new Error(`${method}: ${JSON.stringify(reply.error)}`);
    results.push(reply.result);
  }
  socket.close();
  return results;
}

async function evaluate(target, expression) {
  const socket = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => { socket.onopen = resolve; socket.onerror = reject; });
  const reply = new Promise((resolve) => {
    socket.onmessage = (message) => {
      const data = JSON.parse(message.data);
      if (data.id === 1) resolve(data);
    };
  });
  socket.send(JSON.stringify({ id: 1, method: "Runtime.evaluate", params: { expression, returnByValue: true, awaitPromise: true } }));
  const data = await reply;
  socket.close();
  if (data.result?.exceptionDetails) throw new Error(JSON.stringify(data.result.exceptionDetails));
  return data.result?.result?.value;
}

let result;
if (command === "eval") {
  result = await evaluate(await page(rest[0]), rest[1]);
} else if (command === "open") {
  result = await (await fetch(`${base}/json/new?${encodeURI(rest[0])}`, { method: "PUT" })).json();
} else if (command === "window") {
  // The viewport's top left on screen: the window's position plus the toolbar above the page.
  result = await evaluate(await page(rest[0]),
    "({x: window.screenX + (window.outerWidth - window.innerWidth) / 2, y: window.screenY + window.outerHeight - window.innerHeight, w: window.innerWidth, h: window.innerHeight})");
} else if (command === "newwindow") {
  const [url, left, top, width, height] = rest;
  const browser = (await (await fetch(`${base}/json/version`)).json()).webSocketDebuggerUrl;
  const results = await session(browser, [
    () => ["Target.createTarget", { url, newWindow: true }],
    (r) => ["Browser.getWindowForTarget", { targetId: r[0].targetId }],
    (r) => ["Browser.setWindowBounds", { windowId: r[1].windowId, bounds: { left: +left, top: +top, width: +width, height: +height, windowState: "normal" } }],
  ]);
  result = results[0].targetId;
} else {
  throw new Error(`unknown command ${command}`);
}
console.log(JSON.stringify(result));
