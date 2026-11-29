// The browser backend's page harness (T48.11): a stub page just large
// enough for the runtime's `dom_*` host, the corpus bundle, and a script
// of steps — a tag clicked, or `tag=text` typed into the field carrying
// that tag.
//
//   node page.mjs <bundle.js> <step,step,...>
//
// The bundle is a plain script — no imports, no `process` — so importing
// it is running the program. A button carries its tag as the `name`/
// `value` pair the backend sets (the same markup contract `ui_ssr`
// emits), which is how the script finds the element an event belongs to.
// Everything the program prints comes from the loop's `update`; this
// harness prints nothing on success. A bundle with no script steps its
// own frames (`../retained/`) and is run for what it prints.
//
// The element model carries what the retained patch uses: `children` by
// index, `removeChild`, and an `insertBefore` that moves a child already
// under the parent.

import { pathToFileURL } from "node:url";
import { resolve } from "node:path";

const bundle = process.argv[2];
const script = process.argv[3] ?? "";

if (!bundle) {
  console.error("usage: node page.mjs <bundle.js> <tag,tag,...>");
  process.exit(2);
}

// The 2D canvas stub: every draw call is recorded as one line, so a
// golden can pin what the scene painter asked for without a browser.
// `--draw` prints the record after the bundle runs.
const drawCalls = [];

function record(line) {
  drawCalls.push(line);
}

function canvasContext() {
  const state = { moveX: 0, moveY: 0, lineX: 0, lineY: 0 };
  const ctx = {
    fillStyle: "",
    strokeStyle: "",
    lineWidth: 1,
    font: "",
    textAlign: "left",
    textBaseline: "alphabetic",
    clearRect(x, y, w, h) {
      record("clear " + w + " " + h);
    },
    fillRect(x, y, w, h) {
      record("rect " + x + " " + y + " " + w + " " + h + " " + ctx.fillStyle);
    },
    beginPath() {},
    moveTo(x, y) {
      state.moveX = x;
      state.moveY = y;
    },
    lineTo(x, y) {
      state.lineX = x;
      state.lineY = y;
    },
    stroke() {
      record(
        "line " + state.moveX + " " + state.moveY + " " + state.lineX + " " +
          state.lineY + " " + ctx.lineWidth + " " + ctx.strokeStyle
      );
    },
    fillText(body, x, y) {
      record(
        "text " + body + " " + x + " " + y + " " + ctx.font + " " +
          ctx.textAlign + " " + ctx.fillStyle
      );
    },
  };
  return ctx;
}

function element(tagName) {
  const el = {
    tagName,
    nodeType: 1,
    width: 0,
    height: 0,
    getContext(kind) {
      return kind === "2d" ? canvasContext() : null;
    },
    focus() {
      record("focus " + (el.name || ""));
    },
    setSelectionRange(at, to) {
      record("select " + (el.name || "") + " " + at + " " + to);
    },
    children: [],
    parentNode: null,
    textContent: "",
    value: "",
    name: "",
    listeners: {},
    style: {
      props: {},
      setProperty(name, value) {
        this.props[name] = value;
      },
    },
    addEventListener(type, fn) {
      (el.listeners[type] = el.listeners[type] ?? []).push(fn);
    },
    appendChild(child) {
      child.parentNode = el;
      el.children.push(child);
      return child;
    },
    removeChild(child) {
      el.children = el.children.filter((x) => x !== child);
      child.parentNode = null;
      return child;
    },
    // A child that already sits here moves: it leaves its place first.
    insertBefore(child, ref) {
      child.parentNode = el;
      el.children = el.children.filter((x) => x !== child);
      const at = ref === null ? -1 : el.children.indexOf(ref);
      el.children.splice(at < 0 ? el.children.length : at, 0, child);
      return child;
    },
  };
  Object.defineProperty(el, "firstChild", {
    get() {
      return el.children[0] ?? null;
    },
  });
  return el;
}

const body = element("body");
const root = element("div");
root.id = "emo-root";
body.appendChild(root);

globalThis.document = {
  title: "",
  body,
  getElementById: (id) => (id === "emo-root" ? root : null),
  createElement: element,
  createTextNode: (data) => ({ nodeType: 3, data }),
};
globalThis.window = { innerWidth: 800, innerHeight: 600 };

// The page's animation frame, absent from Node: a timer turn is enough
// for a stub, and the backend's clock only calls it for a frame sub.
if (typeof globalThis.requestAnimationFrame !== "function") {
  globalThis.requestAnimationFrame = (fn) => setTimeout(() => fn(Date.now()), 0);
  globalThis.cancelAnimationFrame = (id) => clearTimeout(id);
}

function findTagged(node, tag) {
  if (node.name === "event" && String(node.value) === tag) {
    return node;
  }
  for (const child of node.children) {
    const found = findTagged(child, tag);
    if (found) {
      return found;
    }
  }
  return null;
}

