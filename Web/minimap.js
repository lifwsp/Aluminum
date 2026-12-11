/*
 * Canvas minimap adapted from @replit/codemirror-minimap 0.5.2 (MIT;
 * Brady Madden <brady@repl.it>, Replit). See THIRD_PARTY_LICENSES.md.
 * Retains its right gutter, 2× backing canvas, scaled character drawing and
 * moving canvas window. CodeMirror's height map replaces the upstream
 * per-line state, parser, and constant-height indexing.
 */
import { BlockType, EditorView, ViewPlugin } from '@codemirror/view';
import './minimap.css';

const PixelMultiplier = 2;
const SizeRatio = 4;
const SCALE = 1 / (PixelMultiplier * SizeRatio);
const clamp = (n, low, high) => Math.max(low, Math.min(n, high));

function geometry(view, canvas) {
  const scroll = view.scrollDOM;
  const { scaleY } = view;
  const width = canvas.clientWidth;
  const height = canvas.clientHeight;
  const viewportHeight = scroll.clientHeight * scaleY;
  const maxScroll = Math.max(0, scroll.scrollHeight - scroll.clientHeight) * scaleY;
  const scrollY = clamp(scroll.scrollTop * scaleY, 0, maxScroll);
  // Height-map zero is the start of the first CM block, after any padding.
  const viewportTop = scroll.getBoundingClientRect().top + scroll.clientTop * scaleY - view.documentTop;
  const firstTop = viewportTop - scroll.scrollTop * scaleY;
  const totalHeight = Math.max(view.contentHeight, maxScroll + viewportHeight);
  const sliceTravel = Math.max(0, totalHeight - height / SCALE);
  const origin = firstTop + (maxScroll ? scrollY / maxScroll * sliceTravel : 0);
  return {
    width, height, scaleY, origin, viewportTop, viewportHeight, maxScroll,
    frameTop: (firstTop + scrollY - origin) * SCALE,
    frameHeight: viewportHeight * SCALE,
    frameTravel: (maxScroll - sliceTravel) * SCALE,
  };
}

function blankWidgets(view) {
  const blocks = new Set();
  const inline = new Map();
  for (const el of view.contentDOM.querySelectorAll('[data-minimap-blank]')) {
    const container = el.closest('[data-minimap-block]');
    // An inline image in a rendered table must not blank the whole table.
    if (container && container !== el) continue;
    const from = view.posAtDOM(el);
    const line = el.closest('.cm-line');
    if (!line) {
      blocks.add(from);
      continue;
    }
    const parent = el.parentNode;
    const to = view.posAtDOM(parent, Array.prototype.indexOf.call(parent.childNodes, el) + 1);
    if (to <= from) continue;
    const start = view.posAtDOM(line);
    if (!inline.has(start)) inline.set(start, []);
    inline.get(start).push({ from, to });
  }
  return { blocks, inline };
}

