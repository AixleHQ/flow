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
    title: $("title"), status: $("status"), version: $("version"), doc: $("doc"),
    tabCanvas: $("tab-canvas"), tabApp: $("tab-app"), panelCanvas: $("panel-canvas"), panelApp: $("panel-app"),
    tabs: $("tabs"), canvas: $("canvas"), canvasEmpty: $("canvas-empty"), canvasEmptyText: $("canvas-empty-text"), start: $("start"),
    commentToggle: $("comment-toggle"), commentHint: $("comment-hint"), annotationsToggle: $("annotations-toggle"),
    appFrame: $("app-frame"), appAsleep: $("app-asleep"), appAsleepText: $("app-asleep-text"), wake: $("wake"),
    appReload: $("app-reload"),
    side: $("side"), sideTabs: $("side-tabs"), sideTabReview: $("side-tab-review"), sideTabChat: $("side-tab-chat"),
    review: $("review"), reviewRequest: $("review-request"), reviewNotes: $("review-notes"), reviewNote: $("review-note"),
    reviewName: $("review-name"), reviewError: $("review-error"), reviewDone: $("review-done"), reviewSubmit: $("review-submit"),
    reviewVerdictHint: $("review-verdict-hint"),
    chat: $("chat"), transcript: $("transcript"), chatStatus: $("chat-status"), chatName: $("chat-name"), chatText: $("chat-text"),
    chatSend: $("chat-send"), chatError: $("chat-error"), chatNotes: $("chat-notes"), toast: $("toast"),
    leave: $("leave"), leaveUrl: $("leave-url"), leaveCancel: $("leave-cancel"), leaveOpen: $("leave-open"),
  };

  const LABELS = {
    like: { emoji: "👍", text: "Keep this", group: "Keep" },
    change: { emoji: "✏️", text: "Change this", group: "Change" },
    question: { emoji: "❓", text: "Explain", group: "Questions" },
    remove: { emoji: "🗑", text: "Remove", group: "Remove" },
  };
  const LABEL_ORDER = ["like", "change", "question", "remove"];
  const STATUS = { starting: "Starting", ready: "Ready", working: "Working", suspended: "Suspended", waking: "Waking up", paused: "Paused" };
  const NAME_KEY = "flow:name";
  const MAX_CHAT_NOTES = 50;

  let state = null;
  let shownVersion = 0;
  let pinned = false;
  let activeTab = "canvas";
  let sidePane = null;
  let chatShown = false;
  let commentMode = false;
  let lastN = 0;
  const seen = new Set();
  let reviewID = null;
  let reviewNotes = [];
  let chatNotes = [];
  let chatDraftLoaded = false;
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

  function badge(text, title) {
    const b = document.createElement("span");
    b.className = "badge";
    b.textContent = text;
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
    document.title = s.title || "Page";
    el.title.textContent = s.title || "Untitled page";
    renderStatus();
    renderVersions();
    // A page need not have a canvas: one without is a chat, or the app its agent serves.
    const canvas = (s.latest_version || 0) > 0;
    el.tabCanvas.hidden = !canvas;
    el.tabApp.hidden = !s.app;
    el.tabs.hidden = !canvas && !s.app;
    if (!s.app && activeTab === "app") showTab("canvas");
    if (s.app && !canvas && activeTab === "canvas") showTab("app");
    if (s.chat) chatShown = true;
    renderSide();
    if (s.chat && !wasChat) loadMessages();
    renderChatAvailability();
    renderApp();
  }

  function effectiveStatus() {
    return state.state === "paused" ? "paused" : state.status;
  }

  function renderStatus() {
    const st = effectiveStatus();
    let label = STATUS[st] || "";
    if (state.waiting > 0 && st !== "paused") label += (label ? " · " : "") + state.waiting + " waiting";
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
      o.textContent = "v" + n + " of " + latest;
      return o;
    }));
    el.version.hidden = versions.length === 0;
    el.version.disabled = versions.length < 2;
    if (!latest) {
      el.canvas.hidden = true;
      el.canvasEmpty.hidden = false;
      renderEmpty();
      return;
    }
    el.canvas.hidden = false;
    el.canvasEmpty.hidden = true;
    const target = pinned && versions.includes(shownVersion) ? shownVersion : latest;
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
    el.version.value = String(n);
    showTab("canvas");
    if (n !== shownVersion) loadCanvas(n);
  }

  function postToCanvas(message) {
    if (el.canvas.contentWindow && el.canvas.getAttribute("src")) el.canvas.contentWindow.postMessage(message, canvasOrigin);
  }

  function setCommentMode(on) {
    commentMode = on;
    el.commentToggle.setAttribute("aria-pressed", String(on));
    el.commentHint.hidden = !on;
    if (on) showTab("canvas");
    postToCanvas({ type: "flow:comment-mode", on });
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

  // What the canvas proposes: a comment on an element or a text range, or a send,
  // choose or set from the agent's own controls. While the review panel is open it is a
  // review note, held until Submit. Otherwise a comment waits in the chat until the
  // person sends their message, so a round of comments makes one redraw; the agent's
  // own controls go to the chat at once.
  function fromCanvas(d) {
    let note;
    let chatText;
    switch (d.kind) {
      case "comment": {
        const anchor = cleanAnchor(d.anchor);
        if (!anchor) return;
        // Which document the note is on is the shell's to say, never the frame's.
        if (shownFile) anchor.file = shownFile;
        const label = Object.prototype.hasOwnProperty.call(LABELS, d.label) ? d.label : "change";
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
    if (reviewOpen()) {
      addReviewNote(note);
    } else if (!chatOpen()) {
      toast("Chat is off on this page.");
    } else if (d.kind === "comment") {
      addChatNote(note);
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
    if (commentMode) postToCanvas({ type: "flow:comment-mode", on: true });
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

  // ---- side panel -------------------------------------------------------------------

  function reviewOpen() {
    return !!(state && state.review) && sidePane === "review" && !el.side.hidden;
  }

  function chatOpen() {
    return !!(state && state.chat) && state.state !== "paused";
  }

  function renderSide() {
    const hasReview = !!state.review;
    const hasChat = chatShown;
    el.side.hidden = !hasReview && !hasChat;
    el.commentToggle.hidden = el.side.hidden || !(state.latest_version > 0);
    if (el.commentToggle.hidden && commentMode) setCommentMode(false);
    el.sideTabs.hidden = !(hasReview && hasChat);
    if (hasChat && !chatDraftLoaded) {
      chatDraftLoaded = true;
      loadChatDraft();
    }
    if (hasReview && (reviewID === null || state.review.id !== reviewID)) {
      reviewID = state.review.id;
      loadReviewDraft();
      sidePane = "review";
    }
    if (!hasReview) reviewID = null;
    if (sidePane === "review" && !hasReview) sidePane = hasChat ? "chat" : null;
    if (sidePane === "chat" && !hasChat) sidePane = hasReview ? "review" : null;
    if (!sidePane) sidePane = hasReview ? "review" : hasChat ? "chat" : null;
    showPane(sidePane);
    if (hasReview) {
      renderMarkdown(el.reviewRequest, state.review.note || "");
      el.reviewVerdictHint.textContent = closesOnVerdict(state.review)
        ? "Your verdict closes this review; the team that asked gets your notes with it."
        : "Your verdict goes to the team that asked for this review. One of them accepts it and closes the review.";
    }
  }

  // An interactive session's review closes on the first verdict, a visitor's included; on
  // an automatic step's, a visitor's verdict waits for a member, since it moves a task.
  function closesOnVerdict(review) {
    return review.mode === "interactive";
  }

  function showPane(name) {
    sidePane = name;
    el.review.hidden = name !== "review";
    el.chat.hidden = name !== "chat";
    el.sideTabReview.setAttribute("aria-selected", String(name === "review"));
    el.sideTabChat.setAttribute("aria-selected", String(name === "chat"));
  }

  // ---- chat -------------------------------------------------------------------------

  function renderChatAvailability() {
    let line = "";
    let disabled = false;
    const st = effectiveStatus();
    if (state.state === "paused") {
      line = "This page is paused.";
      disabled = true;
    } else if (!state.chat) {
      line = "Chat is off on this page.";
      disabled = true;
    } else if (st === "working") {
      line = "The agent is working…" + (state.waiting > 0 ? " " + plural(state.waiting, "message") + " waiting." : "");
    } else if (st === "starting") {
      line = "The agent is starting…";
    } else if (st === "waking") {
      line = "The agent is waking up…";
    } else if (st === "suspended") {
      line = "The agent is asleep. Your message wakes it.";
    } else if (st === "none") {
      line = "Your first message starts the agent.";
    } else if (st === "ready" && state.waiting > 0) {
      line = "The agent is about to read your message…";
    }
    el.chatStatus.textContent = line;
    el.chatText.disabled = disabled;
    el.chatName.disabled = disabled;
    el.chatSend.disabled = disabled;
  }

  function renderMessage(m) {
    if (!m || !Number.isInteger(m.n) || seen.has(m.n)) return;
    seen.add(m.n);
    lastN = Math.max(lastN, m.n);
    const role = ["visitor", "member", "agent"].includes(m.role) ? m.role : "visitor";
    const item = document.createElement("article");
    item.className = "msg msg-" + role;
    item.dataset.n = String(m.n);

    const meta = document.createElement("header");
    meta.className = "msg-meta";
    const who = document.createElement("span");
    who.className = "msg-author";
    who.textContent = str(m.author, 120) || (role === "agent" ? "Agent" : "Visitor");
    meta.append(who);
    if (role === "visitor") meta.append(badge("unverified", "The name was typed by the visitor"));
    if (m.via === "canvas") meta.append(badge("via canvas"));
    const at = typeof m.at === "string" ? formatTime(m.at) : "";
    if (at) {
      const t = document.createElement("time");
      t.dateTime = m.at;
      t.textContent = at;
      meta.append(t);
    }

    const body = document.createElement("div");
    body.className = "msg-body";
    if (role === "visitor") {
      body.classList.add("plain");
      body.textContent = str(m.body, 100000);
    } else {
      renderMarkdown(body, str(m.body, 100000));
    }
    item.append(meta, body);

    if (Number.isInteger(m.canvas_version) && m.canvas_version > 0) {
      const show = document.createElement("button");
      show.type = "button";
      show.className = "link";
      show.textContent = "Show canvas v" + m.canvas_version;
      show.addEventListener("click", () => selectVersion(m.canvas_version));
      item.append(show);
    }

    const box = el.transcript;
    const atBottom = box.scrollHeight - box.scrollTop - box.clientHeight < 60;
    const next = Array.from(box.children).find((c) => Number(c.dataset.n) > m.n);
    box.insertBefore(item, next || null);
    if (atBottom || role === "visitor") box.scrollTop = box.scrollHeight;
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
          (Array.isArray(data.messages) ? data.messages : []).forEach(renderMessage);
        } while (loadAgain);
      } catch (_) {
        // the next event or poll tries again
      } finally {
        loading = null;
      }
    })();
    return loading;
  }

  async function sendMessage(text, via, notes) {
    const body = { name: displayName(), text, via };
    if (notes && notes.length) body.notes = notes;
    if (shownVersion > 0) body.canvas_version = shownVersion;
    const data = await api("POST", "/_flow/messages", body);
    loadMessages();
    return data;
  }

  async function sendFromComposer() {
    const text = el.chatText.value.trim();
    el.chatError.hidden = true;
    if (!text && !chatNotes.length) {
      el.chatText.focus();
      return;
    }
    el.chatSend.disabled = true;
    try {
      await sendMessage(text, "page", chatNotes);
      el.chatText.value = "";
      chatNotes = [];
      saveChatDraft();
      renderChatNotes();
    } catch (e) {
      el.chatError.textContent = e.message;
      el.chatError.hidden = false;
    } finally {
      renderChatAvailability();
      el.chatText.focus();
    }
  }

  // ---- review -----------------------------------------------------------------------

  function draftKey() {
    return state && state.review ? "flow:review:" + state.public_id + ":" + state.review.id : null;
  }

  function readNotes(key) {
    try {
      const saved = JSON.parse(localStorage.getItem(key) || "[]");
      if (!Array.isArray(saved)) return [];
      return saved.filter((n) => n && LABELS[n.label] && typeof n.text === "string")
        .map((n) => ({ anchor: cleanAnchor(n.anchor), label: n.label, text: n.text }));
    } catch (_) {
      return [];
    }
  }

  function writeNotes(key, notes) {
    try {
      if (!key) return;
      if (notes.length) localStorage.setItem(key, JSON.stringify(notes));
      else localStorage.removeItem(key);
    } catch (_) {
      // not remembered
    }
  }

  function loadReviewDraft() {
    reviewNotes = readNotes(draftKey());
    el.reviewDone.hidden = true;
    renderReviewNotes();
  }

  function saveReviewDraft() {
    writeNotes(draftKey(), reviewNotes);
  }

  function addReviewNote(note) {
    reviewNotes.push(note);
    saveReviewDraft();
    renderReviewNotes();
    el.reviewDone.hidden = true;
    toast("Note added to your review.");
  }

  function renderReviewNotes() {
    const box = el.reviewNotes;
    box.replaceChildren();
    if (!reviewNotes.length) {
      const empty = document.createElement("p");
      empty.className = "muted small";
      empty.textContent = "No notes yet.";
      box.append(empty);
    }
    for (const label of LABEL_ORDER) {
      const items = reviewNotes.map((note, index) => ({ note, index })).filter((x) => x.note.label === label);
      if (!items.length) continue;
      const group = document.createElement("section");
      const heading = document.createElement("h3");
      heading.textContent = LABELS[label].emoji + " " + LABELS[label].group + " (" + items.length + ")";
      const list = document.createElement("ul");
      for (const { note, index } of items) {
        list.append(renderNote(note, () => {
          reviewNotes.splice(index, 1);
          saveReviewDraft();
          renderReviewNotes();
        }));
      }
      group.append(heading, list);
      box.append(group);
    }
    const n = reviewNotes.length;
    el.reviewSubmit.textContent = n ? "Submit review (" + plural(n, "note") + ")" : "Submit review";
  }

  function renderNote(note, onRemove, onSend) {
    const li = document.createElement("li");
    li.className = "note";
    if (onSend) {
      const label = document.createElement("p");
      label.className = "note-label";
      label.textContent = LABELS[note.label].emoji + " " + LABELS[note.label].text;
      li.append(label);
    }
    if (note.anchor) {
      const anchor = document.createElement("button");
      anchor.type = "button";
      anchor.className = "note-anchor";
      anchor.title = "Show it on the page";
      const place = note.anchor.quote ? quoted(note.anchor.quote) : note.anchor.flow_id || note.anchor.selector;
      anchor.textContent = note.anchor.file ? note.anchor.file.slice("documents/".length) + ": " + place : place;
      anchor.addEventListener("click", () => highlight(note.anchor));
      li.append(anchor);
    }
    if (note.text) {
      const text = document.createElement("p");
      text.className = "note-text";
      text.textContent = note.text;
      li.append(text);
    }
    const row = document.createElement("div");
    row.className = "note-row";
    const remove = document.createElement("button");
    remove.type = "button";
    remove.className = "link";
    remove.textContent = "Remove";
    remove.setAttribute("aria-label", "Remove this note");
    remove.addEventListener("click", onRemove);
    if (onSend) {
      const send = document.createElement("button");
      send.type = "button";
      send.className = "link";
      send.textContent = "Send now";
      send.title = "Send this comment alone; the others stay here";
      send.setAttribute("aria-label", "Send this comment now");
      send.addEventListener("click", () => {
        send.disabled = true;
        onSend().finally(() => { send.disabled = false; });
      });
      row.append(send);
    }
    row.append(remove);
    li.append(row);
    return li;
  }

  function chatDraftKey() {
    return state ? "flow:chat:" + state.public_id : null;
  }

  function loadChatDraft() {
    chatNotes = readNotes(chatDraftKey());
    renderChatNotes();
  }

  function saveChatDraft() {
    writeNotes(chatDraftKey(), chatNotes);
  }

  function addChatNote(note) {
    if (chatNotes.length >= MAX_CHAT_NOTES) {
      toast("Send these " + MAX_CHAT_NOTES + " comments before adding more.");
      return;
    }
    chatNotes.push(note);
    saveChatDraft();
    renderChatNotes();
    showPane("chat");
    toast("Comment added. It goes with your next message.");
  }

  function renderChatNotes() {
    const box = el.chatNotes;
    box.replaceChildren();
    box.hidden = !chatNotes.length;
    if (chatNotes.length) {
      const heading = document.createElement("h3");
      heading.textContent = plural(chatNotes.length, "comment") + " not sent yet";
      const list = document.createElement("ul");
      chatNotes.forEach((note, index) => {
        list.append(renderNote(note, () => {
          chatNotes.splice(index, 1);
          saveChatDraft();
          renderChatNotes();
        }, () => sendChatNote(note)));
      });
      box.append(heading, list);
    }
    el.chatSend.textContent = chatNotes.length ? "Send (" + plural(chatNotes.length, "comment") + ")" : "Send";
  }

  async function sendChatNote(note) {
    el.chatError.hidden = true;
    try {
      await sendMessage("", "page", [note]);
      chatNotes = chatNotes.filter((n) => n !== note);
      saveChatDraft();
      renderChatNotes();
    } catch (e) {
      el.chatError.textContent = e.message;
      el.chatError.hidden = false;
    }
  }

  async function submitReview() {
    if (!state || !state.review) return;
    const checked = document.querySelector('input[name="verdict"]:checked');
    const verdict = checked ? checked.value : "none";
    const note = el.reviewNote.value.trim();
    el.reviewError.hidden = true;
    el.reviewDone.hidden = true;
    if (verdict === "none" && !note && !reviewNotes.length) {
      el.reviewError.textContent = "Add a note or choose a verdict first.";
      el.reviewError.hidden = false;
      return;
    }
    el.reviewSubmit.disabled = true;
    try {
      const body = { review_id: state.review.id, name: displayName(), verdict, note, notes: reviewNotes };
      if (shownVersion > 0) body.page_version = shownVersion;
      const closes = closesOnVerdict(state.review);
      await api("POST", "/_flow/reviews", body);
      reviewNotes = [];
      saveReviewDraft();
      el.reviewNote.value = "";
      if (checked) checked.checked = false;
      renderReviewNotes();
      if (!closes) el.reviewDone.textContent = "Thank you, your review was sent. The team that asked for it closes the review.";
      else el.reviewDone.textContent = verdict === "none" ? "Thank you, your notes were sent." : "Thank you, your verdict closed the review.";
      el.reviewDone.hidden = false;
    } catch (e) {
      el.reviewError.textContent = e.message;
      el.reviewError.hidden = false;
    } finally {
      el.reviewSubmit.disabled = false;
    }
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
      if (Number.isInteger(m.n) && typeof m.body === "string" && m.n === lastN + 1) renderMessage(m);
      else loadMessages();
    }
    if (!state || !["message", "version", "status", "review", "state"].includes(type)) return;
    if (typeof p.status === "string") state.status = p.status;
    if (Number.isInteger(p.waiting)) state.waiting = p.waiting;
    if (type === "message") {
      renderStatus();
      renderChatAvailability();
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
  el.sideTabReview.addEventListener("click", () => showPane("review"));
  el.sideTabChat.addEventListener("click", () => showPane("chat"));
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
  el.chatName.addEventListener("input", () => syncName(el.chatName));
  el.reviewName.addEventListener("input", () => syncName(el.reviewName));
  el.reviewSubmit.addEventListener("click", submitReview);
  el.leaveCancel.addEventListener("click", () => el.leave.close());
  el.leaveOpen.addEventListener("click", () => el.leave.close());

  el.chatName.value = el.reviewName.value = storedName();
  renderReviewNotes();
  refreshState().then(openStream);
})();
