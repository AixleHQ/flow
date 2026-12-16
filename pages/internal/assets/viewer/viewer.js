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

const LOOK = ["first-row", "last-row", "first-col", "last-col", "odd-row", "even-row", "odd-col", "even-col"];
const hasLook = (el) => LOOK.some((c) => el.classList.contains(c));

// Word works a table style's header row, first column and bands out of the table's look
// as it shows the file. The renderer only marks the rows and cells a file marks itself
// (cnfStyle), which Word writes on saving and libraries such as python-docx do not.
function applyTableLook(container) {
  for (const table of container.querySelectorAll("section.docx table")) {
    const rows = Array.from(table.rows);
    if (!rows.length || rows.some((r) => hasLook(r) || Array.from(r.cells).some(hasLook))) continue;
    const look = table.classList;
    const header = look.contains("first-row") ? 1 : 0;
    const footer = look.contains("last-row");
    const firstCol = look.contains("first-col") ? 1 : 0;
    rows.forEach((row, i) => {
      if (header && i === 0) row.classList.add("first-row");
      else if (footer && i === rows.length - 1) row.classList.add("last-row");
      else if (!look.contains("no-hband")) row.classList.add((i - header) % 2 === 0 ? "odd-row" : "even-row");
      const cells = Array.from(row.cells);
      cells.forEach((cell, j) => {
        if (firstCol && j === 0) cell.classList.add("first-col");
        else if (look.contains("last-col") && j === cells.length - 1) cell.classList.add("last-col");
        else if (!look.contains("no-vband")) cell.classList.add((j - firstCol) % 2 === 0 ? "odd-col" : "even-col");
      });
    });
  }
}

// Word's default tab stops, every half inch from the margin.
const TAB_STOP = 36 * PT;

// A paragraph's own font sets the height of its lines (the CSS strut) and the size of its
// list number, and the renderer gives fonts to runs only: a paragraph takes its first
// run's, as Word takes the paragraph mark's. The tab after a list number takes the text to
// the hanging indent, or else to the next default tab stop.
function fixParagraphs(container) {
  const found = [];
  for (const p of container.querySelectorAll("section.docx p")) {
    const run = Array.from(p.querySelectorAll("span")).find((s) => s.textContent.trim());
    const cs = run ? getComputedStyle(run) : null;
    const own = getComputedStyle(p);
    found.push([p, cs && cs.fontFamily, cs && cs.fontSize, parseFloat(own.textIndent), parseFloat(own.marginLeft)]);
  }
  for (const [p, family, size, indent, margin] of found) {
    if (family) {
      p.style.fontFamily = family;
      p.style.fontSize = size;
    }
    if (!/\bdocx-num-/.test(p.className)) continue;
    const start = margin + indent;
    const tab = indent < 0 ? -indent : Math.ceil((start + 1) / TAB_STOP) * TAB_STOP - start;
    p.style.setProperty("--flow-hang", `${tab}px`);
  }
  const first = found.find(([, family]) => family);
  if (first) container.style.fontFamily = first[1];
}

// The lines of a block as laid out, top to bottom.
function lineBoxes(el) {
  const range = document.createRange();
  range.selectNodeContents(el);
  const rects = Array.from(range.getClientRects()).filter((r) => r.height > 0).sort((a, b) => a.top - b.top);
  const lines = [];
  for (const r of rects) {
    const last = lines[lines.length - 1];
    if (last && r.top < last.bottom - 2) last.bottom = Math.max(last.bottom, r.bottom);
    else lines.push({ top: r.top, bottom: r.bottom });
  }
  return lines;
}

// The first character of a paragraph drawn at or below y.
function textAt(p, y) {
  const range = document.createRange();
  const topOf = (node, i) => {
    range.setStart(node, i);
    range.setEnd(node, i + 1);
    const r = range.getClientRects()[0];
    return r && r.height > 0 ? r.top : null;
  };
  const walker = document.createTreeWalker(p, NodeFilter.SHOW_TEXT);
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    if (!node.length) continue;
    const last = topOf(node, node.length - 1);
    if (last === null || last < y) continue;
    let lo = 0;
    let hi = node.length - 1;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      const t = topOf(node, mid);
      if (t !== null && t >= y) hi = mid;
      else lo = mid + 1;
    }
    return { node, offset: lo };
  }
  return null;
}

