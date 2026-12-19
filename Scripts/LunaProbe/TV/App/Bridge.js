// WebSurface injects this closure into the main frame at document start.
if (window !== top || (!local && !["https://luna.amazon.com", "https://luna.amazon.co.uk"].includes(location.origin))) return;
const doc = Array.from(crypto.getRandomValues(new Uint8Array(16)), n => n.toString(16).padStart(2,"0")).join("");
const pending = new Map(), peers = new Map();
let sequence = 0, nextPeer = 0;
function post(op, peer = 0, args = {}, seq = 0) {
    window.webkit.messageHandlers.probe.postMessage(JSON.stringify({doc, peer, args, op, seq}));
}
function request(op, peer, args) {
    return new Promise((resolve, reject) => {
        const seq = ++sequence;
        const timer = setTimeout(() => {
            pending.delete(seq);
            reject(new Error("Native timeout on " + op));
        }, 15000);
        pending.set(seq, packet => {
            clearTimeout(timer);
            if (packet.error) reject(new Error("Native failure on " + op));
            else resolve(packet.value);
        });
        post(op, peer, args, seq);
    });
}
window.__cloudNowReply = packet => {
    if (packet.doc !== doc) return;
    if (packet.event === "gamepad") return updatePad(packet);
    if (packet.seq) {
        const finish = pending.get(packet.seq);
        pending.delete(packet.seq);
        finish?.(packet);
    } else peers.get(packet.peer)?.receive(packet);
};
let pad = null;
function updatePad(p) {
    if (!p.connected) {
        if (pad) { pad.connected = false; notifyPad("gamepaddisconnected"); }
        pad = null;
        return;
    }
    const isNew = !pad;
    pad ??= {id:p.id||"CloudNow Controller",index:0,mapping:"standard",connected:true};
    if (p.id) pad.id = p.id;
    pad.timestamp = performance.now();
    pad.axes = p.axes;
    pad.buttons = p.buttons.map((value,i)=>({value,pressed:p.pressed[i],touched:value>0}));
    if (isNew) notifyPad("gamepadconnected");
}
function notifyPad(type) {
    window.dispatchEvent(Object.assign(new Event(type),{gamepad:pad}));
}
if (!local) {
    Object.defineProperty(navigator,"getGamepads",{configurable:true,value:()=>[
        pad ? {...pad, axes:pad.axes.slice(), buttons:pad.buttons.map(b=>({...b}))} : null,
        null,null,null
    ]});
    // iPadOS Safari UA passes Luna's browser check; report standalone PWA mode so it skips "Add to Home Screen".
    Object.defineProperty(navigator,"standalone",{configurable:true,value:true});
    if (typeof window.matchMedia === "function") {
        const origMatchMedia = window.matchMedia.bind(window);
        window.matchMedia = query => {
            if (typeof query === "string" && /display-mode\s*:\s*standalone/i.test(query)) {
                return Object.assign(new EventTarget(), {
                    matches: true, media: query, onchange: null,
                    addListener() {}, removeListener() {},
                });
            }
            return origMatchMedia(query);
        };
    }
}
post("ready");

