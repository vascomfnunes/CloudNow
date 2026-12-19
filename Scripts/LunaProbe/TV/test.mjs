import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import vm from "node:vm";

const script = readFileSync(new URL("App/Bridge.js",import.meta.url),"utf8");
function page(origin, frame = false) {
    const window = new EventTarget();
    const sent = [];
    window.webkit = {messageHandlers:{probe:{postMessage:raw=>sent.push(JSON.parse(raw))}}};
    const navigator = {};
    vm.runInNewContext("(()=>{const local=false, checkOffer=false;\n"+script+"\n})();", {
        window, top:frame ? {} : window, navigator, location:{origin}, crypto, performance,
        Event, EventTarget, setTimeout, clearTimeout, btoa, atob
    });
    return {window,navigator,sent};
}

for (const origin of ["https://www.amazon.com","https://luna.amazon.com.example.org","http://luna.amazon.com",
                       "https://luna.amazon.co.uk:8080","null"]) {
    assert.equal(page(origin).sent.length,0);
}
assert.equal(page("https://luna.amazon.com",true).sent.length,0);
for (const origin of ["https://luna.amazon.com","https://luna.amazon.co.uk"]) {
    const {window,navigator,sent} = page(origin);
    const {doc,op} = sent[0];
    assert.equal(op,"ready");
    const events = [];
    for (const type of ["gamepadconnected","gamepaddisconnected"]) {
        window.addEventListener(type,e=>events.push([e.type,e.gamepad.connected]));
    }
    const message = {event:"gamepad",connected:true,axes:[0,1,0,-1],buttons:[0,1],pressed:[false,true]};
    window.__cloudNowReply({...message,doc:"old"});
    assert.equal(navigator.getGamepads()[0],null);
    window.__cloudNowReply({...message,doc});
    window.__cloudNowReply({...message,doc});
    assert.equal(navigator.getGamepads()[0].buttons[1].pressed,true);
    window.__cloudNowReply({doc,event:"gamepad",connected:false});
    assert.deepEqual(events,[["gamepadconnected",true],["gamepaddisconnected",false]]);
    const pc = new window.RTCPeerConnection();
    const created = sent.at(-1);
    assert.equal(created.op,"create");
    window.__cloudNowReply({doc,seq:created.seq});
    pc.close();
    pc.close();
    assert.equal(sent.filter(m=>m.op==="close").length,1);
    window.__cloudNowReply({doc,seq:sent.at(-1).seq});
    await pc.closing;
    window.dispatchEvent(new Event("pagehide"));
    assert.equal(sent.at(-1).op,"leave");
}
console.log("Bridge origin, lifecycle and gamepad tests passed");

// Remote spatial navigation (Nav.js) tests
const navScript = readFileSync(new URL("App/Nav.js", import.meta.url), "utf8");
assert.equal(navScript.includes("messageHandlers"), false, "Nav.js must not reference webkit.messageHandlers");
assert.equal(navScript.includes("RTCPeerConnection"), false, "Nav.js must not reference RTCPeerConnection");
assert.equal(navScript.includes("document.cookie"), false, "Nav.js must not read cookies");

function makeNode(tag, rect, attrs = {}, parent = null) {
    const node = {
        tagName: tag.toUpperCase(),
        isConnected: true,
        parentElement: parent,
        children: [],
        style: {},
        attrs,
        clicked: 0,
        getAttribute(name) { return this.attrs[name] ?? null; },
        setAttribute(name, val) { this.attrs[name] = val; },
        getBoundingClientRect() {
            return {left: rect.x, top: rect.y, right: rect.x + rect.w, bottom: rect.y + rect.h, width: rect.w, height: rect.h};
        },
        contains(other) {
            let cur = other;
            while (cur) { if (cur === this) return true; cur = cur.parentElement; }
            return false;
        },
        closest(sel) {
            let cur = this;
            while (cur) {
                if (sel.includes("aria-hidden") && cur.attrs["aria-hidden"] === "true") return cur;
                cur = cur.parentElement;
            }
            return null;
        },
        appendChild(child) { child.parentElement = this; this.children.push(child); return child; },
        focus() { doc.activeElement = this; },
        click() { this.clicked += 1; },
        events: [],
        dispatchEvent(ev) { this.events.push(ev.type); },
        scrollIntoView() {},
        querySelectorAll(sel) {
            const out = [];
            const walk = n => {
                for (const c of n.children) {
                    if (matches(c, sel)) out.push(c);
                    walk(c);
                }
            };
            walk(this);
            return out;
        },
    };
    if (parent) parent.children.push(node);
    return node;
}

function matches(node, sel) {
    if (sel.includes("role='dialog'")) return node.attrs.role === "dialog";
    if (sel === "[tabindex='-1']") return node.attrs.tabindex === "-1";
    if (node.tagName === "A" && "href" in node.attrs) return true;
    if (node.tagName === "BUTTON" && !node.attrs.disabled) return true;
    if (node.tagName === "INPUT" && node.attrs.type !== "hidden") return true;
    if (node.attrs.role === "button") return true;
    if (node.attrs.tabindex !== undefined && node.attrs.tabindex !== "-1") return true;
    return false;
}