// Word breaks a paragraph between pages at a line, leaving at least two lines on each
// page. Returns the part for the next page, or null when the paragraph moves whole.
function splitParagraph(p, limitY) {
  const lines = lineBoxes(p);
  let fit = lines.filter((l) => l.bottom <= limitY + 1).length;
  if (lines.length - fit < 2) fit = lines.length - 2;
  if (fit < 2) return null;
  const at = textAt(p, lines[fit].top - 0.5);
  if (!at) return null;
  const range = document.createRange();
  range.setStart(at.node, at.offset);
  range.setEnd(p, p.childNodes.length);
  const tail = p.cloneNode(false);
  tail.append(range.extractContents());
  tail.classList.add("flow-continued");
  if (getComputedStyle(p).textAlign === "justify") p.style.textAlignLast = "justify";
  p.classList.add("flow-split");
  p.after(tail);
  return tail;
}

// A table breaks between rows.
function splitTable(table, limitY) {
  const rows = Array.from(table.rows);
  const cut = rows.findIndex((r) => r.getBoundingClientRect().bottom > limitY + 1);
  if (cut < 1) return null;
  const tail = table.cloneNode(false);
  const cols = table.querySelector(":scope > colgroup");
  if (cols) tail.append(cols.cloneNode(true));
  tail.append(...rows.slice(cut));
  table.after(tail);
  return tail;
}

// A heading keeps with what follows it; a long paragraph in a heading style (a numbered
// clause in a contract) is body text and breaks like it.
const isHeading = (el) => el && el.tagName === "P" && /docx_heading|docx_title/.test(el.className) && lineBoxes(el).length <= 3;

// The renderer only breaks pages where the file says so. Move what overflows a page into a
// copy of its section: a paragraph or a table splits across the break, a heading keeps
// with what follows it, and another block taller than a page stays where it is.
function paginate(container) {
  for (const section of Array.from(container.querySelectorAll("section.docx"))) {
    let current = section;
    for (let guard = 0; guard < 2000; guard++) {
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
      if (cut < 0) break;
      const block = kids[cut];
      const limitY = top + limit;
      const tail = block.tagName === "P" ? splitParagraph(block, limitY)
        : block.tagName === "TABLE" ? splitTable(block, limitY) : null;
      let moving;
      if (tail) moving = [tail, ...kids.slice(cut + 1)];
      else {
        if (cut === 0) break;
        // A heading and its subheading go along; a run of short items in a heading style
        // (a contract's (a), (b), (c)) does not empty the page.
        for (let kept = 0; kept < 2 && cut > 1 && isHeading(kids[cut - 1]); kept++) cut--;
        moving = kids.slice(cut);
      }
      const next = current.cloneNode(false);
      if (header) next.append(header.cloneNode(true));
      const nextArticle = article.cloneNode(false);
      next.append(nextArticle);
      if (footer) next.append(footer.cloneNode(true));
      nextArticle.append(...moving);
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
  // Word records where its last layout broke pages; drawn here a line taller or shorter,
  // those breaks leave near-empty pages and split a paragraph into two numbered ones, so the
  // viewer breaks pages itself (paginate). Breaks the author put in stay.
  await window.docx.renderAsync(prepared, target, null, {
    renderAltChunks: false,
    ignoreLastRenderedPageBreak: true,
    // Tracked changes are part of what is under review: shown marked, as Word shows them.
    renderChanges: true,
    experimental: true,
  });
  root.replaceChildren(target);
  fixBullets(target);
  applyDefaultStyle(target);
  applyTableLook(target);
  fixParagraphs(target);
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

const RGB = /^[0-9A-F]{6}$/i;

// The reader keeps the workbook's fonts and fills but gives a cell only its fill, and drops
// a sheet's default column width and row height, so those come from each sheet's own XML.
async function sheetLayouts(bytes, book) {
  const zip = await window.JSZip.loadAsync(bytes);
  const read = (path) => (zip.file(path) ? zip.file(path).async("string") : Promise.resolve(""));
  const workbook = await read("xl/workbook.xml");
  const rels = await read("xl/_rels/workbook.xml.rels");
  const targets = new Map();
  for (const m of rels.matchAll(/<Relationship\b[^>]*>/g)) {
    const id = /\bId="([^"]+)"/.exec(m[0]);
    const target = /\bTarget="([^"]+)"/.exec(m[0]);
    if (id && target) targets.set(id[1], target[1].startsWith("/") ? target[1].slice(1) : `xl/${target[1]}`);
  }
  const layouts = new Map();
  for (const m of workbook.matchAll(/<sheet\b[^>]*>/g)) {
    const name = /\bname="([^"]*)"/.exec(m[0]);
    const rid = /\br:id="([^"]+)"/.exec(m[0]);
    const path = rid && targets.get(rid[1]);
    if (!name || !path || !book.Sheets[unescapeXml(name[1])]) continue;
    const xml = await read(path);
    const format = /<sheetFormatPr\b[^>]*>/.exec(xml);
    const number = (attr) => {
      const v = format && new RegExp(`\\b${attr}="([\\d.]+)"`).exec(format[0]);
      return v ? Number(v[1]) : undefined;
    };
    const formats = new Map();
    for (const c of xml.matchAll(/<c\b[^>]*>/g)) {
      const r = /\br="([A-Z]+\d+)"/.exec(c[0]);
      const s = /\bs="(\d+)"/.exec(c[0]);
      if (r && s && s[1] !== "0") formats.set(r[1], Number(s[1]));
    }
    layouts.set(unescapeXml(name[1]), { formats, colWidth: number("defaultColWidth"), rowHeight: number("defaultRowHeight") });
  }
  return layouts;
}

