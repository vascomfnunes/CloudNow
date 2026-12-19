(() => {
  const report = console.info.bind(console);
  const log = value => report("CloudNowLuna " + JSON.stringify(value));
  log({ready: true});
  // Keep only fixed categories. Resource URLs can contain account data.
  if (window.PerformanceObserver) {
    const stages = ["auth", "login", "entitlement", "catalog", "getpage",
      "launch", "session", "stream", "signal", "heartbeat", "queue", "graphql"];
    new window.PerformanceObserver(list => {
      for (const entry of list.getEntries()) {
        if (!["fetch", "xmlhttprequest"].includes(entry.initiatorType)) continue;
        let path;
        try {
          path = new URL(entry.name).pathname.toLowerCase();
        } catch {
          continue;
        }
        const stage = stages.find(name => path.includes(name));
        if (stage) log({stage, startMs: Math.round(entry.startTime), durationMs: Math.round(entry.duration)});
      }
    }).observe({type: "resource", buffered: true});
  }
  if (!window.RTCPeerConnection) return;
  let count = 0;
  window.RTCPeerConnection = new Proxy(window.RTCPeerConnection, {
    construct(target, args, type) {
      const peer = Reflect.construct(target, args, type);
      const id = ++count;
      log({id, created: true});
      const timer = setInterval(async () => {
        if (peer.signalingState === "closed") {
          clearInterval(timer);
          return;
        }
        try {
          const stats = await peer.getStats();
          const media = [];
          const channels = [];
          stats.forEach(s => {
            if (s.type === "inbound-rtp") {
              media.push({
                kind: s.kind, codec: stats.get(s.codecId)?.mimeType,
                bytes: s.bytesReceived, frames: s.framesDecoded,
                width: s.frameWidth, height: s.frameHeight, fps: s.framesPerSecond,
                samples: s.totalSamplesReceived
              });
            }
            if (s.type === "data-channel") {
              channels.push({state: s.state, sent: s.messagesSent, received: s.messagesReceived});
            }
          });
          log({id, state: peer.connectionState, signaling: peer.signalingState,
            gathering: peer.iceGatheringState, ice: peer.iceConnectionState,
            local: peer.localDescription?.type, remote: peer.remoteDescription?.type,
            media, channels});
        } catch {
          log({id, statsUnavailable: true});
        }
      }, 3000);
      return peer;
    }
  });
})();