function drawSlice(view, g) {
  const { contentDOM } = view;
  const win = contentDOM.ownerDocument.defaultView;
  const style = win.getComputedStyle(contentDOM);
  const size = parseFloat(style.fontSize) || 16;
  const lineHeight = view.defaultLineHeight || size * 1.4;
  const charWidth = view.defaultCharacterWidth || size * 0.55;
  const columns = Math.max(1, Math.floor(contentDOM.clientWidth / charWidth));
  // Only read text that can plausibly fit in the canvas. No whole-line string
  // copies, even when a document consists of one enormous unbroken line.
  const glyphLimit = Math.max(1, Math.ceil(g.width / (size * SCALE * 0.2)));
  const wraps = /^(pre-wrap|break-spaces|normal)$/.test(style.whiteSpace);
  const font = `${style.fontStyle} ${style.fontWeight} ${size * SCALE}px ${style.fontFamily}`;
  const color = style.color;
  const { doc, tabSize } = view.state;
  const { blocks: blanks, inline } = blankWidgets(view);
  const rows = [];
  const low = Math.max(0, g.origin);
  const high = Math.min(view.contentHeight - view.documentPadding.top - view.documentPadding.bottom,
    g.origin + g.height / SCALE);
  if (low >= high) return { g, rows, font, color };

  const add = (from, to, top, height, hidden = []) => {
    const y = (top - g.origin) * SCALE;
    if (to <= from || top + height < low || top >= high) return;
    let text = '';
    let pos = from;
    for (const span of hidden) {
      if (span.to <= pos || span.from >= to) continue;
      text += doc.sliceString(pos, Math.max(pos, span.from));
      pos = Math.min(to, span.to);
    }
    text += doc.sliceString(pos, to);
    if (text) rows.push({ y, height: height * SCALE, text: text.replaceAll('\t', ' '.repeat(tabSize)) });
  };

  const drawBlock = block => {
    if (block.height <= 0 || block.bottom <= low || block.top >= high || block.widget?.minimapBlank) return;
    if (Array.isArray(block.type)) {
      for (const part of block.type) drawBlock(part);
    } else if (block.type === BlockType.Text) {
      const length = block.to - block.from;
      const hidden = inline.get(block.from);
      // In CM's height map a wrapped logical line is one text block. Split its
      // preview approximately by columns, but keep each row within its block.
      const count = wraps ? clamp(Math.round(block.height / lineHeight), 1, Math.max(1, Math.ceil(length / columns))) : 1;
      const step = Math.min(block.height / count, lineHeight);
      const stride = Math.max(columns, Math.ceil(length / count));
      const start = Math.max(0, Math.floor((low - block.top) / step));
      const end = Math.min(count, Math.ceil((high - block.top) / step));
      for (let row = start; row < end; row++) {
        const from = block.from + row * stride;
        add(from, Math.min(block.to, from + stride, from + glyphLimit), block.top + row * step, step, hidden);
      }
    } else if (!blanks.has(block.from) && block.to > block.from) {
      // For a replacement (e.g. YAML/table), fit its source rows inside the
      // replacement block rather than letting it displace subsequent text.
      const first = doc.lineAt(block.from).number;
      const last = doc.lineAt(block.to - 1).number;
      const step = block.height / (last - first + 1);
      // Don't rasterize more than one row per CSS pixel for a dense block.
      const skip = Math.max(1, Math.ceil(1 / (step * SCALE)));
      const start = Math.max(0, Math.floor((low - block.top) / step / skip) * skip);
      const end = Math.min(last - first + 1, Math.ceil((high - block.top) / step));
      for (let row = start; row < end; row += skip) {
        const line = doc.line(first + row);
        const from = Math.max(block.from, line.from);
        add(from, Math.min(block.to, line.to, from + glyphLimit), block.top + row * step, step);
      }
    }
  };

  // Height lookup seeds traversal. Positional lookups then advance one real
  // CM line block at a time (height queries alone may repeat approximate
  // offscreen blocks when wrapping is enabled).
  let block = view.lineBlockAtHeight(low);
  if (block.top > low || block.bottom <= low) {
    // Outside CM's measured viewport a height lookup may guess from the
    // average line length. Correct the guess without walking the skipped text.
    let left = 0, right = doc.length;
    while (left < right) {
      const pos = Math.floor((left + right) / 2);
      const next = view.lineBlockAt(pos);
      if (next.bottom <= low) left = pos + 1;
      else right = pos;
    }
    block = view.lineBlockAt(left);
  }
  while (block.top < high) {
    drawBlock(block);
    if (block.to >= doc.length) break;
    const next = view.lineBlockAt(block.to + 1);
    if (next.to <= block.to) break;
    block = next;
  }
  return { g, rows, font, color };
}