function unescapeXml(s) {
  return s.replace(/&(lt|gt|quot|apos|amp);/g, (_, e) => ({ lt: "<", gt: ">", quot: '"', apos: "'", amp: "&" })[e]);
}

function formatCell(td, xf, styles, baseSize) {
  const font = (styles.Fonts || [])[xf.fontId] || {};
  if (font.bold) td.style.fontWeight = "700";
  if (font.italic) td.style.fontStyle = "italic";
  const lines = [font.underline && "underline", font.strike && "line-through"].filter(Boolean);
  if (lines.length) td.style.textDecoration = lines.join(" ");
  if (font.sz && baseSize && font.sz !== baseSize) td.style.fontSize = `${((13 * font.sz) / baseSize).toFixed(1)}px`;
  const color = font.color && font.color.rgb;
  if (color && RGB.test(color) && color !== "000000") td.style.color = `#${color}`;
  const fill = (styles.Fills || [])[xf.fillId];
  const bg = fill && fill.patternType === "solid" && fill.fgColor && fill.fgColor.rgb;
  if (bg && RGB.test(bg)) td.style.backgroundColor = `#${bg}`;
  const align = xf.alignment || {};
  if (["left", "center", "right"].includes(align.horizontal)) td.style.textAlign = align.horizontal;
  if (["top", "center", "bottom"].includes(align.vertical)) td.style.verticalAlign = align.vertical === "center" ? "middle" : align.vertical;
  if (align.wrapText && align.wrapText !== "0") td.dataset.wrap = "";
}

// Excel's widths are in characters of 11-point Calibri, 7px wide each, and this viewer
// draws text at 13px, not Calibri's 14.667px. The reader's own pixel widths are not used:
// it keeps one character width across the workbook and changes it from sheet to sheet.
const VIEW_SCALE = 13 / 14.667;
const CHAR_PX = 7 * VIEW_SCALE;
const DEFAULT_COL_CHARS = 64 / 7;
const ROW_PT_TO_PX = (96 / 72) * VIEW_SCALE;

