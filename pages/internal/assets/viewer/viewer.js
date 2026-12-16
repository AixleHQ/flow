// Flow's document viewer (docs/design/interactive-pages.md §6.14). The pages service
// serves it for a page's file asked with `?view=document`, on the page's canvas origin,
// so the canvas toolkit's comment mode works on the rendered document as on any page.
// It reads the file from its own address without the query: the viewer's policy allows
// `connect-src 'self'`, a page's own HTML does not.

const root = document.getElementById("flow-viewer");
const kind = document.body.dataset.kind;
const name = document.body.dataset.file || "the file";
const fileUrl = location.pathname;
const MAX_SHEET_ROWS = 5000;
const MAX_SHEET_COLS = 200;
const MAX_PDF_PAGES = 300;
// The build's version, as the page loaded this script with it.
const VERSION = new URL(import.meta.url).search;

function status(text, error) {
  root.replaceChildren();
  const p = document.createElement("p");
  p.className = "flow-viewer-status";
  if (error) p.dataset.error = "";
  p.textContent = text;
  root.append(p);
}

async function fetchBytes() {
  const res = await fetch(fileUrl, { credentials: "omit" });
  if (!res.ok) throw new Error(`${name} could not be read (${res.status}).`);
  return new Uint8Array(await res.arrayBuffer());
}

function done() {
  root.removeAttribute("aria-busy");
  document.documentElement.dataset.flowViewerReady = "";
}

// ---- docx -------------------------------------------------------------------------

const PT = 96 / 72;
// Word bullets are private-use code points of Symbol and Wingdings, which a browser lacks.
const BULLETS = { "": "•", "": "▪", "": "➢", "": "✓", "": "❖", "": "◦" };
const W = "http://schemas.openxmlformats.org/wordprocessingml/2006/main";
const PAGE = "⁣PAGE⁣";
const NUMPAGES = "⁣NUMPAGES⁣";

function fieldName(instr) {
  const m = /^\s*(PAGE|NUMPAGES)\b/.exec(instr);
  return m ? m[1] : null;
}

function markerRun(doc, field, like) {
  const r = doc.createElementNS(W, "w:r");
  const rPr = like && like.getElementsByTagNameNS(W, "rPr")[0];
  if (rPr) r.append(rPr.cloneNode(true));
  const t = doc.createElementNS(W, "w:t");
  t.textContent = field === "NUMPAGES" ? NUMPAGES : PAGE;
  r.append(t);
  return r;
}

// The renderer shows no text for PAGE and NUMPAGES fields: swap them for markers before
// rendering and number the pages once they are laid out.
function markFields(xml) {
  const doc = new DOMParser().parseFromString(xml, "application/xml");
  if (doc.getElementsByTagName("parsererror").length) return xml;
  let changed = false;
  for (const f of Array.from(doc.getElementsByTagNameNS(W, "fldSimple"))) {
    const field = fieldName(f.getAttributeNS(W, "instr") || "");
    if (!field) continue;
    f.replaceWith(markerRun(doc, field, f.getElementsByTagNameNS(W, "r")[0]));
    changed = true;
  }
  for (const p of Array.from(doc.getElementsByTagNameNS(W, "p"))) {
    let open = null;
    for (const r of Array.from(p.getElementsByTagNameNS(W, "r"))) {
      for (const el of Array.from(r.childNodes)) {
        if (el.namespaceURI !== W) continue;
        if (el.localName === "fldChar") {
          const type = el.getAttributeNS(W, "fldCharType");
          if (type === "begin") open = { runs: [], instr: "" };
          if (type === "end" && open) {
            if (!open.runs.includes(r)) open.runs.push(r);
            const field = fieldName(open.instr);
            if (field) {
              open.runs[0].before(markerRun(doc, field, open.runs[0]));
              open.runs.forEach((x) => x.remove());
              changed = true;
            }
            open = null;
            continue;
          }
        } else if (el.localName === "instrText" && open) {
          open.instr += el.textContent;
        }
        if (open && !open.runs.includes(r)) open.runs.push(r);
      }
    }
  }
  return changed ? new XMLSerializer().serializeToString(doc) : xml;
}

