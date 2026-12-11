import { StateField, Transaction } from '@codemirror/state';
import { syntaxTree } from '@codemirror/language';
import { Decoration, EditorView, ViewPlugin, WidgetType } from '@codemirror/view';
import { tags } from '@lezer/highlight';
import { isMap, isScalar, parseDocument } from 'yaml';

// Parse Wiki tokens before the standard Link/Image delimiters. In particular,
// the standard parser can then wrap a Wiki image in an ordinary Markdown Link.
export const previewMarkdown = {
  defineNodes: [
    { name: 'WikiLink', style: tags.link },
    { name: 'WikiEmbed', style: tags.link },
    { name: 'WikiMark', style: tags.processingInstruction },
    'WikiTarget',
  ],
  parseInline: [{
    name: 'AluminumWiki',
    before: 'Link',
    parse(cx, next, pos) {
      const embed = next === 33;
      if (!embed && (next !== 91 || cx.hasOpenLink)) return -1;
      const open = pos + Number(embed);
      if (cx.char(open) !== 91 || cx.char(open + 1) !== 91) return -1;
      const start = open + 2;
      let end = start;
      for (; end < cx.end; end++) {
        const ch = cx.char(end);
        if (ch === 10 || ch === 91) return -1;
        if (ch === 93) break;
      }
      if (end >= cx.end || cx.char(end + 1) !== 93 || !cx.slice(start, end).trim()) return -1;
      return cx.addElement(cx.elt(embed ? 'WikiEmbed' : 'WikiLink', pos, end + 2, [
        cx.elt('WikiMark', pos, start), cx.elt('WikiTarget', start, end), cx.elt('WikiMark', end, end + 2),
      ]));
    },
  }],
};

const IMAGE_EXT = /\.(?:avif|bmp|gif|heic|heif|ico|jpe?g|jpe|png|tiff?|webp)$/i;
const WEB_URL = /^(?:https?:)?\/\//i;
const OTHER_SCHEME = /^[A-Z][A-Z\d+.-]*:/i;
const FROM_LINK_NODES = new Set(['Link', 'Autolink', 'URL', 'WikiLink', 'WikiEmbed', 'Image']);
const CODE_BLOCKS = new Set(['FencedCode', 'CodeBlock', 'HTMLBlock']);
const CALLOUT = /^\[!([a-z0-9_-]+)\]([+-])?(?:[ \t]+|$)/i;
const HIDE = Decoration.replace({ inclusive: false });
const inlineStyle = {
  Emphasis: Decoration.mark({ class: 'al-em' }),
  StrongEmphasis: Decoration.mark({ class: 'al-strong' }),
  Strikethrough: Decoration.mark({ class: 'al-strike' }),
  InlineCode: Decoration.mark({ class: 'al-code-inline' }),
};
const punctuation = new Set(['EmphasisMark', 'StrikethroughMark', 'HeaderMark', 'QuoteMark', 'CodeMark', 'WikiMark']);
const rawText = (doc, node) => doc.sliceString(node.from, node.to);
const html = (doc, tag, className, text) => {
  const node = doc.createElement(tag);
  if (className) node.className = className;
  if (text != null) node.textContent = text;
  return node;
};

let entityDecoder;
function decodeEntities(text) {
  if (typeof document === 'undefined') return text;
  return text.replace(/&(?:#[0-9]{1,7}|#x[0-9a-f]{1,6}|[a-z][a-z0-9]{1,31});/gi, (entity) => {
    // Only the entity token (never arbitrary markup) reaches the HTML parser.
    entityDecoder ??= document.createElement('textarea');
    entityDecoder.innerHTML = entity;
    return entityDecoder.value;
  });
}