export const minimap = ViewPlugin.fromClass(class {
  constructor(view) {
    this.view = view;
    const doc = view.dom.ownerDocument;
    const gutter = this.gutter = doc.createElement('div');
    const canvas = this.canvas = doc.createElement('canvas');
    const frame = this.frame = doc.createElement('div');
    gutter.className = 'cm-minimap-gutter';
    gutter.setAttribute('aria-hidden', 'true');
    frame.className = 'cm-minimap-viewport';
    gutter.append(canvas, frame);
    view.scrollDOM.insertBefore(gutter, view.contentDOM.nextSibling);
    this.context = canvas.getContext('2d');
    this.scheduleDraw = () => this.measure();
    view.scrollDOM.addEventListener('scroll', this.scheduleDraw, { passive: true });
    this.colorScheme = doc.defaultView.matchMedia('(prefers-color-scheme: dark)');
    this.colorScheme.addEventListener('change', this.scheduleDraw);
    for (const type of ['pointerdown', 'pointermove', 'pointerup', 'pointercancel', 'lostpointercapture']) {
      gutter.addEventListener(type, this);
    }
    this.measure();
  }

  update(update) {
    if (update.geometryChanged || update.viewportChanged || update.selectionSet || update.transactions.length) this.measure();
  }

  measure() {
    if (!this.context) return;
    this.view.requestMeasure({
      key: this,
      read: view => {
        if (!this.gutter.isConnected) return null;
        const g = geometry(view, this.canvas);
        return g.width && g.height ? drawSlice(view, g) : null;
      },
      write: result => { if (result && this.gutter.isConnected) this.render(result); },
    });
  }

  render({ g, rows, font, color }) {
    const { canvas, context, frame } = this;
    const pixelRatio = Math.min(PixelMultiplier, canvas.ownerDocument.defaultView.devicePixelRatio || 1);
    const width = Math.round(g.width * pixelRatio);
    const height = Math.round(g.height * pixelRatio);
    if (canvas.width !== width) canvas.width = width;
    if (canvas.height !== height) canvas.height = height;
    context.setTransform(width / g.width, 0, 0, height / g.height, 0, 0);
    context.clearRect(0, 0, g.width, g.height);
    context.textBaseline = 'ideographic';
    context.fillStyle = color;
    context.font = font;
    context.globalAlpha = 0.72;
    for (const { y, height, text } of rows) {
      context.save();
      context.beginPath();
      context.rect(0, y, g.width, height);
      context.clip();
      context.fillText(text, 3, y + height);
      context.restore();
    }
    frame.style.height = `${g.frameHeight}px`;
    frame.style.transform = `translateY(${g.frameTop}px)`;
  }

  handleEvent(event) {
    const { gutter, view } = this;
    if (event.type === 'pointerdown') {
      if (event.button !== 0 || this.drag) return;
      event.preventDefault();
      const g = geometry(view, this.canvas);
      const rect = this.canvas.getBoundingClientRect();
      const y = (event.clientY - rect.top) / g.scaleY;
      if (event.target === this.frame) {
        if (g.frameTravel <= 0 || !g.maxScroll) return;
        gutter.setPointerCapture(event.pointerId);
        this.drag = { id: event.pointerId, offset: y - g.frameTop };
        gutter.dataset.dragging = '';
      } else {
        // Invert the canvas projection and center that document point.
        view.scrollDOM.scrollTop += (g.origin + y / SCALE - g.viewportTop - g.viewportHeight / 2) / g.scaleY;
      }
    } else if (event.pointerId === this.drag?.id) {
      if (event.type === 'pointermove') {
        const g = geometry(view, this.canvas);
        const y = (event.clientY - this.canvas.getBoundingClientRect().top) / g.scaleY;
        if (g.frameTravel > 0) {
          // Solve frameTop(scroll) == y - grabOffset, including the movement
          // of the document slice itself. The frame stays under the pointer.
          view.scrollDOM.scrollTop = clamp((y - this.drag.offset) / g.frameTravel, 0, 1) * g.maxScroll / g.scaleY;
        }
      } else {
        this.drag = null;
        delete gutter.dataset.dragging;
      }
    }
  }

  destroy() {
    this.view.scrollDOM.removeEventListener('scroll', this.scheduleDraw);
    this.colorScheme.removeEventListener('change', this.scheduleDraw);
    this.gutter.remove();
  }
}, {
  provide: () => EditorView.editorAttributes.of({ class: 'cm-has-minimap' }),
});