async function prepareDocx(bytes) {
  const zip = await window.JSZip.loadAsync(bytes);
  const parts = Object.keys(zip.files).filter((n) => /^word\/(header|footer)\d*\.xml$/.test(n));
  for (const n of parts) {
    const xml = await zip.file(n).async("string");
    const out = markFields(xml);
    if (out !== xml) zip.file(n, out);
  }
  return zip.generateAsync({ type: "uint8array" });
}

function fixBullets(container) {
  for (const s of container.querySelectorAll("style")) {
    let css = s.textContent;
    for (const [from, to] of Object.entries(BULLETS)) css = css.split(from).join(to);
    css = css.replace(/font-family:\s*(Symbol|Wingdings)\s*;/g, "");
    if (css !== s.textContent) s.textContent = css;
  }
}

// A paragraph with no style is in the default style, which the renderer only applies to
// paragraphs that name it.
function applyDefaultStyle(container) {
  for (const p of container.querySelectorAll("section.docx p")) {
    if (!/\bdocx_/.test(p.className)) p.classList.add("docx_normal");
  }
}

// Word's "auto" line spacing multiplies the font's own line height (ascent, descent and
// gap: about 1.22 em for Calibri); CSS multiplies the em.
function fixLineHeights(container) {
  const p = container.querySelector("section.docx p.docx_normal") || container.querySelector("section.docx p");
  if (!p) return;
  const probe = document.createElement("span");
  probe.textContent = "Hg";
  probe.style.cssText = `position:absolute;visibility:hidden;line-height:normal;font-size:100px;font-family:${getComputedStyle(p).fontFamily}`;
  document.body.append(probe);
  const ratio = probe.getBoundingClientRect().height / 100;
  probe.remove();
  if (!(ratio > 1 && ratio < 1.6)) return;
  const scale = (v) => (parseFloat(v) * ratio).toFixed(3);
  for (const s of container.querySelectorAll("style")) {
    const out = s.textContent.replace(/line-height:\s*([\d.]+)\s*;/g, (_, v) => `line-height: ${scale(v)};`);
    if (out !== s.textContent) s.textContent = out;
  }
  for (const el of container.querySelectorAll("section.docx [style*='line-height']")) {
    if (/^[\d.]+$/.test(el.style.lineHeight)) el.style.lineHeight = scale(el.style.lineHeight);
  }
}

const isHeading = (el) => el && el.tagName === "P" && /docx_heading|docx_title/.test(el.className);

// The renderer only breaks pages where the file says so. Move what overflows a page into a
// copy of its section, keeping a heading with what follows it; a block taller than a page
// stays where it is.
function paginate(container) {
  for (const section of Array.from(container.querySelectorAll("section.docx"))) {
    let current = section;
    for (let guard = 0; guard < 500; guard++) {
      const m = /min-height:\s*([\d.]+)pt/.exec(current.getAttribute("style") || "");
      const article = current.querySelector(":scope > article");
      if (!m || !article) break;
      const cs = getComputedStyle(current);
      const header = current.querySelector(":scope > header");
      const footer = current.querySelector(":scope > footer");
      const limit = parseFloat(m[1]) * PT - parseFloat(cs.paddingTop) - parseFloat(cs.paddingBottom) -
        (header ? header.getBoundingClientRect().height : 0) - (footer ? footer.getBoundingClientRect().height : 0);
      const top = article.getBoundingClientRect().top;
      const kids = Array.from(article.children);
      let cut = kids.findIndex((k) => k.getBoundingClientRect().bottom - top > limit + 1);
      if (cut <= 0) break;
      while (cut > 1 && isHeading(kids[cut - 1])) cut--;
      const next = current.cloneNode(false);
      if (header) next.append(header.cloneNode(true));
      const nextArticle = article.cloneNode(false);
      next.append(nextArticle);
      if (footer) next.append(footer.cloneNode(true));
      nextArticle.append(...kids.slice(cut));
      current.after(next);
      current = next;
    }
  }
}

function numberPages(container) {
  const pages = container.querySelectorAll("section.docx");
  pages.forEach((section, i) => {
    const walker = document.createTreeWalker(section, NodeFilter.SHOW_TEXT);
    for (let t = walker.nextNode(); t; t = walker.nextNode()) {
      if (!t.nodeValue.includes("⁣")) continue;
      t.nodeValue = t.nodeValue.split(PAGE).join(String(i + 1)).split(NUMPAGES).join(String(pages.length));
    }
  });
}