// An editable field carries its tag as the `name` `emo-<tag>`, the same
// markup contract `ui_ssr` emits.
function findInput(node, name) {
  if (node.tagName === "input" && node.name === name) {
    return node;
  }
  for (const child of node.children) {
    const found = findInput(child, name);
    if (found) {
      return found;
    }
  }
  return null;
}

// The canvas carrying a pointer tag, set by `dom_connect_point`.
function findPoint(node, tag) {
  if (node.emoPointTag === Number(tag)) {
    return node;
  }
  for (const child of node.children) {
    const found = findPoint(child, tag);
    if (found) {
      return found;
    }
  }
  return null;
}

const pointerTypes = {
  1: "mousemove",
  2: "mousedown",
  3: "mouseup",
  4: "wheel",
  5: "mouseenter",
  6: "mouseleave",
};

const tick = () => new Promise((done) => setTimeout(done, 0));

// A clock-driven program (step 99) keeps scheduling turns after the
// import returns: a timer fires, the model reschedules, a frame re-arms.
// The harness cannot see the bundle's clock, so it watches the one thing
// a delivery is observable by — a printed line — and pumps turns until a
// run of them prints nothing new. The cap keeps a runaway clock from
// hanging the gate; a program whose subscriptions never stop is a
// failure the alarm would otherwise have to catch.
let printed = 0;
const emit = console.log.bind(console);
console.log = (...args) => {
  printed += 1;
  emit(...args);
};

async function settle() {
  let quiet = 0;
  for (let turn = 0; turn < 400 && quiet < 3; turn += 1) {
    const before = printed;
    await tick();
    quiet = printed === before ? quiet + 1 : 0;
  }
}

await import(pathToFileURL(resolve(bundle)).href);
await tick();
// A clock-driven bundle delivers on turns it schedules itself, so the
// import returning is not the program being done. Pump until it quiets.
await settle();

// The core's key vocabulary, for the steps that press a key.
const keyNumbers = { Enter: 10, Escape: 27, Tab: 9 };
// 1017 is Shift-Tab: the same DOM key with the shift held, which is what
// the host maps onto the core's key.
const keyNames = { 10: "Enter", 27: "Escape", 9: "Tab", 1017: "Tab" };

// A step is a tag to click, `tag=text` to type into the field carrying
// that tag, or `tag^key` to press a key on it: the field's `keydown`
// listeners fire with the key's name, which is what a pressed key is to
// the runtime's host.
for (const step of script.split(",").filter((s) => s.length > 0)) {
  // A pointer step: `tag@kind:x:y:dx:dy:mods`, fired on the canvas
  // carrying the tag with the element's own coordinates.
  const at = step.indexOf("@");
  if (at >= 0) {
    const tag = step.slice(0, at);
    const [kind, x, y, dx, dy, mods] = step.slice(at + 1).split(":").map(Number);
    const node = findPoint(root, tag);
    if (node === null) {
      console.error("page: no canvas carries pointer event " + tag);
      process.exit(1);
    }
    const type = pointerTypes[kind];
    if (type === undefined) {
      console.error("page: no pointer kind " + kind);
      process.exit(1);
    }
    const event = {
      offsetX: x,
      offsetY: y,
      deltaX: dx,
      deltaY: dy,
      shiftKey: (mods & 1) !== 0,
      ctrlKey: (mods & 2) !== 0,
      altKey: (mods & 4) !== 0,
      metaKey: (mods & 8) !== 0,
    };
    for (const fn of node.listeners[type] ?? []) {
      fn(event);
    }
    await tick();
    continue;
  }

  const caret = step.indexOf("^");
  const eq = step.indexOf("=");
  const tag = step.slice(0, caret >= 0 ? caret : eq >= 0 ? eq : step.length);
  const text = eq >= 0 ? step.slice(eq + 1) : null;
  const key = caret >= 0 ? Number(step.slice(caret + 1)) : null;
  const target =
    text === null && key === null
      ? findTagged(root, tag)
      : findInput(root, "emo-" + tag);
  if (target === null) {
    console.error("page: no element carries event " + tag);
    process.exit(1);
  }
  if (key !== null) {
    const name = keyNames[key];
    if (name === undefined) {
      console.error("page: no key number " + key + " in the vocabulary");
      process.exit(1);
    }
    for (const fn of target.listeners.keydown ?? []) {
      fn({ key: name, shiftKey: key === 1017, preventDefault() {} });
    }
    await tick();
    continue;
  }
  if (text !== null) {
    target.value = text;
    for (const fn of target.listeners.input ?? []) {
      fn();
    }
    await tick();
    continue;
  }
  const listeners = target.listeners.click ?? [];
  if (listeners.length === 0) {
    console.error("page: the element carrying event " + tag + " has no click listener");
    process.exit(1);
  }
  for (const click of listeners) {
    click();
  }
  await tick();
}

// One more turn for a deferred focus or selection the last step
// scheduled, so the record is complete before it is printed.
await tick();

// The canvas golden reads the recorded 2D calls instead of a page.
if (process.argv[4] === "--draw") {
  for (const line of drawCalls) {
    console.log(line);
  }
}
