import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import vm from "node:vm";

const reports = [];
let sample, stopped = false;
class Peer {
  async getStats() {
    return new Map([
      ["codec", {mimeType: "video/H264"}],
      ["v", {type: "inbound-rtp", kind: "video", codecId: "codec", framesDecoded: 91}],
      ["a", {type: "inbound-rtp", kind: "audio", totalSamplesReceived: 123}],
      ["d", {type: "data-channel", messagesSent: 7, label: "private"}],
      ["c", {type: "local-candidate", address: "private"}]
    ]);
  }
}
const window = {RTCPeerConnection: Peer};
vm.runInNewContext(readFileSync(new URL("probe.js", import.meta.url), "utf8"), {
  window, console: {info: line => reports.push(JSON.parse(line.slice("CloudNowLuna ".length)))},
  setInterval: f => { sample = f; return 1; },
  clearInterval: id => { stopped = id === 1; }
});
const peer = new window.RTCPeerConnection();
assert(peer instanceof Peer);
await sample();
assert.deepEqual(reports.at(-1), {
  id: 1, media: [{kind: "video", codec: "video/H264", frames: 91}, {kind: "audio", samples: 123}],
  channels: [{sent: 7}]
});
peer.signalingState = "closed";
await sample();
assert(stopped);

let observer;
class PerformanceObserver {
  constructor(callback) { observer = callback; }
  observe(options) { assert.equal(options.buffered, true); }
}
const events = [];
vm.runInNewContext(readFileSync(new URL("probe.js", import.meta.url), "utf8"), {
  window: {PerformanceObserver}, URL, console: {info: line => events.push(line)}
});
observer({getEntries: () => [
  {initiatorType: "fetch", name: "https://example.org/Session/private?auth=secret", startTime: 2.2, duration: 3.9},
  {initiatorType: "fetch", name: "https://example.org/private?launch=secret"},
  {initiatorType: "img", name: "https://example.org/session"},
  {initiatorType: "fetch", name: "invalid"}
]});
assert.deepEqual(events, [
  'CloudNowLuna {"ready":true}',
  'CloudNowLuna {"stage":"session","startMs":2,"durationMs":4}'
]);