// Every cell carries data-flow-id "<sheet>!<A1>", so a comment names the cell it is on.
async function renderSheets(bytes) {
  const XLSX = window.XLSX;
  // sheetStubs keeps a formula with no saved result: without it the cell is dropped.
  const book = XLSX.read(bytes, { type: "array", cellDates: true, dense: true, sheetStubs: true, cellStyles: true });
  const styles = book.Styles || {};
  const baseSize = ((styles.Fonts || [])[0] || {}).sz;
  const layouts = await sheetLayouts(bytes, book).catch(() => new Map());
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
    const layout = layouts.get(sheetName) || {};
    const sheetFormats = (styles.CellXf && layout.formats) || new Map();
    const colChars = layout.colWidth || DEFAULT_COL_CHARS;
    const range = XLSX.utils.decode_range(ref);
    const lastRow = Math.min(range.e.r, range.s.r + MAX_SHEET_ROWS - 1);
    const lastCol = Math.min(range.e.c, range.s.c + MAX_SHEET_COLS - 1);
    const colInfo = sheet["!cols"] || [];
    const rowInfo = sheet["!rows"] || [];
    const hiddenCol = (c) => Boolean(colInfo[c] && colInfo[c].hidden);
    const hiddenRow = (r) => Boolean(rowInfo[r] && rowInfo[r].hidden);
    const count = (from, to, hidden) => {
      let n = 0;
      for (let i = from; i <= to; i++) if (!hidden(i)) n++;
      return n;
    };
    const covered = new Set();
    const spans = new Map();
    for (const m of sheet["!merges"] || []) {
      spans.set(`${m.s.r}:${m.s.c}`, { rows: count(m.s.r, m.e.r, hiddenRow), cols: count(m.s.c, m.e.c, hiddenCol) });
      for (let r = m.s.r; r <= m.e.r; r++) for (let c = m.s.c; c <= m.e.c; c++) if (r !== m.s.r || c !== m.s.c) covered.add(`${r}:${c}`);
    }
    const table = document.createElement("table");
    const colgroup = document.createElement("colgroup");
    const corner = document.createElement("col");
    corner.style.width = "40px";
    colgroup.append(corner);
    let width = 40;
    for (let c = range.s.c; c <= lastCol; c++) {
      if (hiddenCol(c)) continue;
      const px = Math.round(((colInfo[c] && colInfo[c].width) || colChars) * CHAR_PX);
      const col = document.createElement("col");
      col.style.width = `${px}px`;
      colgroup.append(col);
      width += px;
    }
    table.append(colgroup);
    table.style.width = `${width}px`;
    const head = table.createTHead().insertRow();
    head.append(document.createElement("th"));
    for (let c = range.s.c; c <= lastCol; c++) {
      if (hiddenCol(c)) continue;
      const th = document.createElement("th");
      th.textContent = columnName(c);
      head.append(th);
    }
    const body = table.createTBody();
    for (let r = range.s.r; r <= lastRow; r++) {
      if (hiddenRow(r)) continue;
      const row = body.insertRow();
      const rowPt = (rowInfo[r] && rowInfo[r].hpt) || layout.rowHeight;
      if (rowPt) row.style.height = `${Math.round(rowPt * ROW_PT_TO_PX)}px`;
      const th = document.createElement("th");
      th.textContent = String(r + 1);
      row.append(th);
      const cells = [];
      for (let c = range.s.c; c <= lastCol; c++) {
        if (hiddenCol(c) || covered.has(`${r}:${c}`)) continue;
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
        const xf = styles.CellXf && styles.CellXf[sheetFormats.get(address)];
        if (xf) formatCell(td, xf, styles, baseSize);
        const span = spans.get(`${r}:${c}`);
        if (span) {
          td.rowSpan = Math.max(span.rows, 1);
          td.colSpan = Math.max(span.cols, 1);
        }
        cells.push(td);
      }
      // Text that does not wrap runs on over empty cells to its right, as in Excel.
      cells.forEach((td, i) => {
        const next = cells[i + 1];
        const left = !td.style.textAlign || td.style.textAlign === "left";
        if (td.textContent && !("wrap" in td.dataset) && !("num" in td.dataset) && left && (!next || !next.textContent)) td.dataset.spill = "";
      });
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
  hideGridUnderSpills(wrap);
}

// Excel draws no grid line under text that runs on into empty cells.
function hideGridUnderSpills(wrap) {
  const under = [];
  for (const td of wrap.querySelectorAll("td[data-spill]")) {
    let over = td.scrollWidth - td.clientWidth;
    for (let next = td.nextElementSibling; next && over > 0 && !next.textContent; next = next.nextElementSibling) {
      under.push(next);
      over -= next.offsetWidth;
    }
  }
  for (const td of under) td.dataset.under = "";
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
      else if (kind === "sheet") await renderSheets(bytes);
      else throw new Error(`Flow cannot show ${name}.`);
    }
  } catch (e) {
    status(e && e.message ? e.message : `${name} could not be shown.`, true);
  }
  done();
}

main();