let doc;
function makeNavEnv() {
    const body = makeNode("body", {x: 0, y: 0, w: 1920, h: 1080});
    doc = {
        body,
        documentElement: {scrollHeight: 1080, appendChild: c => body.appendChild(c)},
        activeElement: null,
        getElementById(id) { return body.children.find(c => c.id === id) ?? null; },
        createElement(tag) { return makeNode(tag, {x: 0, y: 0, w: 0, h: 0}); },
        querySelectorAll(sel) { return body.querySelectorAll(sel); },
    };
    const win = {
        innerWidth: 1920,
        innerHeight: 1080,
        scrollY: 0,
        addEventListener() {},
        scrollBy(_x, dy) { this.scrollY = Math.max(0, Math.min(doc.documentElement.scrollHeight - this.innerHeight, this.scrollY + dy)); },
    };
    vm.runInNewContext(navScript, {window: win, document: doc, Event, getComputedStyle: () => ({display: "block", visibility: "visible", opacity: "1", pointerEvents: "auto"})});
    return {win, body, doc, nav: win.__cloudNowNav};
}

{
    const {body, nav} = makeNavEnv();
    const homeLink = makeNode("a", {x: 100, y: 20, w: 80, h: 40}, {href: "/"}, body);
    // Nested div[role=button] inside <a> should be deduplicated
    makeNode("div", {x: 110, y: 25, w: 60, h: 30}, {role: "button", tabindex: "-1"}, homeLink);
    const signIn = makeNode("button", {x: 1500, y: 20, w: 120, h: 40}, {}, body);
    const play = makeNode("button", {x: 100, y: 300, w: 160, h: 50}, {}, body);

    assert.equal(nav("enter"), "moved");
    assert.equal(doc.activeElement, homeLink);
    assert.equal(nav("up"), "edge");
    assert.equal(nav("right"), "moved");
    assert.equal(doc.activeElement, signIn);
    assert.equal(nav("down"), "moved");
    assert.equal(doc.activeElement, play);
    assert.equal(nav("select"), "activated");
    assert.equal(play.clicked, 1);
    assert.equal(nav("leave"), "left");
    assert.equal(doc.getElementById("__cloudnow_nav_ring").style.display, "none");

    // Full-screen modal/dialog scoping (e.g. Cookie Notice overlay)
    const dialog = makeNode("div", {x: 0, y: 0, w: 1920, h: 1080}, {role: "dialog"}, body);
    const accept = makeNode("button", {x: 100, y: 800, w: 200, h: 48}, {}, dialog);
    assert.equal(nav("enter"), "moved");
    assert.equal(doc.activeElement, accept);
    assert.equal(nav("select"), "activated");
    assert.equal(accept.clicked, 1);

    // Text input returns metadata JSON without reading value, and "set" updates it with events
    const email = makeNode("input", {x: 100, y: 740, w: 300, h: 40}, {type: "email", "aria-label": "Email", placeholder: "you@example.com"}, dialog);
    email.value = "secret-existing";
    assert.equal(nav("up"), "moved");
    assert.equal(doc.activeElement, email);
    const meta = JSON.parse(nav("select"));
    assert.deepEqual(meta, {kind: "input", type: "email", placeholder: "you@example.com", label: "Email"});
    assert.equal("value" in meta, false);
    assert.equal(nav("set", "user@example.com"), "set");
    assert.equal(email.value, "user@example.com");
    assert.deepEqual(email.events, ["input", "change"]);

    // Submit/checkbox inputs activate instead of prompting for text
    const submit = makeNode("input", {x: 500, y: 740, w: 120, h: 40}, {type: "submit"}, dialog);
    assert.equal(nav("right"), "moved");
    assert.equal(doc.activeElement, submit);
    assert.equal(nav("select"), "activated");
    assert.equal(submit.clicked, 1);
}
{
    // Carousel row container with tabindex="0" should be skipped so individual game tiles focus
    const {body, nav} = makeNavEnv();
    const row = makeNode("div", {x: 40, y: 400, w: 1800, h: 320}, {tabindex: "0"}, body);
    const game1 = makeNode("div", {x: 60, y: 420, w: 220, h: 280}, {role: "button", tabindex: "0"}, row);
    const game2 = makeNode("div", {x: 310, y: 420, w: 220, h: 280}, {role: "button", tabindex: "-1"}, row);
    assert.equal(nav("enter"), "moved");
    assert.equal(doc.activeElement, game1);
    assert.equal(nav("right"), "moved");
    assert.equal(doc.activeElement, game2);
    assert.equal(nav("select"), "activated");
    assert.equal(game2.clicked, 1);
    assert.equal(row.clicked, 0);
}
{
    // Narrow modal card with role="dialog" must not exclude sibling action buttons below it
    const {body, nav} = makeNavEnv();
    const card = makeNode("div", {x: 600, y: 350, w: 720, h: 220}, {role: "dialog"}, body);
    const link = makeNode("a", {x: 700, y: 450, w: 120, h: 30}, {href: "#"}, card);
    const cancel = makeNode("div", {x: 600, y: 620, w: 220, h: 48}, {tabindex: "-1"}, body);
    const switchBtn = makeNode("div", {x: 860, y: 620, w: 260, h: 48}, {tabindex: "-1"}, body);
    assert.equal(nav("enter"), "moved");
    assert.equal(doc.activeElement, link);
    assert.equal(nav("down"), "moved");
    assert.equal(doc.activeElement, cancel);
    assert.equal(nav("right"), "moved");
    assert.equal(doc.activeElement, switchBtn);
    assert.equal(nav("select"), "activated");
    assert.equal(switchBtn.clicked, 1);
}
console.log("Nav.js spatial navigation tests passed");
