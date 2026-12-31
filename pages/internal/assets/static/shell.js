"use strict";
// The page shell (docs/design/interactive-pages.md §6.5, §6.9): Flow's own code on the
// page's origin. It frames the canvas from its own origin, talks to it only by
// postMessage, and renders everything visitors and the agent write as text or as
// escaped Markdown, never as HTML.
(() => {
  const $ = (id) => document.getElementById(id);
  const canvasOrigin = document.body.dataset.canvasOrigin;
  const appOrigin = document.body.dataset.appOrigin;
  const flowOrigin = document.body.dataset.flowOrigin;

  // A browser already let in opens a link with password straight on the shell, with the
  // password still in `#key=`: take it out, as unlock.js does, before the address is
  // passed on to the canvas.
  if (location.hash.startsWith("#key=")) history.replaceState(null, "", location.pathname + location.search);

  const el = {
    title: $("title"), status: $("status"), version: $("version"), versionOnly: $("version-only"), doc: $("doc"),
    tabCanvas: $("tab-canvas"), tabApp: $("tab-app"), panelCanvas: $("panel-canvas"), panelApp: $("panel-app"),
    tabs: $("tabs"), canvas: $("canvas"), canvasEmpty: $("canvas-empty"), canvasEmptyText: $("canvas-empty-text"), start: $("start"),
    commentToggle: $("comment-toggle"), annotationsToggle: $("annotations-toggle"),
    appFrame: $("app-frame"), appAsleep: $("app-asleep"), appAsleepText: $("app-asleep-text"), wake: $("wake"),
    appReload: $("app-reload"),
    side: $("side"), sheetTitle: $("sheet-title"), sheetClose: $("sheet-close"), scrim: $("scrim"),
    banner: $("banner"), bannerTitle: $("banner-title"), bannerNote: $("banner-note"), bannerText: $("banner-text"),
    bannerEmpty: $("banner-empty"), finishEmpty: $("finish-empty"),
    offer: $("offer"), offerTitle: $("offer-title"), offerShow: $("offer-show"), offerStay: $("offer-stay"),
    discussion: $("discussion"), transcript: $("transcript"), unsent: $("unsent"),
    composer: $("composer"), chatStatus: $("chat-status"), chatName: $("chat-name"), chatText: $("chat-text"), chatSend: $("chat-send"),
    chatError: $("chat-error"), chatAs: $("chat-as"), chatAsName: $("chat-as-name"), chatRename: $("chat-rename"),
    replying: $("replying"), replyingText: $("replying-text"), replyingCancel: $("replying-cancel"),
    tray: $("tray"), trayTitle: $("tray-title"), trayFinish: $("tray-finish"),
    finish: $("finish"), finishBack: $("finish-back"), finishTitle: $("finish-title"), finishNotes: $("finish-notes"),
    reviewNote: $("review-note"), reviewName: $("review-name"), reviewError: $("review-error"), reviewSubmit: $("review-submit"),
    verdictHint: $("verdict-hint"), verdicts: Array.from(document.querySelectorAll("[data-verdict]")),
    dock: $("dock"), dockTitle: $("dock-title"), dockText: $("dock-text"), dockDiscussion: $("dock-discussion"),
    dockFinish: $("dock-finish"), dockSend: $("dock-send"), toast: $("toast"),
    leave: $("leave"), leaveUrl: $("leave-url"), leaveCancel: $("leave-cancel"), leaveOpen: $("leave-open"),
    older: $("older"), olderTitle: $("older-title"), olderText: $("older-text"), olderShow: $("older-show"), olderSubmit: $("older-submit"),
  };

  const LABELS = { question: "Question", change: "Change", like: "Keep", remove: "Remove" };
  const LABEL_ORDER = ["question", "change", "like", "remove"];
  const NEEDS_TEXT = { question: true, change: true };
  const VERDICTS = { looks_good: "Looks good", needs_changes: "Needs changes" };
  const NARROW = window.matchMedia("(max-width: 900px)");
  const TOUCH = window.matchMedia("(hover: none)");
  const STATUS = { starting: "Starting", ready: "Ready", working: "Working", suspended: "Suspended", waking: "Waking up", paused: "Paused" };
  const NAME_KEY = "flow:name";
  const MAX_CHAT_NOTES = 50;
  const MAX_NOTES = 200;

  let state = null;
  let shownVersion = 0;
  let pinned = false;
  let activeTab = "canvas";
  let chatShown = false;
  let commentMode = false;
  let lastN = 0;
  const messages = new Map();
  let notes = [];
  let sent = [];
  let editing = null;
  let changing = null;
  let replyTo = null;
  let finishing = false;
  // A version published while the person has unsent notes: theirs stay on the one they read.
  let offered = 0;
  let appLoaded = false;
  let appGeneration = null;

  // ---- server -----------------------------------------------------------------------

  class ApiError extends Error {
    constructor(status, message) {
      super(message);
      this.status = status;
    }
  }

  async function api(method, path, payload) {
    const headers = { "X-Flow-Page": "1", Accept: "application/json" };
    const init = { method, headers, credentials: "same-origin", cache: "no-store" };
    if (payload !== undefined) {
      headers["Content-Type"] = "application/json";
      init.body = JSON.stringify(payload);
    }
    const res = await fetch(path, init);
    if (res.status === 401) {
      location.reload();
      throw new ApiError(401, "This page is locked again.");
    }
    let data = null;
    const text = await res.text();
    if (text) {
      try {
        data = JSON.parse(text);
      } catch (_) {
        data = null;
      }
    }
    if (!res.ok) {
      const message = data && typeof data.error === "string" ? data.error : "Something went wrong (" + res.status + ").";
      throw new ApiError(res.status, message);
    }
    return data || {};
  }

  // ---- helpers ----------------------------------------------------------------------

  // Markdown from an agent (its chat replies, the note it opened a review with): paragraphs
  // with line breaks, fenced code, nested `-` and `1.` lists, headings, code spans, bold,
  // italics and links. Built as DOM nodes, never as HTML: links only to http(s), no images.
  function renderMarkdown(root, source) {
    root.replaceChildren();
    const lines = String(source).replace(/\r\n?/g, "\n").split("\n");
    let para = null;
    let lists = [];
    let fence = null;
    const endPara = () => { para = null; };
    const endLists = () => { lists = []; };
    for (const line of lines) {
      if (fence) {
        if (/^\s*```/.test(line)) fence = null;
        else fence.textContent += (fence.textContent ? "\n" : "") + line;
        continue;
      }
      if (/^\s*```/.test(line)) {
        endPara();
        endLists();
        const pre = document.createElement("pre");
        fence = document.createElement("code");
        pre.append(fence);
        root.append(pre);
        continue;
      }
      if (!line.trim()) {
        endPara();
        continue;
      }
      const heading = /^\s{0,3}#{1,6}\s+(.*)$/.exec(line);
      if (heading) {
        endPara();
        endLists();
        const h = document.createElement("h4");
        inline(h, heading[1].replace(/\s+#+\s*$/, ""));
        root.append(h);
        continue;
      }
      const item = /^(\s*)([-*+]|\d{1,9}[.)])\s+(.*)$/.exec(line);
      if (item) {
        endPara();
        const indent = item[1].replace(/\t/g, "    ").length;
        const ordered = /\d/.test(item[2]);
        while (lists.length && indent < lists[lists.length - 1].indent) lists.pop();
        let top = lists[lists.length - 1];
        if (!top || indent > top.indent || top.ordered !== ordered) {
          if (top && indent === top.indent) lists.pop();
          const list = document.createElement(ordered ? "ol" : "ul");
          if (ordered && item[2] !== "1." && item[2] !== "1)") list.start = parseInt(item[2], 10);
          const parent = lists.length ? lists[lists.length - 1].last : root;
          parent.append(list);
          top = { indent, ordered, list, last: null };
          lists.push(top);
        }
        const li = document.createElement("li");
        inline(li, item[3]);
        top.list.append(li);
        top.last = li;
        continue;
      }
      if (lists.length && /^\s/.test(line)) {
        const indent = /^\s*/.exec(line)[0].replace(/\t/g, "    ").length;
        while (lists.length > 1 && lists[lists.length - 1].indent >= indent) lists.pop();
        const li = lists[lists.length - 1].last;
        if (!para || para.parentNode !== li) {
          para = document.createElement("p");
          li.append(para);
        } else para.append(" ");
        inline(para, line.trim());
        continue;
      }
      endLists();
      if (!para || para.parentNode !== root) {
        para = document.createElement("p");
        root.append(para);
      } else para.append(document.createElement("br"));
      inline(para, line.trim());
    }
  }

  const INLINE = /(`+)([^`]|[^`][\s\S]*?[^`])\1(?!`)|\[([^\]]+)\]\(\s*<?([^\s)>]+)>?(?:\s+"[^"]*")?\s*\)|\*\*(?=\S)([\s\S]+?)\*\*|__(?=\S)([\s\S]+?)__|\*(?=[^\s*])([^*]+?)\*|\b(https?:\/\/[^\s<]+[^\s<.,:;"')\]])/;

  function inline(parent, text) {
    let rest = text;
    while (rest) {
      const m = INLINE.exec(rest);
      if (!m) {
        parent.append(rest);
        return;
      }
      if (m.index) parent.append(rest.slice(0, m.index));
      if (m[1]) {
        const code = document.createElement("code");
        code.textContent = m[2];
        parent.append(code);
      } else if (m[3] !== undefined) {
        const a = link(m[4]);
        if (a) {
          inline(a, m[3]);
          parent.append(a);
        } else inline(parent, m[3]);
      } else if (m[5] !== undefined || m[6] !== undefined) {
        const b = document.createElement("strong");
        inline(b, m[5] !== undefined ? m[5] : m[6]);
        parent.append(b);
      } else if (m[7] !== undefined) {
        const i = document.createElement("em");
        inline(i, m[7]);
        parent.append(i);
      } else {
        const a = link(m[8]);
        if (a) {
          a.textContent = m[8];
          parent.append(a);
        } else parent.append(m[8]);
      }
      rest = rest.slice(m.index + m[0].length);
    }
  }

  function link(href) {
    if (!/^https?:\/\//i.test(href)) return null;
    let url;
    try {
      url = new URL(href);
    } catch (_) {
      return null;
    }
    if (url.protocol !== "http:" && url.protocol !== "https:") return null;
    const a = document.createElement("a");
    a.href = url.href;
    a.target = "_blank";
    a.rel = "noopener noreferrer";
    return a;
  }


  function str(v, max) {
    return typeof v === "string" ? v.slice(0, max) : "";
  }

  function plural(n, word) {
    return n + " " + word + (n === 1 ? "" : "s");
  }

  let toastTimer = null;
  function toast(text) {
    el.toast.textContent = text;
    el.toast.hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { el.toast.hidden = true; }, 3500);
  }

  function storedName() {
    try {
      return localStorage.getItem(NAME_KEY) || "";
    } catch (_) {
      return "";
    }
  }

  function rememberName(value) {
    try {
      localStorage.setItem(NAME_KEY, value);
    } catch (_) {
      // private mode: the name is not remembered
    }
  }

  function displayName() {
    return (el.chatName.value || el.reviewName.value || storedName()).trim().slice(0, 80) || "Visitor";
  }

  const has = (o, key) => Object.prototype.hasOwnProperty.call(o, key);

  function make(tag, className, text) {
    const e = document.createElement(tag);
    if (className) e.className = className;
    if (text) e.textContent = text;
    return e;
  }

  function badge(text, title) {
    const b = make("span", "badge", text);
    if (title) b.title = title;
    return b;
  }

  function formatTime(at) {
    const d = new Date(at);
    if (Number.isNaN(d.getTime())) return "";
    return d.toLocaleString([], { month: "short", day: "numeric", hour: "2-digit", minute: "2-digit" });
  }

  // ---- state ------------------------------------------------------------------------

  async function refreshState() {
    try {
      applyState(await api("GET", "/_flow/state"));
    } catch (e) {
      if (e.status !== 401) toast("The page's state could not be loaded.");
    }
  }

  let refreshTimer = null;
  function scheduleRefresh() {
    clearTimeout(refreshTimer);
    refreshTimer = setTimeout(refreshState, 1000);
  }

  function applyState(s) {
    const wasChat = state && state.chat;
    state = s;
    loadDrafts();
    document.title = s.title || "Page";
    el.title.textContent = s.title || "Untitled page";
    renderStatus();
    renderVersions();
    // A page need not have a canvas: one without is a chat, or the app its agent serves.
    const canvas = (s.latest_version || 0) > 0;
    el.tabCanvas.hidden = !canvas;
    el.tabApp.hidden = !s.app;
    el.tabs.hidden = !canvas || !s.app;
    if (!s.app && activeTab === "app") showTab("canvas");
    if (s.app && !canvas && activeTab === "canvas") showTab("app");
    if (s.chat) chatShown = true;
    renderSide();
    if (s.chat && !wasChat) loadMessages();
    renderApp();
  }

  function effectiveStatus() {
    return state.state === "paused" ? "paused" : state.status;
  }

  function renderStatus() {
    let st = effectiveStatus();
    let label = STATUS[st] || "";
    if (state.waiting > 0 && st !== "paused") label += (label ? " · " : "") + state.waiting + " waiting";
    if (state.review && st !== "paused") {
      st = sentThis() ? "ready" : "review";
      label = sentThis() ? "Review sent" : "Needs your review";
    }
    el.status.textContent = label;
    el.status.dataset.status = st || "";
    el.status.hidden = !label;
  }

  function versionNumbers() {
    const list = Array.isArray(state.versions) && state.versions.length
      ? state.versions.map((v) => v.number).filter((n) => Number.isInteger(n) && n > 0)
      : Array.from({ length: state.latest_version || 0 }, (_, i) => i + 1);
    return Array.from(new Set(list)).sort((a, b) => b - a);
  }

  function renderVersions() {
    const versions = versionNumbers();
    const latest = state.latest_version || versions[0] || 0;
    el.version.replaceChildren(...versions.map((n) => {
      const o = document.createElement("option");
      o.value = String(n);
      o.textContent = "Version " + n + (n === latest ? " (latest)" : "");
      return o;
    }));
    el.version.hidden = versions.length < 2;
    el.versionOnly.hidden = versions.length !== 1;
    el.versionOnly.textContent = "Version " + latest;
    if (!latest) {
      el.canvas.hidden = true;
      el.canvasEmpty.hidden = false;
      renderEmpty();
      return;
    }
    el.canvas.hidden = false;
    el.canvasEmpty.hidden = true;
    const holding = !pinned && notes.length > 0 && versions.includes(shownVersion) && latest > shownVersion;
    offered = holding ? latest : 0;
    const target = (pinned || holding) && versions.includes(shownVersion) ? shownVersion : latest;
    if (target === latest) pinned = false;
    el.version.value = String(target);
    if (target !== shownVersion) loadCanvas(target);
    else renderDocuments();
  }

  // ---- canvas -----------------------------------------------------------------------

  // The version's files under documents/ (a report in Word, a sheet), which the canvas
  // origin's viewer shows as their readers get them. `shownFile` is null on the page.
  let shownFile = null;
  let pendingHighlight = null;

  function documentsOf(n) {
    const v = Array.isArray(state && state.versions) ? state.versions.find((x) => x.number === n) : null;
    return v && Array.isArray(v.documents) ? v.documents.filter((f) => typeof f === "string" && f.startsWith("documents/")) : [];
  }

  function renderDocuments() {
    const files = documentsOf(shownVersion);
    if (shownFile && !files.includes(shownFile)) shownFile = null;
    const option = (value, text) => {
      const o = document.createElement("option");
      o.value = value;
      o.textContent = text;
      return o;
    };
    el.doc.replaceChildren(option("", "Page"), ...files.map((f) => option(f, f.slice("documents/".length))));
    el.doc.value = shownFile || "";
    el.doc.hidden = files.length === 0;
  }

  let canvasRequest = 0;
  async function loadCanvas(n) {
    const request = ++canvasRequest;
    shownVersion = n;
    renderDocuments();
    try {
      const data = await api("GET", "/_flow/canvas/" + n);
      if (request !== canvasRequest) return;
      if (typeof data.url !== "string" || new URL(data.url).origin !== canvasOrigin) throw new Error("unexpected canvas URL");
      if (shownFile) {
        const base = data.url.slice(0, data.url.lastIndexOf("/") + 1);
        el.canvas.src = base + shownFile.split("/").map(encodeURIComponent).join("/") + "?view=document";
        return;
      }
      // The signed URL expires, so a link to a view of the canvas (`?from=…&to=…`) is a
      // link to the page: its query and fragment go on to the canvas.
      el.canvas.src = data.url + location.search + location.hash;
    } catch (e) {
      if (e.status !== 401) toast("Version " + n + " could not be loaded.");
    }
  }

  function highlight(anchor) {
    showTab("canvas");
    const file = anchor.file && documentsOf(shownVersion).includes(anchor.file) ? anchor.file : null;
    if (file !== shownFile) {
      pendingHighlight = anchor;
      showDocument(file);
      return;
    }
    postToCanvas({ type: "flow:highlight", anchor });
  }

  // Notes the agent left for reviewers (`data-flow-annotation`): shown until the reader
  // hides them to see the page as its readers will. A highlight on one shows them again.
  let cleanView = false;

  function showAnnotationsToggle(present, revealed) {
    if (revealed) cleanView = false;
    el.annotationsToggle.hidden = !present;
    el.annotationsToggle.setAttribute("aria-pressed", String(!cleanView));
  }

  function setCleanView(on) {
    cleanView = on;
    el.annotationsToggle.setAttribute("aria-pressed", String(!on));
    postToCanvas({ type: "flow:view", view: on ? "clean" : "annotated" });
  }

  function showDocument(file) {
    const next = file && documentsOf(shownVersion).includes(file) ? file : null;
    if (next === shownFile) return;
    shownFile = next;
    showTab("canvas");
    loadCanvas(shownVersion);
  }

  function selectVersion(n) {
    if (!state || !versionNumbers().includes(n)) return;
    pinned = n !== state.latest_version;
    offered = 0;
    el.version.value = String(n);
    showTab("canvas");
    if (n !== shownVersion) loadCanvas(n);
    renderSide();
  }

  function postToCanvas(message) {
    if (el.canvas.contentWindow && el.canvas.getAttribute("src")) el.canvas.contentWindow.postMessage(message, canvasOrigin);
  }

  function setCommentMode(on) {
    commentMode = on;
    el.commentToggle.setAttribute("aria-pressed", String(on));
    if (on) showTab("canvas");
    postCommentMode();
  }

  function postCommentMode() {
    postToCanvas({ type: "flow:comment-mode", on: commentMode, review: !!state.review, ask: chatOpen() });
  }

  // What the person noted, and what was asked about this version, marked on the page. The
  // frame runs the page's own code: it gets places and kinds, never what was written.
  function postMarks() {
    const marks = [];
    const mark = (note, text) => {
      const a = note.anchor;
      if (!a || (a.file || null) !== shownFile) return;
      marks.push({ anchor: { selector: a.selector, flow_id: a.flow_id, quote: a.quote }, label: note.label, text });
    };
    for (const item of streamItems()) {
      if (item.kind === "thread" && item.m.canvas_version === shownVersion) {
        notesOf(item.m).filter((n) => n.label === "question").forEach((n) => mark(n, item.answered ? "Answered" : "Question"));
      }
      if (item.kind === "review" && item.r.version === shownVersion) item.r.notes.forEach((n) => mark(n, LABELS[n.label]));
    }
    notes.forEach((n) => mark(n, LABELS[n.label]));
    postToCanvas({ type: "flow:marks", marks });
  }

  function cleanAnchor(a) {
    if (!a || typeof a !== "object") return null;
    const anchor = {
      selector: str(a.selector, 500),
      flow_id: typeof a.flow_id === "string" && a.flow_id ? a.flow_id.slice(0, 200) : null,
      quote: str(a.quote, 300),
      prefix: str(a.prefix, 40),
      suffix: str(a.suffix, 40),
      node: typeof a.node === "string" && a.node ? a.node.slice(0, 200) : null,
    };
    return anchor.selector || anchor.flow_id || anchor.quote ? anchor : null;
  }

  // A quote picked from the page often carries its own quotation marks (a testimonial).
  function quoted(s) {
    return /^["'“‘«„]/.test(s) ? s : "“" + s + "”";
  }

  // What the canvas proposes: a comment on an element or a text range, or a send, choose
  // or set from the agent's own controls. A question goes to the agent at once while chat
  // is on. Anything else waits: for the person to finish the open review, or to send their
  // message, so a round of comments makes one redraw. Without a review the agent's own
  // controls go to the chat at once.
  function fromCanvas(d) {
    let note;
    let chatText;
    switch (d.kind) {
      case "comment": {
        const anchor = cleanAnchor(d.anchor);
        if (!anchor) return;
        // Which document the note is on is the shell's to say, never the frame's.
        if (shownFile) anchor.file = shownFile;
        const label = has(LABELS, d.label) ? d.label : "change";
        const text = str(d.text, 4000).trim();
        if (!text && (label === "change" || label === "question")) return;
        note = { anchor, label, text };
        break;
      }
      case "send": {
        const text = str(d.text, 8000).trim();
        if (!text) return;
        note = { anchor: null, label: "change", text };
        chatText = text;
        break;
      }
      case "choose": {
        const option = str(d.option, 500).trim();
        if (!option) return;
        chatText = "Chose: " + option;
        note = { anchor: null, label: "like", text: chatText };
        break;
      }
      case "set": {
        const name = str(d.name, 200).trim();
        if (!name) return;
        const value = ["string", "number", "boolean"].includes(typeof d.value) ? String(d.value).slice(0, 500) : "";
        chatText = "Set " + name + " = " + value;
        note = { anchor: null, label: "change", text: chatText };
        break;
      }
      default:
        return;
    }
    if (note.anchor && note.label === "question" && chatOpen()) {
      askAgent(note);
    } else if (state.review) {
      addNote(note);
    } else if (!chatOpen()) {
      toast("Chat is off on this page.");
    } else if (d.kind === "comment") {
      addNote(note);
    } else {
      sendMessage(chatText, "canvas").catch((e) => toast(e.message));
    }
  }

  // The canvas's own script can post this without a click, and an address can carry what
  // the visitor typed: only Flow opens at once, any other site after the visitor has seen
  // the whole address. An open dialog keeps its address, so it cannot change under a click.
  function openLink(href) {
    const a = link(href);
    if (!a || el.leave.open) return;
    if (flowOrigin && a.origin === flowOrigin) {
      window.open(a.href, "_blank", "noopener,noreferrer");
      return;
    }
    el.leaveUrl.textContent = a.href;
    el.leaveOpen.href = a.href;
    el.leave.showModal();
  }

  window.addEventListener("message", (event) => {
    if (event.source !== el.canvas.contentWindow || event.origin !== canvasOrigin) return;
    const d = event.data;
    if (!d || typeof d !== "object" || d.type !== "flow:canvas") return;
    if (d.kind === "show") return showDocument(typeof d.file === "string" ? d.file : null);
    if (d.kind === "open") return openLink(typeof d.url === "string" ? d.url : "");
    if (d.kind === "info") return showAnnotationsToggle(d.annotations === true, d.revealed === true);
    fromCanvas(d);
  });

  el.canvas.addEventListener("load", () => {
    el.annotationsToggle.hidden = true;
    if (state) {
      postCommentMode();
      postMarks();
    }
    if (cleanView) postToCanvas({ type: "flow:view", view: "clean" });
    postToCanvas({ type: "flow:documents", files: documentsOf(shownVersion), open: true });
    if (pendingHighlight) {
      postToCanvas({ type: "flow:highlight", anchor: pendingHighlight });
      pendingHighlight = null;
    }
  });

  // ---- tabs and the app -------------------------------------------------------------

  function showTab(name) {
    activeTab = name;
    el.tabCanvas.setAttribute("aria-selected", String(name === "canvas"));
    el.tabApp.setAttribute("aria-selected", String(name === "app"));
    el.panelCanvas.hidden = name !== "canvas";
    el.panelApp.hidden = name !== "app";
    if (name === "app" && commentMode) setCommentMode(false);
    el.appReload.hidden = true;
    renderApp();
  }

  // The frame is loaded once and kept across tab switches, so a server the agent restarts
  // behind it (a new round of a plan review) shows only after a reload: the person's, or
  // the agent's, which moves app_generation on.
  function reloadApp() {
    appLoaded = false;
    renderApp();
  }

  async function renderApp() {
    if (!state || !state.app || activeTab !== "app") return;
    el.appReload.hidden = true;
    const st = effectiveStatus();
    if (st === "suspended" || st === "none" || st === "paused") {
      el.appFrame.hidden = true;
      el.appAsleep.hidden = false;
      el.appAsleepText.textContent = st === "paused" ? "This page is paused." : "The session behind this app is asleep.";
      el.wake.hidden = st === "paused";
      el.wake.disabled = false;
      appLoaded = false;
      return;
    }
    if (st === "starting" || st === "waking" || !state.app_available) {
      el.appFrame.hidden = true;
      el.appAsleep.hidden = false;
      el.appAsleepText.textContent = "The app is starting…";
      el.wake.hidden = true;
      appLoaded = false;
      return;
    }
    el.appAsleep.hidden = true;
    el.appFrame.hidden = false;
    el.appReload.hidden = false;
    if (appLoaded && appGeneration === state.app_generation) return;
    appLoaded = true;
    appGeneration = state.app_generation;
    try {
      const data = await api("GET", "/_flow/app");
      if (typeof data.url !== "string" || new URL(data.url).origin !== appOrigin) throw new Error("unexpected app URL");
      el.appFrame.src = data.url;
    } catch (e) {
      appLoaded = false;
      if (e.status !== 401) toast("The app could not be opened.");
    }
  }

  // What a page without a canvas shows while its agent serves no app.
  function renderEmpty() {
    const st = effectiveStatus();
    let text = "Nothing has been published on this page yet.";
    if (state.chat && st === "paused") text = "This page is paused.";
    else if (state.chat && (st === "none" || st === "suspended")) text = "The page agent is asleep. Start it, or write in the chat.";
    else if (state.chat && (st === "starting" || st === "waking")) text = "The page agent is starting…";
    else if (state.chat) text = "Nothing to show here yet: the page agent answers in the chat.";
    el.canvasEmptyText.textContent = text;
    el.start.hidden = !(state.chat && (st === "none" || st === "suspended"));
    el.start.disabled = false;
  }

  async function start() {
    el.start.disabled = true;
    el.canvasEmptyText.textContent = "Starting the page agent…";
    try {
      await api("POST", "/_flow/wake", {});
      scheduleRefresh();
    } catch (e) {
      el.start.disabled = false;
      toast(e.message);
    }
  }

  async function wake() {
    el.wake.disabled = true;
    el.appAsleepText.textContent = "Waking up…";
    try {
      await api("POST", "/_flow/wake", {});
      scheduleRefresh();
    } catch (e) {
      el.wake.disabled = false;
      toast(e.message);
    }
  }

  // ---- notes ------------------------------------------------------------------------

  // Notes the person collected on the page and has not sent: an open review takes them all
  // when they finish it; without one they are comments for the agent. One draft for both,
  // so a review that opens or closes meanwhile loses nothing.
  function notesKey() {
    return "flow:notes:" + state.public_id;
  }

  // Reviews this browser sent. Only the person who wrote one sees it here: the team gets it
  // in Flow, and no visitor sees another's.
  function sentKey() {
    return "flow:sent:" + state.public_id;
  }

  function readList(key) {
    try {
      const saved = JSON.parse(localStorage.getItem(key) || "[]");
      return Array.isArray(saved) ? saved : [];
    } catch (_) {
      return [];
    }
  }

  function writeList(key, list) {
    try {
      if (list.length) localStorage.setItem(key, JSON.stringify(list));
      else localStorage.removeItem(key);
    } catch (_) {
      // not remembered
    }
  }

  const readNotes = (list) => (Array.isArray(list) ? list : [])
    .filter((n) => n && has(LABELS, n.label) && typeof n.text === "string")
    .map((n) => {
      const anchor = cleanAnchor(n.anchor);
      const file = n.anchor && typeof n.anchor.file === "string" ? n.anchor.file : "";
      if (anchor && file.startsWith("documents/")) anchor.file = file;
      return { anchor, label: n.label, text: n.text };
    });

  let draftsLoaded = false;
  function loadDrafts() {
    if (draftsLoaded) return;
    draftsLoaded = true;
    notes = readNotes(readList(notesKey()));
    sent = readList(sentKey()).filter((r) => r && typeof r.at === "string")
      .map((r) => ({ review: r.review, version: r.version, at: r.at, name: str(r.name, 80), verdict: r.verdict, note: str(r.note, 8000), notes: readNotes(r.notes) }));
  }

  function addNote(note) {
    const max = state.review ? MAX_NOTES : MAX_CHAT_NOTES;
    if (notes.length >= max) {
      toast(state.review ? "A review holds at most " + max + " notes." : "Send these " + max + " comments before adding more.");
      return;
    }
    notes.push(note);
    notesChanged();
    toast(state.review ? "Added to your review." : "Comment added. It goes with your next message.");
  }

  function removeNote(note) {
    notes = notes.filter((n) => n !== note);
    notesChanged();
  }

  function notesChanged() {
    writeList(notesKey(), notes);
    renderSide();
  }

  function placeOf(anchor) {
    if (!anchor) return "";
    const place = anchor.quote ? quoted(anchor.quote) : anchor.flow_id || anchor.selector || "";
    return anchor.file ? anchor.file.slice("documents/".length) + ": " + place : place;
  }

  function noteLine(note, action) {
    const row = make("div", "note");
    const kind = make("span", "kind", LABELS[note.label]);
    kind.dataset.kind = note.label;
    const main = make("div", "note-main");
    if (note.anchor) main.append(placeButton(note.anchor));
    if (note.text) main.append(make("p", "note-text", note.text));
    row.append(kind, main);
    if (action) row.append(action);
    return row;
  }

  function placeButton(anchor) {
    const button = make("button", "place", placeOf(anchor));
    button.type = "button";
    button.title = "Show it on the page";
    button.addEventListener("click", () => {
      closeSheet();
      highlight(anchor);
    });
    return button;
  }

  function textButton(text, onClick, label) {
    const button = make("button", "text-btn", text);
    button.type = "button";
    if (label) button.setAttribute("aria-label", label);
    button.addEventListener("click", onClick);
    return button;
  }

  function editor(note, index) {
    const box = make("div", "note-edit");
    const kind = make("select", "select");
    kind.setAttribute("aria-label", "Kind of note " + (index + 1));
    LABEL_ORDER.forEach((label) => {
      const o = make("option", "", LABELS[label]);
      o.value = label;
      kind.append(o);
    });
    kind.value = note.label;
    const text = make("textarea");
    text.rows = 2;
    text.value = note.text;
    text.setAttribute("aria-label", "Note " + (index + 1));
    const save = () => {
      note.label = kind.value;
      note.text = text.value;
      writeList(notesKey(), notes);
    };
    kind.addEventListener("change", save);
    text.addEventListener("input", save);
    const row = make("div", "links");
    row.append(textButton("Done", () => {
      editing = null;
      renderSide();
    }), textButton("Remove", () => {
      editing = null;
      removeNote(note);
    }, "Remove note " + (index + 1)));
    box.append(...(note.anchor ? [placeButton(note.anchor)] : []), kind, text, row);
    return box;
  }

  function incomplete() {
    return notes.find((n) => NEEDS_TEXT[n.label] && !n.text.trim());
  }

  // ---- side panel -------------------------------------------------------------------

  function chatOpen() {
    return !!(state && state.chat) && state.state !== "paused";
  }

  // An interactive session's review closes on the first verdict, a visitor's included; on
  // an automatic step's, a visitor's verdict waits for a member, since it moves a task.
  function closesOnVerdict(review) {
    return review.mode === "interactive";
  }

  const sentThis = () => !!state.review && sent.some((r) => r.review === state.review.id);
  const lastSent = () => sent[sent.length - 1];

  let askedFor = null;

  function renderSide() {
    const review = state.review;
    const hasCanvas = state.latest_version > 0;
    el.side.hidden = !review && !chatShown && !notes.length && !sent.length;
    el.dock.hidden = el.side.hidden;
    document.body.dataset.layout = !hasCanvas && !state.app && !el.side.hidden ? "chat" : "page";

    const canComment = hasCanvas && (!!review || chatOpen());
    el.commentToggle.hidden = !canComment;
    if (!canComment && commentMode) setCommentMode(false);
    // Reviewing is commenting, so a review starts with the mode on.
    if (review && canComment && askedFor !== review.id && !sentThis()) setCommentMode(true);
    askedFor = review ? review.id : null;
    postCommentMode();

    if (finishing && !review) finishing = false;
    el.finish.hidden = !finishing;
    el.discussion.hidden = finishing;
    el.sheetTitle.textContent = finishing ? "Your review" + (notes.length ? " · " + plural(notes.length, "note") : "") : "Discussion";
    renderBanner();
    renderOffer();
    renderStream();
    renderComposer();
    renderTray();
    if (finishing) renderFinish();
    renderDock();
    postMarks();
  }

  function renderBanner() {
    const review = state.review;
    let title = "";
    let text = "";
    let tone = "done";
    if (review && !sentThis()) {
      title = "You are asked for a review";
      tone = "ask";
    } else if (review) {
      title = "Thank you, your review is with the team";
      text = "They decide what happens next. You can still " + (chatOpen() ? "ask questions, or " : "") + "send another review.";
    } else if (lastSent() && lastSent().version >= (state.latest_version || 0)) {
      title = "Thank you for your review";
      text = "The review is closed. A new version shows here when it is ready.";
    }
    el.banner.hidden = !title || finishing;
    el.banner.dataset.tone = tone;
    el.bannerTitle.textContent = title;
    el.bannerText.textContent = text;
    el.bannerText.hidden = !text;
    if (tone === "ask") renderMarkdown(el.bannerNote, review.note || "");
    else el.bannerNote.replaceChildren();
    el.bannerEmpty.hidden = tone !== "ask" || notes.length > 0;
  }

  function renderOffer() {
    el.offer.hidden = !offered;
    if (!offered) return;
    el.offerTitle.textContent = "Version " + offered + " is ready";
    el.offerShow.textContent = "Show version " + offered;
    el.offerStay.textContent = "Stay on " + shownVersion;
  }

  function renderTray() {
    const n = notes.length;
    el.tray.hidden = !n || !state.review;
    el.trayTitle.textContent = "Your review · " + plural(n, "note");
    el.unsent.hidden = !n || !!state.review;
    if (el.unsent.hidden) return;
    const list = make("ul");
    notes.forEach((note, index) => {
      const li = make("li");
      if (editing === note) li.append(editor(note, index));
      else {
        li.append(noteLine(note));
        const row = make("div", "links");
        if (chatOpen()) row.append(textButton("Send now", (event) => sendAlone(note, event.currentTarget), "Send this comment now"));
        row.append(textButton("Edit", () => {
          editing = note;
          renderSide();
        }, "Edit this comment"), textButton("Remove", () => removeNote(note), "Remove this comment"));
        li.append(row);
      }
      list.append(li);
    });
    el.unsent.replaceChildren(make("h3", "", plural(n, "comment") + " not sent yet"), list);
  }

  // ---- the stream -------------------------------------------------------------------

  function streamItems() {
    const list = Array.from(messages.values()).sort((a, b) => a.n - b.n);
    const roots = new Map(list.filter((m) => notesOf(m).length).map((m) => [m.n, { kind: "thread", key: "m" + m.n, at: m.at, m, replies: [] }]));
    const items = [];
    for (const m of list) {
      const thread = roots.get(m.n) || roots.get(m.reply_to);
      if (thread && thread.m !== m) thread.replies.push(m);
      else items.push(thread || { kind: "message", key: "m" + m.n, at: m.at, m });
    }
    for (const t of roots.values()) t.answered = answered(t, list);
    sent.forEach((r, i) => items.push({ kind: "review", key: "r" + i + r.at, at: r.at, r }));
    const time = (x) => Date.parse(x.at) || 0;
    return items.map((x, i) => [x, i]).sort((a, b) => time(a[0]) - time(b[0]) || a[1] - b[1]).map((x) => x[0]);
  }

  const notesOf = (m) => (Array.isArray(m.notes) ? m.notes.filter((n) => n && has(LABELS, n.label)) : []);

  // An agent that answers everything at once names no message: its reply counts for all
  // that came before it.
  function answered(thread, list) {
    if (thread.replies.some((m) => m.role === "agent")) return true;
    return list.some((m) => m.role === "agent" && !m.reply_to && m.n > thread.m.n);
  }

  function pendingLine() {
    const st = effectiveStatus();
    if (st === "working") return "The agent is working on an answer." + (state.review ? " You can go on reviewing." : "");
    if (st === "starting" || st === "waking" || st === "none") return "The agent is starting. It answers here.";
    return "Waiting for the agent's answer.";
  }

  const rendered = new Map();

  function renderStream() {
    const box = el.transcript;
    const atBottom = box.scrollHeight - box.scrollTop - box.clientHeight < 60;
    const items = streamItems();
    const nodes = [];
    let newest = null;
    const keys = new Set();
    for (const item of items) {
      keys.add(item.key);
      const live = item.kind === "thread" && !item.answered ? pendingLine() : "";
      const signature = JSON.stringify([item, live, changing && item.m && changing.n === item.m.n, !!state.review, chatOpen()]);
      let known = rendered.get(item.key);
      if (!known || known.signature !== signature) {
        known = { signature, node: renderItem(item, live) };
        rendered.set(item.key, known);
        newest = known.node;
      }
      nodes.push(known.node);
    }
    for (const key of rendered.keys()) if (!keys.has(key)) rendered.delete(key);
    if (!nodes.length) nodes.push(intro());
    if (nodes.length !== box.children.length || nodes.some((n, i) => box.children[i] !== n)) box.replaceChildren(...nodes);
    if (!newest || changing) return;
    if (newest === nodes[nodes.length - 1] || !atBottom) {
      if (atBottom) box.scrollTop = box.scrollHeight;
    } else newest.scrollIntoView({ block: "nearest" });
  }

  function intro() {
    const card = make("div", "entry");
    if (state.review && state.latest_version > 0 && !notes.length) {
      card.append(make("p", "strong", (TOUCH.matches ? "Tap" : "Click") + " any place on the page to comment"),
        make("p", "", chatOpen() ? "A question goes to the agent at once. Everything else waits until you finish the review." : "Your notes wait here until you finish the review."));
      return card;
    }
    return make("p", "muted small", chatShown ? "Questions and answers appear here. Everyone who can open the page sees them." : "Reviews you send appear here.");
  }

  function renderItem(item, live) {
    if (item.kind === "review") return renderReview(item.r);
    if (item.kind === "message") return renderMessage(item.m);
    const m = item.m;
    const card = make("article", "entry");
    card.dataset.n = String(m.n);
    card.append(messageHead(m));
    if (typeof m.text === "string" && m.text.trim()) card.append(make("p", "note-text", m.text));
    const own = notesOf(m);
    for (const note of own) {
      if (own.length === 1 && note.label === "question") {
        if (note.anchor) card.append(placeButton(note.anchor));
        card.append(make("p", "note-text", note.text));
      } else card.append(noteLine(note));
    }
    for (const reply of item.replies) card.append(renderMessage(reply));
    if (live) card.append(make("p", "live small", live));
    const question = own.find((n) => n.label === "question");
    if (changing && changing.n === m.n) card.append(changeForm(question));
    else if (item.answered) {
      const row = make("div", "links");
      if (chatOpen()) row.append(textButton("Reply", () => setReply({ n: m.n, place: placeOf((question || own[0]).anchor) })));
      if (question && (state.review || chatOpen())) row.append(textButton("Make it a change", () => {
        changing = { n: m.n, text: "" };
        renderStream();
        const field = document.querySelector(".change-form textarea");
        if (field) field.focus();
      }));
      if (row.children.length) card.append(row);
    }
    return card;
  }

  // Turns a question the person asked, now that they know the answer, into a note.
  function changeForm(question) {
    const box = make("div", "change-form");
    const text = make("textarea");
    text.rows = 2;
    text.placeholder = "What should change?";
    text.setAttribute("aria-label", "What should change?");
    text.value = changing.text;
    const add = make("button", "btn", state.review ? "Add to review" : "Add comment");
    add.type = "button";
    add.disabled = !changing.text.trim();
    text.addEventListener("input", () => {
      changing.text = text.value;
      add.disabled = !text.value.trim();
    });
    add.addEventListener("click", () => {
      const note = { anchor: cleanAnchor(question.anchor), label: "change", text: changing.text.trim() };
      if (note.anchor && question.anchor.file) note.anchor.file = question.anchor.file;
      changing = null;
      addNote(note);
    });
    const row = make("div", "links");
    row.append(add, textButton("Cancel", () => {
      changing = null;
      renderStream();
    }));
    box.append(text, row);
    return box;
  }

  function renderReview(r) {
    const card = make("article", "entry");
    const head = make("header", "msg-meta");
    head.append(make("span", "msg-author", (r.name || "Visitor") + " (you)"));
    const verdict = VERDICTS[r.verdict];
    if (verdict) {
      const chip = make("span", "kind", verdict);
      chip.dataset.kind = r.verdict;
      head.append(chip);
    }
    card.append(head, make("p", "muted small", "Your review" + (r.version ? " of version " + r.version : "") + (formatTime(r.at) ? " · " + formatTime(r.at) : "")));
    if (r.note) card.append(make("p", "note-text", r.note));
    r.notes.forEach((note) => card.append(noteLine(note)));
    return card;
  }

  function messageHead(m) {
    const role = roleOf(m);
    const meta = make("header", "msg-meta");
    meta.append(make("span", "msg-author", role === "agent" ? "Page agent" : str(m.author, 120) || "Visitor"));
    if (role === "visitor") meta.append(badge("unverified", "The name was typed by the visitor"));
    if (m.via === "canvas") meta.append(badge("via canvas"));
    const at = typeof m.at === "string" ? formatTime(m.at) : "";
    if (at) {
      const t = make("time", "", at);
      t.dateTime = m.at;
      meta.append(t);
    }
    return meta;
  }

  const roleOf = (m) => (["visitor", "member", "agent"].includes(m.role) ? m.role : "visitor");

  function renderMessage(m) {
    const role = roleOf(m);
    const item = make("article", "msg msg-" + role);
    item.dataset.n = String(m.n);
    const body = make("div", "msg-body");
    if (role === "visitor") {
      body.classList.add("plain");
      body.textContent = str(m.body, 100000);
    } else renderMarkdown(body, str(m.body, 100000));
    item.append(messageHead(m), body);
    if (Number.isInteger(m.canvas_version) && m.canvas_version > 0 && role === "agent") {
      item.append(textButton("Show version " + m.canvas_version, () => {
        closeSheet();
        selectVersion(m.canvas_version);
      }));
    }
    return item;
  }

  function takeMessage(m) {
    if (!m || !Number.isInteger(m.n) || typeof m.body !== "string" || messages.has(m.n)) return;
    messages.set(m.n, m);
    lastN = Math.max(lastN, m.n);
  }

  let loading = null;
  let loadAgain = false;
  function loadMessages() {
    if (loading) {
      loadAgain = true;
      return loading;
    }
    loading = (async () => {
      try {
        do {
          loadAgain = false;
          const data = await api("GET", "/_flow/messages?after=" + lastN);
          (Array.isArray(data.messages) ? data.messages : []).forEach(takeMessage);
          if (state) renderSide();
        } while (loadAgain);
      } catch (_) {
        // the next event or poll tries again
      } finally {
        loading = null;
      }
    })();
    return loading;
  }

  // ---- the composer -----------------------------------------------------------------

  function agentLine() {
    const st = effectiveStatus();
    if (state.state === "paused") return "This page is paused.";
    if (!state.chat) return "Chat is off on this page.";
    if (st === "working") return "The agent is working…" + (state.waiting > 0 ? " " + plural(state.waiting, "message") + " waiting." : "");
    if (st === "starting") return "The agent is starting…";
    if (st === "waking") return "The agent is waking up…";
    if (st === "suspended") return "Agent asleep. Your message wakes it.";
    if (st === "none") return "Your first message starts the agent.";
    if (state.waiting > 0) return "The agent is about to read your message…";
    return "Agent ready." + (state.latest_version > 0 ? " A change you ask for here is made right away." : "");
  }

  let naming = false;
  let sending = false;

  function renderComposer() {
    el.composer.hidden = !chatShown;
    el.chatStatus.textContent = agentLine();
    const off = !chatOpen();
    [el.chatText, el.chatName, el.chatSend].forEach((e) => { e.disabled = off || (e === el.chatSend && sending); });
    const name = storedName();
    el.chatName.hidden = !naming && !!name;
    el.chatAs.hidden = !el.chatName.hidden || off;
    el.chatAsName.textContent = name;
    el.replying.hidden = !replyTo;
    if (replyTo) el.replyingText.textContent = "Replying" + (replyTo.place ? " about " + replyTo.place : "");
    const n = state.review ? 0 : notes.length;
    el.chatSend.textContent = n ? "Send (" + plural(n, "comment") + ")" : "Send";
  }

  function setReply(target) {
    replyTo = target;
    renderComposer();
    if (target) el.chatText.focus();
  }

  async function sendMessage(text, via, withNotes, under) {
    const body = { name: displayName(), text, via };
    if (withNotes && withNotes.length) body.notes = withNotes;
    if (under) body.reply_to = under;
    if (shownVersion > 0) body.canvas_version = shownVersion;
    const data = await api("POST", "/_flow/messages", body);
    loadMessages();
    return data;
  }

  function chatError(text) {
    el.chatError.textContent = text;
    el.chatError.hidden = !text;
  }

  async function sendFromComposer() {
    if (sending) return;
    const text = el.chatText.value.trim();
    // A review's notes wait for the review: only comments go with a message.
    const going = state.review ? [] : notes.slice();
    chatError("");
    if (!text && !going.length) {
      el.chatText.focus();
      return;
    }
    if (going.length && incomplete()) {
      chatError("Say what to change or ask in each comment first.");
      return;
    }
    sending = true;
    renderComposer();
    try {
      await sendMessage(text, "page", going, replyTo && replyTo.n);
      el.chatText.value = "";
      replyTo = null;
      naming = false;
      notes = notes.filter((n) => !going.includes(n));
      writeList(notesKey(), notes);
    } catch (e) {
      chatError(e.message);
    } finally {
      sending = false;
      renderSide();
      if (!el.discussion.hidden && !TOUCH.matches) el.chatText.focus();
    }
  }

  async function sendAlone(note, button) {
    chatError("");
    button.disabled = true;
    try {
      await sendMessage("", "page", [note]);
      removeNote(note);
    } catch (e) {
      button.disabled = false;
      chatError(e.message);
    }
  }

  async function askAgent(note) {
    try {
      await sendMessage("", "page", [note]);
      toast("Your question went to the agent. The answer comes in Discussion.");
    } catch (e) {
      addNote(note);
      toast(e.message + " Your question stays with your notes.");
    }
  }

  // ---- finishing a review -----------------------------------------------------------

  let verdict = "none";
  let submitting = false;

  function openFinish() {
    finishing = true;
    el.reviewError.hidden = true;
    editing = null;
    openSheet("finish");
    renderSide();
    el.finishTitle.focus();
  }

  function closeFinish() {
    finishing = false;
    editing = null;
    renderSide();
  }

  function renderFinish() {
    const n = notes.length;
    el.finishTitle.textContent = "Your review" + (n ? " · " + plural(n, "note") : "");
    // While a note is being edited its own field holds the text: leave the list alone.
    const focused = el.finishNotes.contains(document.activeElement) && document.activeElement.matches("textarea, select");
    if (!focused || !editing) {
      el.finishNotes.replaceChildren(...notes.map((note, index) => (editing === note
        ? editor(note, index)
        : noteLine(note, textButton("Edit", () => {
          editing = note;
          renderSide();
          const field = el.finishNotes.querySelector(".note-edit textarea");
          if (field) field.focus();
        }, "Edit note " + (index + 1))))));
    }
    el.verdicts.forEach((b) => b.setAttribute("aria-pressed", String(b.dataset.verdict === verdict)));
    el.verdictHint.textContent = closesOnVerdict(state.review)
      ? "Your verdict closes the review. The agent gets your notes with it."
      : "Your verdict goes to the team. One of them accepts it.";
    el.reviewSubmit.disabled = submitting;
  }

  function reviewError(text) {
    el.reviewError.textContent = text;
    el.reviewError.hidden = !text;
  }

  function askOlder(latest) {
    el.olderTitle.textContent = "Version " + latest + " is out";
    el.olderText.textContent = "Your verdict is about version " + shownVersion + ", the one you have open. It closes the review without a look at version " + latest + ".";
    el.olderShow.textContent = "Show version " + latest;
    el.olderSubmit.textContent = "Submit for version " + shownVersion;
    el.older.showModal();
  }

  async function submitReview(confirmed) {
    if (!state || !state.review || submitting) return;
    const note = el.reviewNote.value.trim();
    const going = notes.slice();
    reviewError("");
    if (verdict === "none" && !note && !going.length) return reviewError("Choose a verdict or add a note first.");
    if (incomplete()) return reviewError("Say what to change or ask in each note first.");
    const closes = closesOnVerdict(state.review) && verdict !== "none";
    if (closes && !confirmed && shownVersion > 0 && state.latest_version > shownVersion) return askOlder(state.latest_version);
    submitting = true;
    renderFinish();
    try {
      const body = { review_id: state.review.id, name: displayName(), verdict, note, notes: going };
      if (shownVersion > 0) body.page_version = shownVersion;
      if (confirmed) body.confirm_older_version = true;
      await api("POST", "/_flow/reviews", body);
      sent = sent.concat({ review: body.review_id, version: shownVersion, at: new Date().toISOString(), name: body.name, verdict, note, notes: going }).slice(-10);
      writeList(sentKey(), sent);
      notes = notes.filter((n) => !going.includes(n));
      writeList(notesKey(), notes);
      el.reviewNote.value = "";
      verdict = "none";
      finishing = false;
      if (closes) state.review = null;
      closeSheet();
      toast("Thank you, your review was sent.");
      scheduleRefresh();
    } catch (e) {
      reviewError(e.message);
      if (e.status === 409 || e.status === 412) scheduleRefresh();
    } finally {
      submitting = false;
      renderStatus();
      renderSide();
    }
  }

  // ---- the phone's bar and sheets ---------------------------------------------------

  // On a narrow screen the page has it all, a bar under it says what waits, and the side
  // panel opens over the page as a sheet.
  let opener = null;

  function openSheet(name) {
    if (!NARROW.matches || document.body.dataset.layout === "chat") return;
    opener = document.activeElement;
    document.body.dataset.sheet = name;
    el.sheetClose.focus();
    el.transcript.scrollTop = el.transcript.scrollHeight;
  }

  function closeSheet() {
    if (!document.body.dataset.sheet) return;
    delete document.body.dataset.sheet;
    if (finishing) closeFinish();
    if (opener && opener.isConnected) opener.focus();
    opener = null;
  }

  function renderDock() {
    const review = state.review;
    const n = notes.length;
    let title = agentLine();
    let text = "";
    if (review && !sentThis()) {
      title = "Review requested";
      text = n ? plural(n, "note") : review.note || "";
    } else if (review) {
      title = "Review sent";
      text = n ? plural(n, "note") + " more" : "";
    } else if (n) {
      title = plural(n, "comment") + " not sent yet";
    }
    el.dockTitle.textContent = title;
    el.dockText.textContent = text.split("\n")[0].replace(/[*_`#]/g, "");
    const count = streamItems().length;
    el.dockDiscussion.textContent = "Discussion" + (count ? " · " + count : "");
    el.dockFinish.hidden = !(review && (n || !sentThis()));
    el.dockSend.hidden = !!review || !n || !chatOpen();
  }

  // ---- events -----------------------------------------------------------------------

  // The stream is read with fetch rather than EventSource, which cannot send the
  // X-Flow-Page header every API call carries.
  let pollTimer = null;
  let polls = 0;
  let backoff = 2000;

  function startPolling() {
    if (pollTimer) return;
    pollTimer = setInterval(() => {
      if (state && (state.chat || chatShown)) loadMessages();
      if (++polls % 3 === 0) refreshState();
    }, 10000);
  }

  function stopPolling() {
    clearInterval(pollTimer);
    pollTimer = null;
  }

  async function openStream() {
    try {
      const res = await fetch("/_flow/events", {
        headers: { "X-Flow-Page": "1", Accept: "text/event-stream" },
        credentials: "same-origin",
        cache: "no-store",
      });
      if (res.status === 401) {
        location.reload();
        return;
      }
      if (!res.ok || !res.body) throw new Error("no stream");
      stopPolling();
      backoff = 2000;
      if (chatShown) loadMessages();
      scheduleRefresh();
      const reader = res.body.getReader();
      const decoder = new TextDecoder();
      let buffer = "";
      for (;;) {
        const { value, done } = await reader.read();
        if (done) break;
        buffer += decoder.decode(value, { stream: true });
        let i;
        while ((i = buffer.indexOf("\n\n")) >= 0) {
          handleBlock(buffer.slice(0, i));
          buffer = buffer.slice(i + 2);
        }
      }
    } catch (_) {
      // reconnect below; polling covers the gap
    }
    startPolling();
    setTimeout(openStream, backoff);
    backoff = Math.min(backoff * 2, 60000);
  }

  function handleBlock(block) {
    let type = "message";
    const data = [];
    for (const line of block.split("\n")) {
      if (!line || line.startsWith(":")) continue;
      const colon = line.indexOf(":");
      const field = colon < 0 ? line : line.slice(0, colon);
      let value = colon < 0 ? "" : line.slice(colon + 1);
      if (value.startsWith(" ")) value = value.slice(1);
      if (field === "event") type = value;
      else if (field === "data") data.push(value);
    }
    if (!data.length) return;
    let payload;
    try {
      payload = JSON.parse(data.join("\n"));
    } catch (_) {
      return;
    }
    if (payload && typeof payload === "object") onEvent(type, payload);
  }

  function onEvent(type, p) {
    if (type === "message") {
      const m = p.message && typeof p.message === "object" ? p.message : p;
      if (Number.isInteger(m.n) && typeof m.body === "string" && m.n === lastN + 1) takeMessage(m);
      else loadMessages();
    }
    if (!state || !["message", "version", "status", "review", "state"].includes(type)) return;
    if (typeof p.status === "string") state.status = p.status;
    if (Number.isInteger(p.waiting)) state.waiting = p.waiting;
    if (type === "message") {
      renderStatus();
      renderSide();
      return;
    }
    if (type === "version") {
      const n = Number.isInteger(p.latest_version) ? p.latest_version : Number.isInteger(p.version) ? p.version : Number.isInteger(p.number) ? p.number : 0;
      if (n > (state.latest_version || 0)) {
        state.latest_version = n;
        if (Array.isArray(state.versions) && !state.versions.some((v) => v.number === n)) state.versions.push({ number: n });
      }
    }
    applyState(state);
    scheduleRefresh();
  }

  // ---- wiring -----------------------------------------------------------------------

  function syncName(source) {
    const value = source.value;
    if (source !== el.chatName) el.chatName.value = value;
    if (source !== el.reviewName) el.reviewName.value = value;
    rememberName(value.trim());
  }

  // Focus goes into the frame, so the page's own keyboard shortcuts work at once.
  el.tabCanvas.addEventListener("click", () => {
    showTab("canvas");
    el.canvas.focus();
  });
  el.tabApp.addEventListener("click", () => {
    showTab("app");
    if (!el.appFrame.hidden) el.appFrame.focus();
  });
  el.appFrame.addEventListener("load", () => {
    if (activeTab === "app") el.appFrame.focus();
  });
  el.appReload.addEventListener("click", reloadApp);
  el.start.addEventListener("click", start);
  el.version.addEventListener("change", () => selectVersion(Number(el.version.value)));
  el.doc.addEventListener("change", () => showDocument(el.doc.value || null));
  el.annotationsToggle.addEventListener("click", () => setCleanView(!cleanView));
  el.commentToggle.addEventListener("click", () => setCommentMode(!commentMode));
  el.wake.addEventListener("click", wake);
  el.chatSend.addEventListener("click", sendFromComposer);
  el.chatText.addEventListener("keydown", (event) => {
    if (event.key === "Enter" && !event.shiftKey && !event.isComposing) {
      event.preventDefault();
      sendFromComposer();
    }
  });
  el.chatName.addEventListener("input", () => {
    naming = true;
    syncName(el.chatName);
  });
  el.reviewName.addEventListener("input", () => syncName(el.reviewName));
  el.chatRename.addEventListener("click", () => {
    naming = true;
    renderComposer();
    el.chatName.focus();
  });
  el.replyingCancel.addEventListener("click", () => setReply(null));
  el.finishEmpty.addEventListener("click", openFinish);
  el.trayFinish.addEventListener("click", openFinish);
  el.finishBack.addEventListener("click", () => (document.body.dataset.sheet ? closeSheet() : closeFinish()));
  el.verdicts.forEach((b) => b.addEventListener("click", () => {
    verdict = verdict === b.dataset.verdict ? "none" : b.dataset.verdict;
    renderFinish();
  }));
  el.reviewSubmit.addEventListener("click", () => submitReview(false));
  el.olderSubmit.addEventListener("click", () => {
    el.older.close();
    submitReview(true);
  });
  el.olderShow.addEventListener("click", () => {
    el.older.close();
    closeSheet();
    selectVersion(state.latest_version);
  });
  el.offerShow.addEventListener("click", () => {
    closeSheet();
    selectVersion(offered);
  });
  el.offerStay.addEventListener("click", () => {
    pinned = true;
    offered = 0;
    renderSide();
  });
  el.dockDiscussion.addEventListener("click", () => openSheet("discussion"));
  el.dockFinish.addEventListener("click", openFinish);
  el.dockSend.addEventListener("click", () => {
    openSheet("discussion");
    sendFromComposer();
  });
  el.sheetClose.addEventListener("click", closeSheet);
  el.scrim.addEventListener("click", closeSheet);
  document.addEventListener("keydown", (event) => {
    if (event.key === "Escape" && !el.leave.open && !el.older.open) closeSheet();
  });
  NARROW.addEventListener("change", () => { delete document.body.dataset.sheet; });
  el.leaveCancel.addEventListener("click", () => el.leave.close());
  el.leaveOpen.addEventListener("click", () => el.leave.close());

  el.chatName.value = el.reviewName.value = storedName();
  refreshState().then(openStream);
})();