function unescapeMarkdown(text) {
  return decodeEntities(text.replace(/\\([!"#$%&'()*+,\-./:;<=>?@[\]\\^_`{|}~])/g, '$1'));
}

function normalizeLabel(text) {
  return unescapeMarkdown(text).trim().replace(/\s+/g, ' ').toUpperCase().toLowerCase();
}

function urlText(doc, node) {
  return unescapeMarkdown(rawText(doc, node).replace(/^<([\s\S]*)>$/, '$1')).trim();
}

function webTarget(target) {
  if (target.startsWith('//')) return `https:${target}`;
  if (/^www\./i.test(target)) return `https://${target}`;
  return target;
}

function route(target, allowWWW = false) {
  if (!target) return null;
  if (WEB_URL.test(target) || (allowWWW && /^www\./i.test(target))) {
    return { target: webTarget(target), kind: 'external' };
  }
  // Only HTTPS/HTTP URLs are handed to the browser. Other schemes aren't
  // local Markdown paths and must never be routed to the image handler.
  if (OTHER_SCHEME.test(target) || target.startsWith('/') || target.startsWith('~') || target.startsWith('#')) return null;
  return { target, kind: 'markdown' };
}

function referenceLinks(tree, doc) {
  const references = new Map();
  tree.iterate({ enter(node) {
    if (CODE_BLOCKS.has(node.name)) return false;
    if (node.name !== 'LinkReference') return;
    const label = node.node.getChild('LinkLabel');
    const url = node.node.getChild('URL');
    if (label && url) {
      const key = normalizeLabel(rawText(doc, label).slice(1, -1));
      if (!references.has(key)) references.set(key, urlText(doc, url));
    }
    return false;
  } });
  return references;
}

function linkShape(node, doc, references, inVault) {
  const { name, from, to } = node;
  if (name === 'WikiLink' || name === 'WikiEmbed') {
    const label = node.getChild('WikiTarget');
    const target = rawText(doc, label).trim();
    if (name === 'WikiEmbed' && IMAGE_EXT.test(target)) {
      return { from, to, labelFrom: label.from, labelTo: label.to, image: inVault, literal: !inVault,
        alt: target, link: inVault ? { target, kind: 'wiki' } : null };
    }
    // Unsupported embed/heading/alias syntax resolves as an ordinary note
    // link, with the entire label still shown as typed.
    return { from, to, labelFrom: label.from, labelTo: label.to,
      link: { target: target.split(/[|#]/, 1)[0].trim() || target, kind: 'wiki' } };
  }
  if (name === 'URL') {
    if (['Link', 'Image', 'Autolink', 'LinkReference'].includes(node.parent?.name)) return null;
    return { from, to, labelFrom: from, labelTo: to, link: route(urlText(doc, node), true) };
  }
  const url = node.getChild('URL');
  if (name === 'Autolink') {
    if (!url) return null;
    const target = urlText(doc, url);
    return { from, to, labelFrom: url.from, labelTo: url.to, link: WEB_URL.test(target) ? route(target) : null };
  }
  const [open, close] = node.getChildren('LinkMark');
  if (!open || !close) return null;
  const labelFrom = open.to, labelTo = close.from;
  const label = doc.sliceString(labelFrom, labelTo);
  const explicitLabel = node.getChild('LinkLabel');
  const key = explicitLabel && explicitLabel.to > explicitLabel.from + 2
    ? rawText(doc, explicitLabel).slice(1, -1) : label;
  const target = url ? urlText(doc, url) : references.get(normalizeLabel(key));
  if (!target) return null;
  const link = route(target);
  if (name === 'Image') {
    return { from, to, labelFrom, labelTo, image: Boolean(link && (link.kind === 'external' || IMAGE_EXT.test(target.split('#', 1)[0]))),
      literal: true, alt: unescapeMarkdown(label), link };
  }
  return { from, to, labelFrom, labelTo, link };
}

function frontmatter(doc) {
  if (!/^---[ \t]*$/.test(doc.line(1).text)) return null;
  let last = 2;
  while (last <= doc.lines && !/^(?:---|\.\.\.)[ \t]*$/.test(doc.line(last).text)) last++;
  if (last > doc.lines) return null;
  const from = doc.line(1).from, to = doc.line(last).to;
  const start = doc.line(1).to + 1;
  const yaml = doc.sliceString(start, doc.line(last).from);
  try {
    const { contents, errors } = parseDocument(yaml, { prettyErrors: false });
    if (errors.length || (contents && !isMap(contents))) return { from, to, rows: null };
    const stringify = (value) => {
      if (!value) return '';
      if (isScalar(value)) return value.value == null ? 'null' : String(value.value);
      if (value.range) return yaml.slice(value.range[0], value.range[1]).trim();
      return String(value);
    };
    return { from, to, rows: contents?.items.map(({ key, value }) => [stringify(key), stringify(value)]) ?? [] };
  } catch {
    return { from, to, rows: null };
  }
}

function addLinkAttributes(element, link) {
  element.classList.add('al-link');
  element.dataset.alLinkKind = link.kind;
  element.dataset.alLinkTarget = link.target;
  return element;
}

function linkMark(link) {
  return Decoration.mark({ class: 'al-link', attributes: {
    'data-al-link-kind': link.kind, 'data-al-link-target': link.target,
  } });
}

function linkEvents({ send, id }) {
  const findLink = (event, view) => {
    if (!event.metaKey || event.button !== 0) return null;
    const hit = event.target?.closest?.('[data-al-link-kind], [data-al-local-image]');
    return hit && view.contentDOM.contains(hit) && hit.dataset.alLinkKind ? hit : null;
  };
  return [ViewPlugin.fromClass(class {
    constructor(view) {
      const win = view.dom.ownerDocument.defaultView;
      const set = (on) => view.dom.classList.toggle('al-command', on);
      const key = (event) => set(event.metaKey);
      const clear = () => set(false);
      this.cleanup = () => {
        win.removeEventListener('keydown', key);
        win.removeEventListener('keyup', key);
        win.removeEventListener('blur', clear);
        view.dom.removeEventListener('mousemove', key);
        clear();
      };
      win.addEventListener('keydown', key);
      win.addEventListener('keyup', key);
      win.addEventListener('blur', clear);
      view.dom.addEventListener('mousemove', key);
    }
    destroy() { this.cleanup(); }
  }), EditorView.domEventHandlers({
    mousedown(event, view) {
      if (!findLink(event, view)) return false;
      event.preventDefault(); // Don't move the selection or reveal source before click.
      return true;
    },
    click(event, view) {
      const hit = findLink(event, view);
      if (!hit) return false;
      event.preventDefault();
      send({ type: 'link', id, target: hit.dataset.alLinkTarget, kind: hit.dataset.alLinkKind });
      return true;
    },
  })];
}

function activeLines(state) {
  const { doc, selection } = state;
  const lines = selection.ranges.map(({ from, to }) => ({ from: doc.lineAt(from).from, to: doc.lineAt(to).to }));
  return (from, to = from) => lines.some((line) => line.from <= to && line.to >= from);
}

function editWidget(view, root, offset = 0) {
  view.dispatch({ selection: { anchor: view.posAtDOM(root) + offset }, scrollIntoView: true });
  view.focus();
}

function attachBlockEditing(view, root) {
  // Table cells remain noneditable; a regular click places the editor's
  // actual cursor at the corresponding source row, or cell when available.
  root.addEventListener('mousedown', (event) => {
    if (event.button === 0) event.preventDefault();
  });
  root.addEventListener('click', (event) => {
    if (event.button !== 0 || (event.metaKey && event.target.closest('[data-al-link-kind]')) ||
        event.target.closest('[data-al-local-image]')) return;
    const cell = event.target.closest('[data-al-edit-offset]');
    editWidget(view, root, Number(cell?.dataset.alEditOffset ?? 0));
  });
}

let imageVisit = 0;
const liveImages = new WeakMap();
const holders = new WeakMap();

function imageRuntime(settings) {
  const ratios = new Map(); // Only scalar geometry survives eviction of a decoded image.
  const key = (link) => `${link.kind}\0${link.target}`;
  function remember(link, size) {
    const id = key(link);
    ratios.delete(id);
    ratios.set(id, size);
    if (ratios.size > 2048) ratios.delete(ratios.keys().next().value);
  }
  return { size: (link) => ratios.get(key(link)), remember, id: settings.id };
}

function imageObserver(runtime, view) {
  const active = new Map();
  const acquire = (node, record) => {
    const doc = node.ownerDocument;
    if (record.img || !node.isConnected || doc.hidden) return;
    const img = record.img = html(doc, 'img', 'al-image-bitmap');
    img.alt = record.alt;
    img.draggable = false;
    img.decoding = 'async';
    img.onload = () => {
      if (record.img !== img || !img.naturalWidth || !img.naturalHeight) return;
      runtime.remember(record.link, { width: img.naturalWidth, height: img.naturalHeight });
      applyImageSize(node, runtime.size(record.link));
      node.dataset.alImageStatus = 'ready';
      view.requestMeasure();
    };
    img.onerror = () => {
      if (record.img !== img) return;
      release(record);
      node.dataset.alImageStatus = 'error';
    };
    node.dataset.alImageStatus = 'loading';
    node.append(img);
    const { kind, target } = record.link;
    img.src = `aluminum-image://image/${encodeURIComponent(runtime.id)}?kind=${kind}&target=${encodeURIComponent(target)}&visit=${++imageVisit}`;
  };
  const release = (record) => {
    if (!record.img) return;
    record.img.onload = record.img.onerror = null;
    record.img.removeAttribute('src');
    record.img.remove();
    record.img = null;
  };
  const entries = (changes) => {
    for (const entry of changes) {
      const record = active.get(entry.target);
      if (!record) continue;
      record.intersecting = entry.isIntersecting && entry.intersectionRect.width > 0 && entry.intersectionRect.height > 0;
      if (record.intersecting) acquire(entry.target, record);
      else {
        release(record);
        entry.target.dataset.alImageStatus = 'idle';
      }
    }
  };
  // Use the actual document viewport; the editor scroll container is then
  // automatically part of the clipping chain. No prefetch/root margin.
  const doc = view.dom.ownerDocument;
  const observer = new doc.defaultView.IntersectionObserver(entries, { threshold: [0, Number.EPSILON] });
  const visibility = () => {
    for (const [node, record] of active) {
      if (doc.hidden) { release(record); node.dataset.alImageStatus = 'idle'; }
      else if (record.intersecting) {
        // Re-observe rather than trust an intersection sampled before hiding.
        observer.unobserve(node);
        observer.observe(node);
      }
    }
  };
  doc.addEventListener('visibilitychange', visibility);
  return {
    observe(node, link, alt) {
      active.set(node, { link, alt, img: null, intersecting: false });
      observer.observe(node);
    },
    forget(node) {
      observer.unobserve(node);
      const record = active.get(node);
      if (record) release(record);
      active.delete(node);
    },
    destroy() {
      observer.disconnect();
      doc.removeEventListener('visibilitychange', visibility);
      for (const record of active.values()) release(record);
      active.clear();
    },
  };
}

function applyImageSize(node, size) {
  if (!size) return;
  node.style.setProperty('--al-image-ratio', `${size.width} / ${size.height}`);
  node.style.setProperty('--al-image-width', `${size.width}px`);
}

function imageDOM(view, runtime, { link, alt }, block) {
  const doc = view.dom.ownerDocument;
  const external = link.kind === 'external';
  const node = html(doc, block ? 'div' : 'span', `al-image${external ? ' al-image-external' : ' al-image-local'}`);
  if (block) node.dataset.minimapBlock = 'image';
  node.dataset.minimapBlank = '';
  if (external) {
    node.append(html(doc, 'span', 'al-external-label', '🌐 外部画像'));
    if (alt) node.title = alt;
    addLinkAttributes(node, link);
  } else {
    node.dataset.alLocalImage = '';
    node.dataset.alImageStatus = 'idle';
    const label = html(doc, 'span', 'al-image-label', alt || 'ローカル画像');
    node.append(label);
    applyImageSize(node, runtime.size(link));
    let observer = liveImages.get(view);
    if (!observer) liveImages.set(view, observer = imageObserver(runtime, view));
    holders.set(node, observer);
    observer.observe(node, link, alt);
  }
  return node;
}

function releaseImages(root) {
  const release = (node) => {
    holders.get(node)?.forget(node);
    holders.delete(node);
  };
  release(root);
  root.querySelectorAll('[data-al-local-image]').forEach(release);
}

class ImageWidget extends WidgetType {
  minimapBlank = true;
  minimapBlock = 'image';
  constructor(runtime, shape, block) { super(); this.runtime = runtime; this.shape = shape; this.block = block; }
  eq(other) {
    const a = this.shape, b = other.shape;
    return this.runtime === other.runtime && this.block === other.block && a.alt === b.alt &&
      a.link.kind === b.link.kind && a.link.target === b.link.target;
  }
  get estimatedHeight() {
    if (this.shape.link.kind === 'external') return this.block ? 36 : -1;
    const size = this.runtime.size(this.shape.link);
    return size?.height ?? (this.block ? 337 : 112);
  }
  toDOM(view) {
    const root = imageDOM(view, this.runtime, this.shape, this.block);
    if (this.shape.link.kind !== 'external') root.addEventListener('mousedown', (e) => e.preventDefault());
    return root;
  }
  ignoreEvent(event) { return this.shape.link.kind !== 'external' || !/^(click|mousedown)$/.test(event.type); }
  destroy(dom) { releaseImages(dom); }
}

class TaskWidget extends WidgetType {
  constructor(checked) { super(); this.checked = checked; }
  eq(other) { return this.checked === other.checked; }
  toDOM(view) {
    const node = html(view.dom.ownerDocument, 'input', 'al-task');
    node.type = 'checkbox';
    node.checked = this.checked;
    node.setAttribute('aria-label', this.checked ? 'タスクを未完了にする' : 'タスクを完了する');
    node.addEventListener('mousedown', (e) => e.preventDefault());
    node.addEventListener('click', (event) => {
      if (view.state.readOnly) { event.preventDefault(); return; }
      const from = view.posAtDOM(node);
      if (!/^\[[ xX]\]$/.test(view.state.sliceDoc(from, from + 3))) return;
      view.dispatch({ changes: { from: from + 1, to: from + 2, insert: node.checked ? 'x' : ' ' },
        annotations: Transaction.userEvent.of('input') });
    });
    return node;
  }
}

class TextWidget extends WidgetType {
  constructor(className, text) { super(); this.className = className; this.text = text; }
  eq(other) { return this.className === other.className && this.text === other.text; }
  toDOM(view) { return html(view.dom.ownerDocument, 'span', this.className, this.text); }
  ignoreEvent() { return false; }
}

function appendInline(parent, node, doc, references, settings, view, absoluteFrom, absoluteTo) {
  const cmDoc = view.state.doc;
  const appendText = (text) => parent.append(doc.createTextNode(text));
  let cursor = absoluteFrom;
  for (let child = node.firstChild; child; child = child.nextSibling) {
    if (child.to <= absoluteFrom || child.from >= absoluteTo) continue;
    if (child.from > cursor) appendText(unescapeMarkdown(cmDoc.sliceString(cursor, child.from)));
    const styles = { StrongEmphasis: 'strong', Emphasis: 'em', Strikethrough: 'del' };
    const name = child.name;
    if (name in styles) {
      const element = html(doc, styles[name]);
      appendInline(element, child, doc, references, settings, view, child.from, child.to);
      parent.append(element);
    } else if (name === 'InlineCode') {
      const marks = child.getChildren('CodeMark');
      // GFM consumes an escaped pipe inside a table cell, including in code spans.
      const text = cmDoc.sliceString(marks[0]?.to ?? child.from, marks[1]?.from ?? child.to).replace(/\\\|/g, '|').replace(/\n/g, ' ');
      parent.append(html(doc, 'code', 'al-code-inline', /^ .+ $/.test(text) && /[^ ]/.test(text) ? text.slice(1, -1) : text));
    } else if (FROM_LINK_NODES.has(name)) {
      const shape = linkShape(child, cmDoc, references, settings.inVault);
      if (shape?.image) parent.append(imageDOM(view, settings.runtime, shape, false));
      else if (shape && !shape.literal) {
        const span = html(doc, 'span');
        if (shape.link) addLinkAttributes(span, shape.link);
        if (shape.labelFrom === child.from && shape.labelTo === child.to) span.textContent = rawText(cmDoc, child);
        else appendInline(span, child, doc, references, settings, view, shape.labelFrom, shape.labelTo);
        parent.append(span);
      } else appendText(rawText(cmDoc, child));
    } else if (name === 'Escape' || name === 'Entity') appendText(unescapeMarkdown(rawText(cmDoc, child)));
    else if (!punctuation.has(name)) appendText(rawText(cmDoc, child));
    cursor = child.to;
  }
  if (cursor < absoluteTo) appendText(unescapeMarkdown(cmDoc.sliceString(cursor, absoluteTo)));
}

function parseTable(node, doc) {
  const header = node.getChild('TableHeader'), divider = node.getChild('TableDelimiter');
  if (!header || !divider) return null;
  const pieces = rawText(doc, divider).trim().replace(/^\||\|$/g, '').split('|').map((part) => part.trim());
  const align = pieces.map((part) => part.endsWith(':') ? (part.startsWith(':') ? 'center' : 'right') : 'left');
  return { header, rows: node.getChildren('TableRow'), align };
}

function tableCells(row) {
  const cells = [];
  let delimiter = null, previous = null;
  for (let child = row.firstChild; child; child = child.nextSibling) {
    if (child.name === 'TableCell') { cells.push(child); previous = child; }
    else if (child.name === 'TableDelimiter') {
      if (previous?.name === 'TableDelimiter') cells.push({ from: delimiter.to, to: delimiter.to });
      delimiter = previous = child;
    }
  }
  return cells;
}

class TableWidget extends WidgetType {
  minimapBlock = 'table';
  constructor(table, from, text, settings, references) {
    super(); this.table = table; this.from = from; this.text = text; this.settings = settings; this.references = references;
  }
  eq(other) { return this.text === other.text && this.references === other.references && this.settings === other.settings; }
  get estimatedHeight() { return 18 + 34 * (1 + this.table.rows.length); }
  toDOM(view) {
    const doc = view.dom.ownerDocument;
    const root = html(doc, 'div', 'al-table al-preview-block');
    root.dataset.minimapBlock = this.minimapBlock;
    const table = html(doc, 'table');
    const { header, rows, align } = this.table;
    // Equal widgets may move after an edit. When CM creates a new DOM node,
    // it supplies the widget for the current document and thus current offsets.
    const makeRow = (node, isHeader) => {
      const row = html(doc, 'tr');
      row.dataset.alEditOffset = node.from - this.from;
      const cells = tableCells(node);
      for (let index = 0; index < align.length; index++) {
        const cell = html(doc, isHeader ? 'th' : 'td');
        if (isHeader) cell.scope = 'col';
        cell.style.textAlign = align[index];
        const source = cells[index];
        if (source) {
          cell.dataset.alEditOffset = source.from - this.from;
          appendInline(cell, source, doc, this.references, this.settings, view, source.from, source.to);
        }
        row.append(cell);
      }
      return row;
    };
    const head = html(doc, 'thead'); head.append(makeRow(header, true));
    const body = html(doc, 'tbody');
    for (const row of rows) body.append(makeRow(row, false));
    table.append(head, body);
    root.append(table);
    attachBlockEditing(view, root);
    return root;
  }
  ignoreEvent(event) { return !/^(click|mousedown)$/.test(event.type); }
  destroy(dom) { releaseImages(dom); }
}

class PropertiesWidget extends WidgetType {
  minimapBlock = 'properties';
  constructor(rows, text) { super(); this.rows = rows; this.text = text; }
  eq(other) { return this.text === other.text; }
  get estimatedHeight() { return 38 + 32 * this.rows.length; }
  toDOM(view) {
    const doc = view.dom.ownerDocument;
    const root = html(doc, 'div', 'al-properties al-preview-block');
    root.dataset.minimapBlock = this.minimapBlock;
    root.append(html(doc, 'div', 'al-properties-title', 'プロパティ'));
    const table = html(doc, 'table');
    const body = html(doc, 'tbody');
    for (const [name, value] of this.rows) {
      const row = html(doc, 'tr');
      const key = html(doc, 'th', '', name); key.scope = 'row';
      row.append(key, html(doc, 'td', '', value));
      body.append(row);
    }
    table.append(body);
    root.append(table);
    attachBlockEditing(view, root);
    return root;
  }
}

function standaloneImage(node, doc, refs, settings) {
  // Whitespace and quote marks may surround a block. An enclosing Markdown
  // link must contain only the image; its URL mustn't hijack the local bitmap.
  let inner = node;
  if (node.name === 'Link') {
    const [open, close] = node.getChildren('LinkMark');
    const child = open?.nextSibling;
    if (!child || !close || !['WikiEmbed', 'Image'].includes(child.name) || child.to > close.from ||
        doc.sliceString(open.to, child.from).trim() || doc.sliceString(child.to, close.from).trim()) return null;
    inner = child;
  }
  const shape = linkShape(inner, doc, refs, settings.inVault);
  if (!shape?.image) return null;
  const first = doc.lineAt(node.from), last = doc.lineAt(node.to);
  if (first.from !== last.from || !/^(?:[ \t]*>[ \t]*)*[ \t]*$/.test(doc.sliceString(first.from, node.from)) ||
      doc.sliceString(node.to, last.to).trim()) return null;
  return { shape, from: first.from, to: last.to };
}

function blockRanges(state, tree, props, refs, settings) {
  const { doc } = state;
  const ranges = [];
  const add = (from, to, widget) => ranges.push(Decoration.replace({ widget, block: true, inclusive: false }).range(from, to));
  if (props?.rows) add(props.from, props.to, new PropertiesWidget(props.rows, doc.sliceString(props.from, props.to)));
  tree.iterate({ enter(node) {
    if (CODE_BLOCKS.has(node.name) || (props && node.from < props.to && node.to <= props.to && node.name !== 'Document')) return false;
    if (node.name === 'Table') {
      const table = parseTable(node.node, doc);
      const from = doc.lineAt(node.from).from, to = doc.lineAt(node.to).to;
      if (table) add(from, to, new TableWidget(table, from, doc.sliceString(from, to), settings, refs));
      return false;
    }
    if (!['Link', 'WikiEmbed', 'Image'].includes(node.name)) return;
    const image = standaloneImage(node.node, doc, refs, settings);
    if (image) add(image.from, image.to, new ImageWidget(settings.runtime, image.shape, true));
    return false;
  } });
  return ranges.sort((a, b) => a.from - b.from);
}

function visibleBlocks(state, ranges) {
  const active = activeLines(state);
  return Decoration.set(ranges.filter((range) => !active(range.from, range.to)));
}

function documentAnalysis(settings, live) {
  const analyze = (state, tree, props, previousRefs) => {
    const next = referenceLinks(tree, state.doc);
    const refs = previousRefs && previousRefs.size === next.size && [...next].every(([k, v]) => previousRefs.get(k) === v)
      ? previousRefs : next;
    const blocks = live ? blockRanges(state, tree, props, refs, settings) : [];
    return { tree, props, refs, blocks, decorations: live ? visibleBlocks(state, blocks) : Decoration.none };
  };
  return StateField.define({
    create: (state) => analyze(state, syntaxTree(state), frontmatter(state.doc)),
    update(value, tr) {
      const tree = syntaxTree(tr.state);
      if (tr.docChanged || tree !== value.tree) {
        // The document model is separate from the visual widgets. Navigation
        // or scrolling never reparses YAML or scans link definitions again.
        const props = !tr.docChanged || (value.props && !tr.changes.touchesRange(0, value.props.to))
          ? value.props : frontmatter(tr.state.doc);
        return analyze(tr.state, tree, props, value.refs);
      }
      return live && tr.selection ? { ...value, decorations: visibleBlocks(tr.state, value.blocks) } : value;
    },
    provide: (field) => live ? EditorView.decorations.from(field, (value) => value.decorations) : [],
  });
}

function inlineDecorations(view, analysis, settings, live) {
  const { state, visibleRanges } = view;
  const { doc } = state;
  const { tree, props, refs, decorations } = state.field(analysis);
  const active = activeLines(state);
  const ranges = [];
  const visited = new Set();
  const rows = new Map();
  const conceal = (from, to) => {
    if (from < to && doc.lineAt(from).to >= to && !active(from, to)) ranges.push(HIDE.range(from, to));
  };
  const mark = (deco, from, to) => {
    if (from < to) ranges.push(deco.range(from, to));
  };
  const lineClass = (from, name) => {
    const line = doc.lineAt(from);
    if (!rows.has(line.from)) rows.set(line.from, new Set());
    rows.get(line.from).add(name);
  };
  const visibleLines = (node, f) => {
    for (const visible of visibleRanges) {
      const start = Math.max(visible.from, node.from), end = Math.min(visible.to, node.to);
      if (start > end) continue;
      for (let n = doc.lineAt(start).number, last = doc.lineAt(end).number; n <= last; n++) f(doc.line(n));
    }
  };
  const concealedByBlock = (node) => {
    let hidden = false;
    decorations.between(node.from, node.to, (from, to) => {
      if (node.from >= from && node.to <= to) hidden = true;
    });
    return hidden;
  };
  const walk = (ref) => {
    const { name, from, to } = ref;
    const node = ref.node;
    if (name === 'Document') return;
    if ((props && from < props.to && to <= props.to) || (live && concealedByBlock(ref))) return false;
    const id = `${name}:${from}:${to}`;
    if (visited.has(id)) return;
    visited.add(id);
    if (CODE_BLOCKS.has(name)) {
      if (live && name !== 'HTMLBlock') {
        visibleLines(node, (line) => lineClass(line.from, 'al-code-line'));
        if (name === 'FencedCode') {
          for (const boundary of node.getChildren('CodeMark')) {
            const line = doc.lineAt(boundary.from);
            lineClass(line.from, boundary.from === node.firstChild.from ? 'al-code-start' : 'al-code-end');
            if (!active(line.from, line.to)) {
              const info = node.getChild('CodeInfo');
              if (boundary.from === node.firstChild.from && info) {
                const lang = rawText(doc, info).trim().split(/\s+/, 1)[0];
                const widget = new TextWidget('al-code-language', lang);
                ranges.push(Decoration.replace({ widget }).range(boundary.from, line.to));
              } else {
                conceal(boundary.from, line.to);
                lineClass(line.from, 'al-quiet-line');
              }
            }
          }
        }
      }
      return false;
    }
    if (live && inlineStyle[name]) mark(inlineStyle[name], from, to);
    if (FROM_LINK_NODES.has(name)) {
      const shape = linkShape(node, doc, refs, settings.inVault);
      if (!shape) return;
      if (shape.image) {
        if (live && !active(from, to) && doc.lineAt(from).to >= to) {
          ranges.push(Decoration.replace({ widget: new ImageWidget(settings.runtime, shape, false) }).range(from, to));
        } else if (shape.link.kind === 'external') mark(linkMark(shape.link), from, to);
        return false;
      }
      if (shape.literal) return false;
      if (shape.link) {
        // The full source range remains clickable on active lines and in
        // source mode. Hidden brackets have no rendered target elsewhere.
        mark(linkMark(shape.link), from, to);
      }
      if (live && (shape.link || name === 'Autolink')) {
        conceal(from, shape.labelFrom);
        conceal(shape.labelTo, to);
      }
      if (name === 'WikiLink' || name === 'WikiEmbed' || name === 'Autolink' || name === 'URL') return false;
    }
    if (!live) return;
    if (punctuation.has(name)) {
      let end = to;
      if (name === 'HeaderMark' || name === 'QuoteMark') {
        const line = doc.lineAt(from);
        if (name === 'QuoteMark' || from === node.parent?.from) {
          while (end < line.to && /[ \t]/.test(doc.sliceString(end, end + 1))) end++;
        }
        if (name === 'HeaderMark' && node.parent?.name.startsWith('Setext')) lineClass(line.from, 'al-quiet-line');
      }
      conceal(from, end);
    }
    const heading = /^(?:ATX|Setext)Heading([1-6])$/.exec(name);
    if (heading) lineClass(from, `al-heading-${heading[1]}`);
    if (name === 'HorizontalRule') {
      lineClass(from, 'al-rule');
      if (!active(from, to)) {
        conceal(from, to);
        lineClass(from, 'al-rule-rendered');
      }
    }
    if (name === 'ListMark' && !active(from, to) && node.parent?.parent?.name === 'BulletList') {
      if (node.parent.getChild('Task')) conceal(from, to);
      else ranges.push(Decoration.replace({ widget: new TextWidget('al-list-marker', '•') }).range(from, to));
    }
    if (name === 'TaskMarker') {
      // Keep the original marker on the active line, with an adjacent working
      // control. On other lines replace the marker with the same control.
      const widget = new TaskWidget(/x/i.test(rawText(doc, node)));
      ranges.push(active(from, to) ? Decoration.widget({ widget, side: -1 }).range(from)
        : Decoration.replace({ widget }).range(from, to));
      return false;
    }
    if (name === 'Blockquote') {
      const first = doc.lineAt(from);
      const quoteMark = node.getChild('QuoteMark');
      let start = quoteMark?.to ?? from;
      while (start < first.to && /[ \t]/.test(doc.sliceString(start, start + 1))) start++;
      const text = doc.sliceString(start, first.to);
      const callout = CALLOUT.exec(text);
      const kind = callout?.[1].toLowerCase();
      visibleLines(node, (line) => {
        lineClass(line.from, 'al-quote');
        if (!callout) return;
        lineClass(line.from, 'al-callout');
        if (/^(warning|caution|important|failure|danger|bug)$/.test(kind)) lineClass(line.from, 'al-callout-warn');
        else if (/^(tip|success|check|done)$/.test(kind)) lineClass(line.from, 'al-callout-tip');
        if (line.from === first.from) lineClass(line.from, 'al-callout-start');
        if (line.to >= to) lineClass(line.from, 'al-callout-end');
      });
      if (callout && !active(first.from, first.to)) {
        const end = start + callout[0].length;
        if (text.slice(callout[0].length).trim()) conceal(start, end);
        else {
          const label = `${kind.slice(0, 1).toUpperCase()}${kind.slice(1)}`;
          ranges.push(Decoration.replace({ widget: new TextWidget('al-callout-label', label) }).range(start, end));
        }
      }
    }
  };
  for (const { from, to } of visibleRanges) tree.iterate({ from, to, enter: walk });
  for (const [from, classes] of rows) ranges.push(Decoration.line({ class: [...classes].join(' ') }).range(from));
  return Decoration.set(ranges, true);
}

function viewDecorations(analysis, settings, live) {
  return ViewPlugin.fromClass(class {
    constructor(view) { this.decorations = inlineDecorations(view, analysis, settings, live); }
    update(update) {
      if (update.viewportChanged || update.selectionSet || update.startState.field(analysis) !== update.state.field(analysis)) {
        this.decorations = inlineDecorations(update.view, analysis, settings, live);
      }
    }
  }, { decorations: (value) => value.decorations });
}

const imageLifecycle = ViewPlugin.fromClass(class {
  constructor(view) { this.view = view; }
  destroy() {
    liveImages.get(this.view)?.destroy();
    liveImages.delete(this.view);
  }
});

/** Add in live mode only; pair with previewMarkdown in the configured parser. */
export function preview({ send, id, inVault }) {
  const settings = { send, id, inVault };
  settings.runtime = imageRuntime(settings);
  const analysis = documentAnalysis(settings, true);
  return [analysis, viewDecorations(analysis, settings, true), imageLifecycle, linkEvents(settings)];
}

/** Add instead of preview in source mode. This never creates image widgets. */
export function sourceLinks({ send, id, inVault }) {
  const settings = { send, id, inVault };
  const analysis = documentAnalysis(settings, false);
  return [analysis, viewDecorations(analysis, settings, false), linkEvents(settings)];
}