class Events extends EventTarget {
    fire(type, fields = {}) {
        const event = Object.assign(new Event(type), fields);
        this.dispatchEvent(event);
        this["on" + type]?.(event);
    }
}
class Description {
    constructor({type,sdp}) { this.type = type; this.sdp = sdp; }
    toJSON() { return {type:this.type, sdp:this.sdp}; }
}
class Candidate {
    constructor({candidate,sdpMid,sdpMLineIndex}) { Object.assign(this,{candidate,sdpMid,sdpMLineIndex}); }
    toJSON() { return {...this}; }
}
function encode(data) {
    const bytes = ArrayBuffer.isView(data)
        ? new Uint8Array(data.buffer, data.byteOffset, data.byteLength) : new Uint8Array(data);
    let text = "";
    for (let i=0; i<bytes.length; i+=8192) text += String.fromCharCode(...bytes.subarray(i,i+8192));
    return btoa(text);
}
class Channel extends Events {
    constructor(pc, key, label, opts) {
        super();
        this.pc = pc;
        this.key = key;
        this.label = label;
        this.id = opts.id ?? null;
        this.ordered = opts.ordered ?? true;
        this.maxRetransmits = opts.maxRetransmits ?? null;
        this.protocol = opts.protocol ?? "";
        this.readyState = "connecting";
        this.binaryType = "arraybuffer";
        this.bufferedAmount = 0;
    }
    send(data) {
        if (this.readyState !== "open") throw new DOMException("Channel closed","InvalidStateError");
        const binary = typeof data !== "string";
        if (binary && !ArrayBuffer.isView(data) && !(data instanceof ArrayBuffer)) throw new TypeError("Expected bytes or string");
        const size = binary ? data.byteLength : data.length;
        this.bufferedAmount += size;
        this.pc.call("send",{channel:this.key,binary,payload:binary ? encode(data) : data})
            .catch(error => this.fire("error",{error})).finally(() => { this.bufferedAmount -= size; });
    }
    close() {
        if (["closed","closing"].includes(this.readyState)) return;
        this.readyState = "closing";
        this.pc.call("channelClose",{channel:this.key}).catch(error => this.fire("error",{error}));
    }
}
class Peer extends Events {
    constructor(options = {}) {
        super();
        this.key = ++nextPeer;
        peers.set(this.key,this);
        this.options = options;
        this.connectionState = this.iceConnectionState = this.iceGatheringState = "new";
        this.signalingState = "stable";
        this.localDescription = this.remoteDescription = null;
        this.channels = new Map();
        this.transceivers = [];
        this.queue = request("create",this.key,options);
        this.queue.catch(error => this.fire("error",{error}));
    }
    call(op,args = {}) {
        const result = this.queue.then(() => request(op,this.key,args));
        this.queue = result.catch(error => {
            this.fire("error",{error});
            if (["transceiver","channel"].includes(op)) throw error;
        });
        return result;
    }
    getConfiguration() { return this.options; }
    getTransceivers() { return this.transceivers.slice(); }
    getReceivers() { return this.transceivers.map(t=>t.receiver); }
    getSenders() { return this.transceivers.map(t=>t.sender); }
    addTransceiver(kind, options = {}) {
        if (!["audio","video"].includes(kind)) throw new TypeError("Use an audio or video kind");
        const receiver = {track:{kind,id:kind,enabled:true},getStats:()=>this.getStats()};
        const t = {receiver,sender:{track:null},direction:"recvonly",mid:null};
        this.transceivers.push(t);
        this.call("transceiver",{kind}).catch(()=>{});
        return t;
    }
    createDataChannel(label,options = {}) {
        if (options.negotiated || options.maxPacketLifeTime != null) throw new TypeError("Only in-band channels supported");
        const channel = this.channels.size;
        const dc = new Channel(this,channel,label,options);
        this.channels.set(channel,dc);
        this.call("channel",{...options,channel,label}).catch(error=>dc.fire("error",{error}));
        return dc;
    }
    async createOffer(options = {}) {
        for (const kind of ["audio","video"]) {
            if (options[kind === "audio" ? "offerToReceiveAudio" : "offerToReceiveVideo"] &&
                !this.getReceivers().some(r=>r.track.kind===kind)) this.addTransceiver(kind);
        }
        return new Description(await this.call("offer"));
    }
    async createAnswer() { return new Description(await this.call("answer")); }
    async setLocalDescription(desc) {
        desc ??= await (this.signalingState === "have-remote-offer" ? this.createAnswer() : this.createOffer());
        await this.call("local",desc);
        this.localDescription = new Description(desc);
        if (this.gathered) this.localDescription.sdp = this.gathered;
        this.signalingState = desc.type === "offer" ? "have-local-offer" : "stable";
        this.fire("signalingstatechange");
    }
    async setRemoteDescription(desc) {
        await this.call("remote",desc);
        this.remoteDescription = new Description(desc);
        this.signalingState = desc.type === "offer" ? "have-remote-offer" : "stable";
        this.fire("signalingstatechange");
    }
    addIceCandidate(candidate) { return this.call("candidate", candidate ?? {}); }
    async getStats() { return new Map((await this.call("stats")).map(row=>[row.id,row])); }
    close() {
        if (this.connectionState === "closed") return this.closing;
        this.connectionState = this.signalingState = this.iceConnectionState = "closed";
        peers.delete(this.key);
        for (const dc of this.channels.values()) {
            if (dc.readyState !== "closed") { dc.readyState = "closed"; dc.fire("close"); }
        }
        this.closing = request("close",this.key);
        this.closing.catch(()=>{});
    }
    receive(p) {
        const dc = this.channels.get(p.channel);
        switch (p.event) {
        case "state":
            if (p.sdp) {
                this.gathered = p.sdp;
                if (this.localDescription) this.localDescription.sdp = p.sdp;
            }
            for (const key of ["connectionState","iceConnectionState","iceGatheringState"]) {
                if (this[key] === p[key]) continue;
                this[key] = p[key];
                this.fire(key.toLowerCase()+"change");
                if (key === "connectionState" && p[key] === "connected" && pad) notifyPad("gamepadconnected");
                if (key === "iceGatheringState" && p[key] === "complete") this.fire("icecandidate",{candidate:null});
            }
            break;
        case "candidate": this.fire("icecandidate",{candidate:new Candidate(p)}); break;
        case "track": {
            const t = this.transceivers.find(x=>x.receiver.track.kind===p.kind);
            if (t) this.fire("track",{transceiver:t,receiver:t.receiver,track:t.receiver.track,streams:[]});
            break;
        }
        case "incoming": {
            const channel = new Channel(this,p.channel,p.label,p);
            this.channels.set(p.channel,channel);
            this.fire("datachannel",{channel});
            break;
        }
        case "channel":
            if (!dc || dc.readyState === p.state) break;
            dc.id = p.id;
            dc.readyState = p.state;
            dc.fire(p.state === "closed" ? "close" : p.state);
            break;
        case "message": {
            let data = p.payload;
            if (p.binary) {
                data = Uint8Array.from(atob(data),c=>c.charCodeAt(0)).buffer;
                if (dc.binaryType === "blob") data = new Blob([data]);
            }
            dc.fire("message",{data});
        }
        }
    }
}
Object.assign(window,{RTCPeerConnection:Peer,RTCDataChannel:Channel,RTCSessionDescription:Description,RTCIceCandidate:Candidate});
window.addEventListener("pagehide",()=>{
    for (const pc of peers.values()) pc.close();
    post("leave");
    pad = null;
});
window.addEventListener("pageshow",event=>{ if(event.persisted) post("ready"); });