async function renderDocx(bytes) {
  const prepared = await prepareDocx(bytes);
  const target = document.createElement("div");
  await window.docx.renderAsync(prepared, target, null, {
    renderAltChunks: false,
    ignoreLastRenderedPageBreak: false,
    experimental: true,
  });
  root.replaceChildren(target);
  fixBullets(target);
  applyDefaultStyle(target);
  await document.fonts.ready;
  fixLineHeights(target);
  paginate(target);
  numberPages(target);
  target.querySelectorAll("section.docx").forEach((s, i) => s.setAttribute("data-flow-id", `page-${i + 1}`));
}

// ---- pdf --------------------------------------------------------------------------

async function renderPdf(bytes) {
  const pdfjs = await import(`/_flow/viewer/vendor/pdf.min.mjs${VERSION}`);
  pdfjs.GlobalWorkerOptions.workerSrc = `/_flow/viewer/vendor/pdf.worker.min.mjs${VERSION}`;
  const pdf = await pdfjs.getDocument({ data: bytes, isEvalSupported: false, enableXfa: false }).promise;
  const wrap = document.createElement("div");
  wrap.className = "flow-pdf";
  root.replaceChildren(wrap);
  const width = Math.min(960, document.documentElement.clientWidth - 48);
  const count = Math.min(pdf.numPages, MAX_PDF_PAGES);
  for (let n = 1; n <= count; n++) {
    const page = await pdf.getPage(n);
    const base = page.getViewport({ scale: 1 });
    const viewport = page.getViewport({ scale: width / base.width });
    const ratio = window.devicePixelRatio || 1;
    const box = document.createElement("div");
    box.className = "flow-pdf-page";
    box.setAttribute("data-flow-id", `page-${n}`);
    box.style.width = `${viewport.width}px`;
    box.style.height = `${viewport.height}px`;
    const canvas = document.createElement("canvas");
    canvas.width = Math.floor(viewport.width * ratio);
    canvas.height = Math.floor(viewport.height * ratio);
    canvas.style.width = `${viewport.width}px`;
    canvas.style.height = `${viewport.height}px`;
    const layer = document.createElement("div");
    layer.className = "textLayer";
    layer.style.setProperty("--total-scale-factor", String(viewport.scale));
    layer.style.setProperty("--scale-round-x", "1px");
    layer.style.setProperty("--scale-round-y", "1px");
    box.append(canvas, layer);
    wrap.append(box);
    await page.render({
      canvasContext: canvas.getContext("2d"),
      viewport,
      transform: ratio !== 1 ? [ratio, 0, 0, ratio, 0, 0] : null,
    }).promise;
    await new pdfjs.TextLayer({ textContentSource: page.streamTextContent(), container: layer, viewport }).render();
  }
  if (pdf.numPages > count) {
    const more = document.createElement("p");
    more.className = "flow-viewer-status";
    more.textContent = `Showing the first ${count} of ${pdf.numPages} pages.`;
    wrap.append(more);
  }
}

// ---- sheets -----------------------------------------------------------------------

function columnName(i) {
  let s = "";
  for (let n = i + 1; n > 0; n = Math.floor((n - 1) / 26)) s = String.fromCharCode(65 + ((n - 1) % 26)) + s;
  return s;
}

