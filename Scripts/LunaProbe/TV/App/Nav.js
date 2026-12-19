// One-way DOM spatial navigation and visible focus ring for tvOS remote input.
// Intentionally isolated from the WebRTC bridge and native message handlers.
(() => {
    if (window.__cloudNowNav) return;

    const RING_ID = "__cloudnow_nav_ring";
    const SELECTOR = [
        "a[href]",
        "button:not(:disabled)",
        "input:not([type='hidden']):not(:disabled)",
        "select:not(:disabled)",
        "textarea:not(:disabled)",
        "[tabindex]:not([tabindex='-1'])",
        "[role='button']:not([aria-disabled='true'])",
        "[role='link']:not([aria-disabled='true'])",
        "[role='checkbox']:not([aria-disabled='true'])",
        "[role='switch']:not([aria-disabled='true'])",
        "[role='menuitem']:not([aria-disabled='true'])",
        "[role='tab']:not([aria-disabled='true'])",
    ].join(",");

    let current = null;
    let active = false;
    let ring = null;

    function ensureRing() {
        if (ring && ring.isConnected) return ring;
        ring = document.getElementById(RING_ID);
        if (!ring) {
            ring = document.createElement("div");
            ring.id = RING_ID;
            ring.setAttribute("aria-hidden", "true");
            Object.assign(ring.style, {
                position: "fixed",
                top: "0px",
                left: "0px",
                width: "0px",
                height: "0px",
                pointerEvents: "none",
                zIndex: "2147483647",
                border: "4px solid #38bdf8",
                borderRadius: "10px",
                boxShadow: "0 0 0 3px rgba(15, 23, 42, 0.7), 0 0 22px rgba(56, 189, 248, 0.65)",
                boxSizing: "border-box",
                display: "none",
                transition: "top 90ms ease, left 90ms ease, width 90ms ease, height 90ms ease",
            });
            (document.body || document.documentElement)?.appendChild(ring);
        }
        return ring;
    }

    function hideRing() {
        if (ring) ring.style.display = "none";
    }

    function updateRing() {
        if (!active || !current || !current.isConnected) {
            hideRing();
            return;
        }
        const rect = current.getBoundingClientRect();
        if (rect.width < 2 || rect.height < 2) {
            hideRing();
            return;
        }
        const el = ensureRing();
        const pad = 4;
        el.style.display = "block";
        el.style.left = `${Math.max(0, rect.left - pad)}px`;
        el.style.top = `${Math.max(0, rect.top - pad)}px`;
        el.style.width = `${rect.width + pad * 2}px`;
        el.style.height = `${rect.height + pad * 2}px`;
    }

    function isVisible(el) {
        if (!el || !el.isConnected) return false;
        if (el.closest?.("[aria-hidden='true'], [inert]")) return false;
        const rect = el.getBoundingClientRect();
        if (rect.width < 4 || rect.height < 4) return false;
        const style = typeof getComputedStyle === "function" ? getComputedStyle(el) : null;
        if (style) {
            if (style.display === "none" || style.visibility === "hidden" || style.pointerEvents === "none") return false;
            if (parseFloat(style.opacity) === 0) return false;
        }
        return true;
    }

    function isCovered(el, rect) {
        if (typeof document.elementFromPoint !== "function") return false;
        const cx = rect.left + rect.width / 2;
        const cy = rect.top + rect.height / 2;
        const vw = window.innerWidth || 0;
        const vh = window.innerHeight || 0;
        if (cx < 0 || cy < 0 || cx >= vw || cy >= vh) return false;
        const hit = document.elementFromPoint(cx, cy);
        if (!hit) return false;
        return hit !== el && !el.contains(hit) && !hit.contains(el);
    }

    function pointerCandidates(scope) {
        if (typeof getComputedStyle !== "function") return [];
        const all = [...scope.querySelectorAll("div, span, label, li, p")];
        const out = [];
        for (const el of all) {
            if (!isVisible(el)) continue;
            const style = getComputedStyle(el);
            if (style?.cursor !== "pointer") continue;
            const r = el.getBoundingClientRect();
            if (r.width < 20 || r.height < 20 || r.width > 900 || r.height > 200) continue;
            out.push(el);
        }
        return out;
    }

    function queryInteractive(scope) {
        const standard = [...scope.querySelectorAll(SELECTOR)].filter(isVisible);
        const ptr = pointerCandidates(scope);
        const existing = new Set(standard);
        for (const el of ptr) {
            if (!existing.has(el)) {
                standard.push(el);
                existing.add(el);
            }
        }
        // Include focus-managed button-like div[tabindex="-1"] elements (e.g. Luna modal buttons
        // rendered outside role="dialog" without cursor:pointer on tvOS WebKit).
        for (const el of scope.querySelectorAll("[tabindex='-1']")) {
            if (existing.has(el) || !isVisible(el)) continue;
            const r = el.getBoundingClientRect();
            if (r.width < 60 || r.height < 28 || r.width > 720 || r.height > 110) continue;
            if (el.children?.length > 3) continue;
            standard.push(el);
            existing.add(el);
        }
        return standard;
    }

    function activeScope() {
        const vw = window.innerWidth || 0;
        const vh = window.innerHeight || 0;
        const dialogs = [...document.querySelectorAll("dialog[open], [role='dialog'], [role='alertdialog'], [aria-modal='true']")]
            .filter(isVisible);
        for (let i = dialogs.length - 1; i >= 0; i--) {
            const r = dialogs[i].getBoundingClientRect();
            // Only scope to a dialog if it is a full-viewport overlay (or no viewport size in tests);
            // narrow centered cards often render action buttons as siblings below the card.
            const isFull = vw === 0 || vh === 0 || (r.width >= vw * 0.7 && r.height >= vh * 0.7);
            if (isFull && queryInteractive(dialogs[i]).length > 0) return dialogs[i];
        }
        // Detect full-screen fixed-position modal overlays that omit role="dialog".
        if (typeof document.elementFromPoint === "function" && typeof getComputedStyle === "function" && vw > 0 && vh > 0) {
            const center = document.elementFromPoint(vw / 2, vh / 2);
            let node = center;
            while (node && node !== document.body && node !== document.documentElement) {
                const style = getComputedStyle(node);
                const z = parseInt(style?.zIndex || "0", 10);
                if (style?.position === "fixed" && z >= 1) {
                    const r = node.getBoundingClientRect();
                    if (r.width >= vw * 0.8 && r.height >= vh * 0.8 && queryInteractive(node).length > 0) {
                        return node;
                    }
                }
                node = node.parentElement;
            }
        }
        return document;
    }

    function isNativeFormControl(el) {
        const tag = el.tagName;
        return tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || tag === "BUTTON";
    }

    function isSemanticControl(el) {
        const tag = el.tagName;
        if (tag === "A" || tag === "BUTTON" || tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || tag === "SUMMARY") {
            return true;
        }
        const role = el.getAttribute?.("role");
        return role === "button" || role === "link" || role === "menuitem" || role === "tab" || role === "checkbox" || role === "radio" || role === "switch" || role === "option";
    }

    function candidates() {
        const scope = activeScope();
        let raw = queryInteractive(scope);
        if (scope === document) {
            const ptr = pointerCandidates(scope);
            if (ptr.length > 0) {
                const existing = new Set(raw);
                for (const el of ptr) {
                    if (!existing.has(el)) raw.push(el);
                }
            }
        }
        const set = new Set(raw);

        // Count direct/nested matching descendants for every raw element so we can
        // drop roving-tabindex row/grid containers (e.g. carousel rows) while keeping
        // the individual interactive tiles inside them.
        const descendantCount = new Map();
        for (const el of raw) {
            let parent = el.parentElement;
            while (parent && parent !== scope) {
                if (set.has(parent)) {
                    descendantCount.set(parent, (descendantCount.get(parent) || 0) + 1);
                }
                parent = parent.parentElement;
            }
        }

        const isContainer = el => {
            const count = descendantCount.get(el) || 0;
            if (count === 0) return false;
            if (!isSemanticControl(el)) return true;
            // Even if a wrapper has role="button", treat it as a container when it holds multiple interactive items.
            return count >= 2;
        };

        const nonContainers = new Set(raw.filter(el => !isContainer(el)));

        const deduped = raw.filter(el => {
            if (!nonContainers.has(el)) return false;
            let parent = el.parentElement;
            while (parent && parent !== scope) {
                if (nonContainers.has(parent) && !isNativeFormControl(el)) return false;
                parent = parent.parentElement;
            }
            return true;
        });

        const uncovered = deduped.filter(el => !isCovered(el, el.getBoundingClientRect()));
        return uncovered.length > 0 ? uncovered : deduped;
    }

    function setFocus(el) {
        current = el;
        try {
            el.focus?.({preventScroll: false});
        } catch {
            el.focus?.();
        }
        el.scrollIntoView?.({block: "nearest", inline: "nearest"});
        updateRing();
        if (typeof requestAnimationFrame === "function") requestAnimationFrame(updateRing);
    }

    function pickInitial(list) {
        if (!list.length) return null;
        const act = document.activeElement;
        if (act && list.includes(act)) return act;
        const vh = window.innerHeight || 1080;
        const inView = list.filter(el => {
            const r = el.getBoundingClientRect();
            return r.bottom > 0 && r.top < vh;
        });
        const pool = inView.length ? inView : list;
        return pool.slice().sort((a, b) => {
            const ra = a.getBoundingClientRect();
            const rb = b.getBoundingClientRect();
            if (Math.abs(ra.top - rb.top) > 24) return ra.top - rb.top;
            return ra.left - rb.left;
        })[0];
    }

    function scoreCandidate(from, to, dir) {
        const fx = from.left + from.width / 2;
        const fy = from.top + from.height / 2;
        const tx = to.left + to.width / 2;
        const ty = to.top + to.height / 2;

        let primary = 0;
        let secondary = 0;
        let overlaps = false;

        if (dir === "up") {
            if (ty >= fy - 2 || to.bottom > from.bottom - 2) return Infinity;
            primary = Math.max(0, from.top - to.bottom);
            if (primary === 0) primary = fy - ty;
            secondary = Math.abs(tx - fx);
            overlaps = to.right > from.left && to.left < from.right;
        } else if (dir === "down") {
            if (ty <= fy + 2 || to.top < from.top + 2) return Infinity;
            primary = Math.max(0, to.top - from.bottom);
            if (primary === 0) primary = ty - fy;
            secondary = Math.abs(tx - fx);
            overlaps = to.right > from.left && to.left < from.right;
        } else if (dir === "left") {
            if (tx >= fx - 2 || to.right > from.right - 2) return Infinity;
            primary = Math.max(0, from.left - to.right);
            if (primary === 0) primary = fx - tx;
            secondary = Math.abs(ty - fy);
            overlaps = to.bottom > from.top && to.top < from.bottom;
        } else if (dir === "right") {
            if (tx <= fx + 2 || to.left < from.left + 2) return Infinity;
            primary = Math.max(0, to.left - from.right);
            if (primary === 0) primary = tx - fx;
            secondary = Math.abs(ty - fy);
            overlaps = to.bottom > from.top && to.top < from.bottom;
        } else {
            return Infinity;
        }

        const weight = overlaps ? 0.5 : 2.5;
        return primary + secondary * weight;
    }

    function tryScroll(dir) {
        const delta = Math.round((window.innerHeight || 800) * 0.45);
        let node = current?.parentElement;
        while (node && node !== document.body && node !== document.documentElement) {
            const style = typeof getComputedStyle === "function" ? getComputedStyle(node) : null;
            const overflowY = style?.overflowY;
            if ((overflowY === "auto" || overflowY === "scroll") && node.scrollHeight > node.clientHeight + 2) {
                const before = node.scrollTop || 0;
                if (dir === "up" && before > 1) {
                    node.scrollTop = Math.max(0, before - delta);
                    return node.scrollTop < before;
                }
                if (dir === "down" && before < node.scrollHeight - node.clientHeight - 1) {
                    node.scrollTop = Math.min(node.scrollHeight - node.clientHeight, before + delta);
                    return node.scrollTop > before;
                }
            }
            node = node.parentElement;
        }
        const before = window.scrollY || 0;
        if (dir === "up") {
            if (before <= 1) return false;
            window.scrollBy?.(0, -delta);
            return (window.scrollY || 0) < before;
        }
        if (dir === "down") {
            const max = Math.max(0, (document.documentElement?.scrollHeight || 0) - (window.innerHeight || 0));
            if (before >= max - 1) return false;
            window.scrollBy?.(0, delta);
            return (window.scrollY || 0) > before;
        }
        return false;
    }

    const NON_TEXT_INPUT_TYPES = new Set(["submit", "button", "checkbox", "radio", "reset", "image", "file", "hidden", "range", "color"]);

    function isTextInput(el) {
        if (!el) return false;
        if (el.tagName === "TEXTAREA") return true;
        if (el.tagName === "INPUT") {
            const type = (el.getAttribute?.("type") || el.type || "text").toLowerCase();
            return !NON_TEXT_INPUT_TYPES.has(type);
        }
        return false;
    }

    function setText(text) {
        const el = current && current.isConnected ? current : document.activeElement;
        if (!isTextInput(el)) return "none";
        try {
            el.focus?.({preventScroll: true});
        } catch {
            el.focus?.();
        }
        const proto = el.tagName === "TEXTAREA"
            ? (typeof HTMLTextAreaElement !== "undefined" ? HTMLTextAreaElement.prototype : null)
            : (typeof HTMLInputElement !== "undefined" ? HTMLInputElement.prototype : null);
        const setter = proto ? Object.getOwnPropertyDescriptor(proto, "value")?.set : null;
        if (setter) setter.call(el, String(text ?? ""));
        else el.value = String(text ?? "");
        if (typeof Event === "function" && typeof el.dispatchEvent === "function") {
            el.dispatchEvent(new Event("input", {bubbles: true}));
            el.dispatchEvent(new Event("change", {bubbles: true}));
        }
        updateRing();
        return "set";
    }

    function handle(action, payload) {
        if (action === "set") return setText(payload);
        if (action === "leave") {
            active = false;
            hideRing();
            return "left";
        }
        active = true;
        const list = candidates();
        if (current && !list.includes(current)) {
            current = null;
        }
        if (action === "enter") {
            if (!current) {
                const first = pickInitial(list);
                if (!first) {
                    hideRing();
                    return "none";
                }
                setFocus(first);
                return "moved";
            }
            updateRing();
            return "moved";
        }
        if (action === "select") {
            const target = current || pickInitial(list);
            if (!target) return "none";
            if (target !== current) setFocus(target);
            target.click?.();
            if (typeof requestAnimationFrame === "function") requestAnimationFrame(updateRing);
            if (typeof setTimeout === "function") {
                setTimeout(() => { if (active) handle("enter"); }, 400);
                setTimeout(() => { if (active) handle("enter"); }, 1100);
            }
            if (isTextInput(target)) {
                const type = target.tagName === "TEXTAREA"
                    ? "textarea"
                    : (target.getAttribute?.("type") || target.type || "text").toLowerCase();
                const placeholder = (target.getAttribute?.("placeholder") || "").slice(0, 60);
                const labelText = target.getAttribute?.("aria-label") || target.labels?.[0]?.innerText || "";
                const label = labelText.trim().replace(/\s+/g, " ").slice(0, 60);
                return JSON.stringify({kind: "input", type, placeholder, label});
            }
            return "activated";
        }
        if (!current) {
            const first = pickInitial(list);
            if (!first) {
                if (action === "up" && !tryScroll("up")) return "edge";
                return tryScroll(action) ? "moved" : "none";
            }
            setFocus(first);
            return "moved";
        }

        const from = current.getBoundingClientRect();
        let best = null;
        let bestScore = Infinity;
        for (const el of list) {
            if (el === current) continue;
            const s = scoreCandidate(from, el.getBoundingClientRect(), action);
            if (s < bestScore) {
                bestScore = s;
                best = el;
            }
        }
        if (best) {
            setFocus(best);
            return "moved";
        }
        if (tryScroll(action)) {
            updateRing();
            return "moved";
        }
        return action === "up" ? "edge" : "none";
    }

    window.addEventListener?.("scroll", updateRing, true);
    window.addEventListener?.("resize", updateRing, true);
    if (typeof MutationObserver === "function" && typeof setTimeout === "function") {
        let timer = null;
        const observer = new MutationObserver(() => {
            if (!active) return;
            clearTimeout(timer);
            timer = setTimeout(() => {
                if (!active) return;
                const list = candidates();
                if (!current || !list.includes(current)) {
                    handle("enter");
                } else {
                    updateRing();
                }
            }, 250);
        });
        const root = document.body || document.documentElement;
        if (root) observer.observe(root, {childList: true, subtree: true, attributes: true, attributeFilter: ["aria-hidden", "style", "class"]});
    }
    Object.defineProperty(window, "__cloudNowNav", {value: handle});
})();
