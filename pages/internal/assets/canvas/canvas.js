// Flow's canvas toolkit (docs/design/interactive-pages.md §6.5, §6.9), added by the pages
// service to every HTML file of a canvas. It gives the page:
//
//   flow.send(text), flow.choose(option), flow.set(name, value)
//
// and a comment mode the shell turns on: click an element, or select text, pick a
// reaction and write a comment. It hides what the page marks `data-flow-annotation` when
// the frame asks for the clean view, and always in print, and hands a click on a link out
// of the canvas to the frame, which a canvas cannot open itself. Everything
// goes to the parent frame by postMessage; the shell (Flow's code) decides what to do
// with it. The toolkit's own UI lives in a shadow
// root, so the page's CSS does not reach it. The root is open: a closed one kept browser
// automation (an agent checking a page, a Playwright test) from finding the comment box by
// role, and it guarded nothing, since the page's own script can post the same messages.
(() => {
  "use strict";
  if (window.__flowCanvasToolkit) return;
  window.__flowCanvasToolkit = true;

  // The frames that may drive the toolkit: the page's shell and the Flow app. The pages
  // service writes them in when it serves this file.
  const ALLOWED_ORIGINS = /*FLOW_ALLOWED_ORIGINS*/[];
  const MAX_QUOTE = 300;
  const REACTIONS = [
    { label: "like", emoji: "👍", text: "Keep this", placeholder: "What works here? (optional)" },
    { label: "change", emoji: "✏️", text: "Change this", placeholder: "What should change?" },
    { label: "question", emoji: "❓", text: "Explain", placeholder: "What is unclear?" },
    { label: "remove", emoji: "🗑", text: "Remove", placeholder: "Why remove it? (optional)" },
  ];
  const TEXT_REQUIRED = { change: true, question: true };

  function post(message) {
    try {
      window.parent.postMessage(Object.assign({ type: "flow:canvas" }, message), "*");
    } catch (_) {
      // not framed by anything that listens
    }
  }

  const api = Object.freeze({
    send(text) { post({ kind: "send", text: String(text) }); },
    choose(option) { post({ kind: "choose", option: String(option) }); },
    set(name, value) { post({ kind: "set", name: String(name), value: String(value) }); },
  });
  try {
    Object.defineProperty(window, "flow", { value: api, writable: false, configurable: false });
  } catch (_) {
    try { window.flow = api; } catch (_) { /* the page took the name */ }
  }

  // ---- anchors ----------------------------------------------------------------------

  const cssEscape = (s) => (window.CSS && CSS.escape ? CSS.escape(s) : String(s).replace(/[^a-zA-Z0-9_-]/g, (c) => "\\" + c));

  function unique(selector) {
    try {
      return document.querySelectorAll(selector).length === 1;
    } catch (_) {
      return false;
    }
  }

  function step(node) {
    let s = node.localName;
    const parent = node.parentElement;
    if (parent) {
      const same = Array.prototype.filter.call(parent.children, (c) => c.localName === node.localName);
      if (same.length > 1) s += ":nth-of-type(" + (same.indexOf(node) + 1) + ")";
    }
    return s;
  }

  // A short selector: [data-flow-id="…"] when the element or an ancestor has one, else
  // #id, else an nth-of-type path of at most five levels.
  function selectorFor(el) {
    const flowEl = el.closest("[data-flow-id]");
    const steps = [];
    let node = el;
    while (node && node.nodeType === 1 && node !== flowEl && steps.length < 5) {
      if (!flowEl && node.id && unique("#" + cssEscape(node.id))) {
        steps.unshift("#" + cssEscape(node.id));
        return steps.join(" > ");
      }
      if (node === document.body || node === document.documentElement) {
        steps.unshift(node.localName);
        return steps.join(" > ");
      }
      steps.unshift(step(node));
      if (!flowEl && unique(steps.join(" > "))) return steps.join(" > ");
      node = node.parentElement;
    }
    if (flowEl) {
      const base = '[data-flow-id="' + cssEscape(flowEl.getAttribute("data-flow-id")) + '"]';
      if (!steps.length) return base;
      return base + (node === flowEl ? " > " : " ") + steps.join(" > ");
    }
    return steps.join(" > ");
  }

  const collapse = (s) => String(s || "").replace(/\s+/g, " ");
  const norm = (s) => collapse(s).trim();

  function flowIdOf(el) {
    const f = el.closest("[data-flow-id]");
    return f ? f.getAttribute("data-flow-id") : null;
  }

  // The id of the nearest <g> inside an <svg> (Mermaid's "flowchart-…" nodes).
  function nodeOf(el) {
    const svg = el.closest("svg");
    if (!svg) return null;
    const g = el.closest("g[id]");
    return g && svg.contains(g) ? g.id : null;
  }

  // A press inside an unfilled SVG shape (a node drawn as a stroked box) lands on the <svg>
  // or a wrapping <g>, not on the node: take the smallest marked node whose box holds it.
  function pick(el, x, y) {
    if (!el.closest("svg")) return el;
    let best = el;
    let area = Infinity;
    el.querySelectorAll("[data-flow-id], g[id]").forEach((c) => {
      const r = c.getBoundingClientRect();
      if (x < r.left || x > r.right || y < r.top || y > r.bottom) return;
      if (r.width * r.height < area) {
        best = c;
        area = r.width * r.height;
      }
    });
    return best;
  }

  function elementText(el) {
    // SVG has no innerText, and its textContent runs the lines of a label together.
    const svgText = () => {
      const parts = [];
      const walk = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
      while (walk.nextNode()) parts.push(walk.currentNode.nodeValue);
      return parts.join(" ");
    };
    const text = el.innerText !== undefined ? el.innerText : svgText();
    return norm(text || el.getAttribute("alt") || el.getAttribute("aria-label") || el.getAttribute("title") || "");
  }

  const BLOCK = "p,li,td,th,h1,h2,h3,h4,h5,h6,blockquote,pre,figcaption,dd,dt,caption,label,summary,button,div,section,article,main,aside,header,footer,body";
  const SHORT_QUOTE = 60;

  // A short quote ("455") can stand in many places: say what is around it. A table cell
  // gets its row, one cell from the next by " | ".
  function contextOf(el) {
    const cell = el.closest("td,th");
    const row = cell && cell.parentElement;
    if (row && row.cells) {
      const cells = Array.prototype.slice.call(row.cells);
      const i = cells.indexOf(cell);
      const text = (c) => norm(c.innerText !== undefined ? c.innerText : c.textContent);
      const before = cells.slice(0, i).map(text).join(" | ");
      const after = cells.slice(i + 1).map(text).join(" | ");
      return { prefix: before ? before.slice(-80) + " | " : "", suffix: after ? " | " + after.slice(0, 80) : "" };
    }
    const block = el.parentElement && el.parentElement.closest(BLOCK);
    if (!block || block === document.body) return { prefix: "", suffix: "" };
    const before = document.createRange();
    before.setStart(block, 0);
    before.setEndBefore(el);
    const after = document.createRange();
    after.setStartAfter(el);
    after.setEnd(block, block.childNodes.length);
    return { prefix: collapse(before.toString()).slice(-40).trimStart(), suffix: collapse(after.toString()).slice(0, 40).trimEnd() };
  }

  function elementAnchor(el) {
    const quote = elementText(el).slice(0, MAX_QUOTE);
    const around = quote.length < SHORT_QUOTE ? contextOf(el) : { prefix: "", suffix: "" };
    return { selector: selectorFor(el), flow_id: flowIdOf(el), quote, prefix: around.prefix, suffix: around.suffix, node: nodeOf(el) };
  }

  function rangeAnchor(range) {
    let el = range.commonAncestorContainer;
    if (el.nodeType !== 1) el = el.parentElement;
    const block = el.closest(BLOCK) || document.body;
    const before = document.createRange();
    before.setStart(block, 0);
    before.setEnd(range.startContainer, range.startOffset);
    const after = document.createRange();
    after.setStart(range.endContainer, range.endOffset);
    after.setEnd(block, block.childNodes.length);
    return {
      selector: selectorFor(el),
      flow_id: flowIdOf(el),
      quote: norm(range.toString()).slice(0, MAX_QUOTE),
      prefix: collapse(before.toString()).slice(-40).trimStart(),
      suffix: collapse(after.toString()).slice(0, 40).trimEnd(),
      node: nodeOf(el),
    };
  }

  function findText(quote) {
    const needle = norm(quote);
    if (!needle) return null;
    const head = needle.slice(0, 80);
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      if (norm(n.data).includes(head) && n.parentElement && !(host && host.contains(n))) return n.parentElement;
    }
    let best = null;
    let bestLength = Infinity;
    const all = document.body.querySelectorAll("*");
    for (let i = 0; i < all.length && i < 5000; i++) {
      const e = all[i];
      if (e === host) continue;
      const text = norm(e.textContent);
      if (text.length < bestLength && text.includes(head)) {
        best = e;
        bestLength = text.length;
      }
    }
    return best;
  }

  function findAnchor(a) {
    if (!a || typeof a !== "object") return null;
    const query = (s) => {
      try {
        return document.querySelector(s);
      } catch (_) {
        return null;
      }
    };
    // flow_id names the nearest marked ancestor, so it comes after the selector (which
    // is rooted at it): it still finds the area when a later version moved things inside.
    if (typeof a.selector === "string" && a.selector) {
      const e = query(a.selector);
      if (e) return e;
    }
    if (typeof a.flow_id === "string" && a.flow_id) {
      const e = query('[data-flow-id="' + cssEscape(a.flow_id) + '"]');
      if (e) return e;
    }
    if (typeof a.quote === "string") return findText(a.quote);
    return null;
  }

  // ---- annotations and links ---------------------------------------------------------

  const ANNOTATION = "[data-flow-annotation]";
  const viewStyle = document.createElement("style");
  viewStyle.textContent =
    'html[data-flow-view="clean"] ' + ANNOTATION + " { display: none !important; } " +
    "@media print { " + ANNOTATION + " { display: none !important; } }";
  (document.head || document.documentElement).appendChild(viewStyle);

  let clean = false;
  const hasAnnotations = () => !!document.querySelector(ANNOTATION);

  function info(revealed) {
    post({ kind: "info", annotations: hasAnnotations(), revealed: !!revealed });
  }

  function setView(value) {
    clean = value === "clean";
    document.documentElement.setAttribute("data-flow-view", clean ? "clean" : "annotated");
  }

  // A page drawn by its own script may add its annotations after load: tell the frame once
  // the first one appears.
  function watchAnnotations() {
    info();
    if (hasAnnotations() || !window.MutationObserver) return;
    const observer = new MutationObserver(() => {
      if (!hasAnnotations()) return;
      observer.disconnect();
      info();
    });
    observer.observe(document.documentElement, { subtree: true, childList: true, attributes: true, attributeFilter: ["data-flow-annotation"] });
    setTimeout(() => observer.disconnect(), 30000);
  }
  if (document.readyState === "complete") watchAnnotations();
  else window.addEventListener("load", watchAnnotations, { once: true });

  // A sandboxed canvas can neither open a tab nor leave its frame. The frame sends
  // `flow:documents`: a link to one of the version's documents then asks the frame to show
  // it in the viewer, and, where `open` is set, a web link to another origin goes to the
  // frame, which opens it in a new tab. Without that message links behave as always.
  let hosted = null;

  function linkOf(target) {
    const a = target instanceof Element ? target.closest("a[href]") : null;
    if (!a) return null;
    try {
      const url = new URL(a.getAttribute("href"), location.href);
      const web = url.protocol === "http:" || url.protocol === "https:";
      return web && url.origin !== location.origin ? url.href : null;
    } catch (_) {
      return null;
    }
  }

  function documentOf(target) {
    const a = target instanceof Element ? target.closest("a[href]") : null;
    if (!a) return null;
    try {
      const url = new URL(a.getAttribute("href"), location.href);
      const base = location.pathname.split("/").slice(0, 4).join("/") + "/";
      if (url.origin !== location.origin || !url.pathname.startsWith(base)) return null;
      const file = decodeURIComponent(url.pathname.slice(base.length));
      return file.startsWith("documents/") ? file : null;
    } catch (_) {
      return null;
    }
  }

  function follow(e) {
    if (!hosted) return false;
    const file = documentOf(e.target);
    if (file && hosted.files.has(file)) {
      post({ kind: "show", file });
      return true;
    }
    const url = hosted.open ? linkOf(e.target) : null;
    if (url) {
      post({ kind: "open", url });
      return true;
    }
    return false;
  }

  window.addEventListener("click", (e) => {
    if (on || e.defaultPrevented || e.button !== 0) return;
    if (follow(e)) e.preventDefault();
  });

  // ---- UI ---------------------------------------------------------------------------

  let host = null;
  let ui = null;

  const STYLE = `
    :host { all: initial; }
    * { box-sizing: border-box; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "Noto Sans", Helvetica, Arial, sans-serif; }
    [hidden] { display: none !important; }
    .outline { position: fixed; pointer-events: none; border: 2px solid #f97316; border-radius: 4px; background: rgba(249, 115, 22, .08); transition: all .06s; }
    .flash { position: fixed; pointer-events: none; border: 3px solid #f97316; border-radius: 6px; animation: flash 1.6s ease-out forwards; }
    @keyframes flash { 0% { opacity: 0; box-shadow: 0 0 0 0 rgba(249,115,22,.6); } 15% { opacity: 1; } 60% { box-shadow: 0 0 0 10px rgba(249,115,22,0); } 100% { opacity: 0; } }
    .sel { position: fixed; padding: 4px 10px; border: 0; border-radius: 999px; background: #1f2328; color: #fff; font-size: 12px; font-weight: 600; cursor: pointer; box-shadow: 0 4px 12px rgba(0,0,0,.2); }
    .box { position: fixed; width: 300px; padding: 12px; border: 1px solid #d0d7de; border-radius: 10px; background: #fff; color: #1f2328;
           font-size: 13px; line-height: 1.45; box-shadow: 0 10px 30px rgba(31,35,40,.18); }
    .quote { margin: 0 0 8px; padding-left: 8px; border-left: 2px solid #d0d7de; color: #59636e; font-size: 12px; max-height: 3.2em; overflow: hidden; }
    .chips { display: flex; flex-wrap: wrap; gap: 4px; margin-bottom: 8px; }
    .chip { padding: 3px 8px; border: 1px solid #d0d7de; border-radius: 999px; background: #fff; color: #1f2328; font-size: 12px; cursor: pointer; }
    .chip[aria-checked="true"] { border-color: #f97316; background: #fff4ec; color: #c2410c; font-weight: 600; }
    textarea { display: block; width: 100%; min-height: 64px; padding: 6px 8px; border: 1px solid #d0d7de; border-radius: 6px; font-size: 13px; color: #1f2328; resize: vertical; }
    textarea:focus, button:focus-visible { outline: none; border-color: #f97316; box-shadow: 0 0 0 3px rgba(249,115,22,.2); }
    .row { display: flex; justify-content: flex-end; gap: 6px; margin-top: 8px; }
    .row button { height: 28px; padding: 0 12px; border-radius: 6px; font-size: 12px; font-weight: 600; cursor: pointer; }
    .cancel { border: 1px solid #d0d7de; background: #fff; color: #1f2328; }
    .add { border: 1px solid #f97316; background: #f97316; color: #fff; }
    .add:disabled { opacity: .5; cursor: not-allowed; }
    /* iOS zooms the whole page in on a focused field whose text is smaller than 16px. */
    @media (pointer: coarse) { textarea { font-size: 16px; } }
  `;

  function ensureUI() {
    if (ui) return ui;
    host = document.createElement("flow-canvas-toolkit");
    host.setAttribute("style", "all: initial; position: fixed; top: 0; left: 0; width: 0; height: 0; z-index: 2147483647;");
    const root = host.attachShadow({ mode: "open" });
    const style = document.createElement("style");
    style.textContent = STYLE;
    const make = (tag, cls, attrs) => {
      const e = document.createElement(tag);
      if (cls) e.className = cls;
      for (const [k, v] of Object.entries(attrs || {})) e.setAttribute(k, v);
      return e;
    };
    const outline = make("div", "outline", { hidden: "" });
    const flash = make("div", "flash", { hidden: "" });
    const sel = make("button", "sel", { type: "button", hidden: "" });
    sel.textContent = "Comment";
    const box = make("div", "box", { role: "dialog", "aria-label": "Comment", hidden: "" });
    const quote = make("p", "quote");
    const chips = make("div", "chips", { role: "radiogroup", "aria-label": "Reaction" });
    const chipButtons = REACTIONS.map((r) => {
      const b = make("button", "chip", { type: "button", role: "radio", "aria-checked": "false", "data-label": r.label });
      b.textContent = r.emoji + " " + r.text;
      chips.append(b);
      return b;
    });
    const textarea = make("textarea", "", { rows: "3", "aria-label": "Comment" });
    const row = make("div", "row");
    const cancel = make("button", "cancel", { type: "button" });
    cancel.textContent = "Cancel";
    const add = make("button", "add", { type: "button" });
    add.textContent = "Add comment";
    row.append(cancel, add);
    box.append(quote, chips, textarea, row);
    root.append(style, outline, flash, sel, box);
    document.documentElement.appendChild(host);

    ui = { outline, flash, sel, box, quote, chipButtons, textarea, cancel, add };
    chipButtons.forEach((b) => b.addEventListener("click", () => setLabel(b.dataset.label)));
    textarea.addEventListener("input", validate);
    cancel.addEventListener("click", closeBox);
    add.addEventListener("click", addComment);
    sel.addEventListener("mousedown", (e) => e.preventDefault());
    sel.addEventListener("click", () => {
      if (!pendingRange) return;
      const rect = pendingRange.getBoundingClientRect();
      openBox(rangeAnchor(pendingRange), rect.left, rect.bottom);
    });
    return ui;
  }

  // ---- comment mode -----------------------------------------------------------------

  let on = false;
  let pending = null;
  let label = "change";
  let pendingRange = null;
  let frame = 0;

  const ours = (e) => host && (e.target === host || (e.composedPath && e.composedPath()[0] && host.contains(e.composedPath()[0])));

  function setLabel(value) {
    label = value;
    const r = REACTIONS.find((x) => x.label === value);
    ui.chipButtons.forEach((b) => b.setAttribute("aria-checked", String(b.dataset.label === value)));
    ui.textarea.placeholder = r.placeholder;
    validate();
  }

  function validate() {
    ui.add.disabled = !!TEXT_REQUIRED[label] && !ui.textarea.value.trim();
  }

  function openBox(anchor, x, y) {
    ensureUI();
    pending = anchor;
    ui.sel.hidden = true;
    ui.outline.hidden = true;
    const text = anchor.quote && anchor.quote.length > 140 ? anchor.quote.slice(0, 140) + "…" : anchor.quote;
    ui.quote.textContent = text ? (/^["'“‘«„]/.test(text) ? text : "“" + text + "”") : anchor.selector;
    ui.textarea.value = "";
    setLabel("change");
    ui.box.hidden = false;
    const w = 300;
    const h = ui.box.offsetHeight || 200;
    ui.box.style.left = Math.max(8, Math.min(x, window.innerWidth - w - 8)) + "px";
    ui.box.style.top = Math.max(8, Math.min(y + 10, window.innerHeight - h - 8)) + "px";
    ui.textarea.focus();
  }

  function closeBox() {
    if (!ui) return;
    ui.box.hidden = true;
    pending = null;
  }

  function addComment() {
    if (!pending) return;
    const text = ui.textarea.value.trim();
    if (TEXT_REQUIRED[label] && !text) {
      ui.textarea.focus();
      return;
    }
    post({ kind: "comment", anchor: pending, label, text });
    const sel = window.getSelection();
    if (sel) sel.removeAllRanges();
    pendingRange = null;
    closeBox();
  }

  function onPointerMove(e) {
    if (!ours(e)) e.stopImmediatePropagation();
    if (!ui.box.hidden) return;
    if (ours(e) || !(e.target instanceof Element)) {
      ui.outline.hidden = true;
      return;
    }
    const target = pick(e.target, e.clientX, e.clientY);
    cancelAnimationFrame(frame);
    frame = requestAnimationFrame(() => {
      const r = target.getBoundingClientRect();
      Object.assign(ui.outline.style, { left: r.left - 2 + "px", top: r.top - 2 + "px", width: r.width + 4 + "px", height: r.height + 4 + "px" });
      ui.outline.hidden = false;
    });
  }

  // While comment mode is on the page's own handlers see no pointer events. Presses are
  // not prevented, so text can still be selected; clicks are.
  function swallow(e) {
    if (ours(e)) return;
    e.stopImmediatePropagation();
  }

  function onMouseUp(e) {
    if (ours(e)) return;
    e.stopImmediatePropagation();
    setTimeout(() => {
      const sel = window.getSelection();
      if (sel && !sel.isCollapsed && sel.rangeCount && norm(sel.toString())) {
        pendingRange = sel.getRangeAt(0).cloneRange();
        const rect = pendingRange.getBoundingClientRect();
        ui.sel.style.left = Math.max(8, Math.min(rect.right - 40, window.innerWidth - 100)) + "px";
        ui.sel.style.top = Math.max(8, Math.min(rect.bottom + 6, window.innerHeight - 36)) + "px";
        ui.sel.hidden = false;
        ui.outline.hidden = true;
      } else {
        pendingRange = null;
        ui.sel.hidden = true;
      }
    }, 0);
  }

  function onClick(e) {
    if (ours(e)) return;
    e.preventDefault();
    e.stopImmediatePropagation();
    if (e.type !== "click" || !(e.target instanceof Element)) return;
    if ((e.metaKey || e.ctrlKey) && follow(e)) return;
    const sel = window.getSelection();
    if (sel && !sel.isCollapsed && norm(sel.toString())) return;
    if (!ui.box.hidden) {
      closeBox();
      return;
    }
    openBox(elementAnchor(pick(e.target, e.clientX, e.clientY)), e.clientX, e.clientY);
  }

  function onKey(e) {
    if (e.key === "Escape" && ui && (!ui.box.hidden || !ui.sel.hidden)) {
      e.preventDefault();
      e.stopImmediatePropagation();
      closeBox();
      ui.sel.hidden = true;
      return;
    }
    if (ours(e)) {
      if (e.type === "keydown" && e.key === "Enter" && (e.metaKey || e.ctrlKey)) {
        e.preventDefault();
        addComment();
      }
      e.stopImmediatePropagation();
    }
  }

  function onScroll() {
    if (ui) ui.outline.hidden = true;
  }

  const LISTENERS = [
    ["pointermove", onPointerMove], ["mousemove", swallow], ["pointerdown", swallow], ["mousedown", swallow], ["pointerup", swallow],
    ["touchstart", swallow], ["touchend", swallow], ["mouseup", onMouseUp], ["click", onClick], ["dblclick", onClick],
    ["auxclick", onClick], ["submit", onClick], ["keydown", onKey], ["keyup", onKey], ["keypress", onKey], ["scroll", onScroll],
  ];

  function setMode(value) {
    if (value === on) return;
    on = value;
    ensureUI();
    for (const [type, fn] of LISTENERS) {
      if (on) window.addEventListener(type, fn, { capture: true, passive: type === "scroll" || type.startsWith("touch") });
      else window.removeEventListener(type, fn, { capture: true });
    }
    if (!on) {
      closeBox();
      ui.outline.hidden = true;
      ui.sel.hidden = true;
      pendingRange = null;
    }
  }

  // A page drawn by its own script (and Flow's document viewer) may not hold the place yet
  // when the frame asks: look again for a few seconds.
  // Flow's document viewer marks its root once the document is laid out.
  const drawing = () => !!document.getElementById("flow-viewer") && !("flowViewerReady" in document.documentElement.dataset);

  function highlight(anchor, tries) {
    const target = drawing() ? null : findAnchor(anchor);
    if (!target) {
      if ((tries || 0) < 20) setTimeout(() => highlight(anchor, (tries || 0) + 1), 250);
      return;
    }
    if (clean && target.closest(ANNOTATION)) {
      setView("annotated");
      info(true);
    }
    ensureUI();
    target.scrollIntoView({ block: "center", behavior: "smooth" });
    setTimeout(() => {
      const r = target.getBoundingClientRect();
      const f = ui.flash;
      f.hidden = true;
      Object.assign(f.style, { left: r.left - 4 + "px", top: r.top - 4 + "px", width: r.width + 8 + "px", height: r.height + 8 + "px" });
      void f.offsetWidth;
      f.hidden = false;
      setTimeout(() => { f.hidden = true; }, 1700);
    }, 450);
  }

  window.addEventListener("message", (e) => {
    if (e.source !== window.parent || e.source === window || !ALLOWED_ORIGINS.includes(e.origin)) return;
    const d = e.data;
    if (!d || typeof d !== "object") return;
    if (d.type === "flow:comment-mode") setMode(!!d.on);
    else if (d.type === "flow:highlight") highlight(d.anchor);
    else if (d.type === "flow:view") setView(d.view);
    else if (d.type === "flow:documents") {
      const files = Array.isArray(d.files) ? d.files.filter((f) => typeof f === "string") : [];
      hosted = { files: new Set(files), open: d.open === true };
    }
  });
})();