// Every cell carries data-flow-id "<sheet>!<A1>", so a comment names the cell it is on.
function renderSheets(bytes) {
  const XLSX = window.XLSX;
  // sheetStubs keeps a formula with no saved result: without it the cell is dropped.
  const book = XLSX.read(bytes, { type: "array", cellDates: true, dense: true, sheetStubs: true });
  const wrap = document.createElement("div");
  wrap.className = "flow-sheets";
  for (const sheetName of book.SheetNames) {
    const sheet = book.Sheets[sheetName];
    const ref = sheet["!ref"];
    const section = document.createElement("section");
    section.className = "flow-sheet";
    section.setAttribute("data-flow-id", sheetName);
    const title = document.createElement("h2");
    title.textContent = sheetName;
    section.append(title);
    if (!ref) {
      const empty = document.createElement("p");
      empty.className = "flow-sheet-note";
      empty.textContent = "This sheet is empty.";
      section.append(empty);
      wrap.append(section);
      continue;
    }
    const range = XLSX.utils.decode_range(ref);
    const lastRow = Math.min(range.e.r, range.s.r + MAX_SHEET_ROWS - 1);
    const lastCol = Math.min(range.e.c, range.s.c + MAX_SHEET_COLS - 1);
    const covered = new Set();
    const spans = new Map();
    for (const m of sheet["!merges"] || []) {
      spans.set(`${m.s.r}:${m.s.c}`, { rows: m.e.r - m.s.r + 1, cols: m.e.c - m.s.c + 1 });
      for (let r = m.s.r; r <= m.e.r; r++) for (let c = m.s.c; c <= m.e.c; c++) if (r !== m.s.r || c !== m.s.c) covered.add(`${r}:${c}`);
    }
    const table = document.createElement("table");
    const head = table.createTHead().insertRow();
    head.append(document.createElement("th"));
    for (let c = range.s.c; c <= lastCol; c++) {
      const th = document.createElement("th");
      th.textContent = columnName(c);
      head.append(th);
    }
    const body = table.createTBody();
    for (let r = range.s.r; r <= lastRow; r++) {
      const row = body.insertRow();
      const th = document.createElement("th");
      th.textContent = String(r + 1);
      row.append(th);
      for (let c = range.s.c; c <= lastCol; c++) {
        if (covered.has(`${r}:${c}`)) continue;
        const cell = sheet["!data"] ? (sheet["!data"][r] || [])[c] : sheet[XLSX.utils.encode_cell({ r, c })];
        const td = row.insertCell();
        const address = `${columnName(c)}${r + 1}`;
        td.setAttribute("data-flow-id", `${sheetName}!${address}`);
        if (cell && cell.f && (cell.t === "z" || cell.v === undefined)) {
          // A file written by a library (openpyxl, xlsxwriter) holds formulas with no saved
          // result: Excel works them out on opening, this viewer cannot.
          td.textContent = `=${cell.f}`;
          td.dataset.formula = "";
          td.title = "No saved value: Excel calculates this formula when the file is opened.";
        } else if (cell && cell.t !== "z") {
          td.textContent = cell.w !== undefined ? cell.w : XLSX.utils.format_cell(cell);
          if (cell.t === "n") td.dataset.num = "";
          if (cell.f) td.title = `=${cell.f}`;
        }
        const span = spans.get(`${r}:${c}`);
        if (span) {
          td.rowSpan = span.rows;
          td.colSpan = span.cols;
        }
      }
    }
    const scroll = document.createElement("div");
    scroll.className = "flow-sheet-scroll";
    scroll.append(table);
    section.append(scroll);
    if (lastRow < range.e.r || lastCol < range.e.c) {
      const note = document.createElement("p");
      note.className = "flow-sheet-note";
      note.textContent = `Showing ${lastRow - range.s.r + 1} rows and ${lastCol - range.s.c + 1} columns of ${ref}.`;
      section.append(note);
    }
    wrap.append(section);
  }
  root.replaceChildren(wrap);
}

// ---- image ------------------------------------------------------------------------

function renderImage() {
  return new Promise((resolve, reject) => {
    const wrap = document.createElement("div");
    wrap.className = "flow-image";
    const img = new Image();
    img.alt = name;
    img.setAttribute("data-flow-id", "image");
    img.onload = () => resolve();
    img.onerror = () => reject(new Error(`${name} could not be shown.`));
    img.src = fileUrl;
    wrap.append(img);
    root.replaceChildren(wrap);
  });
}

async function main() {
  status(`Opening ${name}…`);
  try {
    if (kind === "image") await renderImage();
    else {
      const bytes = await fetchBytes();
      if (kind === "docx") await renderDocx(bytes);
      else if (kind === "pdf") await renderPdf(bytes);
      else if (kind === "sheet") renderSheets(bytes);
      else throw new Error(`Flow cannot show ${name}.`);
    }
  } catch (e) {
    status(e && e.message ? e.message : `${name} could not be shown.`, true);
  }
  done();
}

main();