if (checkOffer) {
    window.addEventListener("load", async () => {
        const test = new RTCPeerConnection();
        try {
            test.addTransceiver("audio");
            test.addTransceiver("video");
            test.createDataChannel("check");
            const offer = await test.createOffer();
            if (!/H264\/90000/i.test(offer.sdp) || !/opus\/48000/i.test(offer.sdp) ||
                !offer.sdp.includes("webrtc-datachannel")) throw new Error("missing codecs");
            test.close();
            await test.closing;
            post("offer-ok");
        } catch { post("offer-failed"); }
        finally { test.close(); }
    },{once:true});
}

if (local) runTest().catch(()=>post("failed-test"));
async function runTest() {
    const until = async check => {
        const deadline = Date.now()+10000;
        while (!await check()) {
            if (Date.now()>deadline) throw new Error("test timeout");
            await new Promise(resolve=>setTimeout(resolve,50));
        }
    };
    const a = new RTCPeerConnection(), b = new RTCPeerConnection();
    try {
        a.addTransceiver("video",{direction:"recvonly"});
        a.addTransceiver("audio",{direction:"recvonly"});
        await b.call("source");
        const fast = a.createDataChannel("fast",{ordered:false,maxRetransmits:0});
        const reliable = a.createDataChannel("reliable");
        const received = new Set(), echoed = new Set();
        b.ondatachannel = ({channel}) => {
            channel.onmessage = ({data}) => {
                received.add(channel.label);
                channel.send(data);
            };
        };
        fast.onmessage = ({data})=>{ if (new Uint8Array(data).join(",")==="0,127,255") echoed.add("fast"); };
        reliable.onmessage = ({data})=>{ if(data==="hello") echoed.add("reliable"); };
        async function exchange(from,to,desc) {
            await from.setLocalDescription(desc);
            await until(()=>from.iceGatheringState==="complete");
            await to.setRemoteDescription(from.localDescription);
        }
        await exchange(a,b,await a.createOffer());
        await exchange(b,a,await b.createAnswer());
        await until(()=>fast.readyState==="open" && reliable.readyState==="open" &&
            [...b.channels.values()].filter(c=>c.readyState==="open").length===2);
        post("connected");
        fast.send(new Uint8Array([0,127,255]));
        reliable.send("hello");
        await until(()=>received.size===2 && echoed.size===2);
        await b.call("pump");
        await until(async()=>[...(await a.getStats()).values()].some(s=>s.type==="inbound-rtp" &&
            s.framesDecoded>=30 && s.frameWidth===1920 && s.frameHeight===1080));
        a.close();
        b.close();
        await Promise.all([a.closing,b.closing]);
        post("passed");
    } finally { a.close(); b.close(); }
}
