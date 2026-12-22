// Runs in an isolated content world; page scripts are disabled. All positions are (block, UTF-16 offset) pairs that
// match ReaderCore's TextBlock. Swift owns scrolling: functions here only measure, in document coordinates.
(() => {
  'use strict';
  let cfg = { paged: true, width: 0, height: 0, margin: 20 };
  const $ = (n) => document.querySelector(`[data-b="${n}"]`);
  const blocks = () => document.querySelectorAll('[data-b]');

  function* units(el) {
    const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      if (n.nodeType === Node.TEXT_NODE) yield { node: n, length: n.data.length };
      else if (n.localName === 'br') yield { node: n, length: 1 };
    }
  }

  function boundary(el, offset) {
    let rest = offset, last = null;
    for (const u of units(el)) {
      if (rest < u.length || (rest === u.length && u.node.nodeType === Node.TEXT_NODE)) {
        if (u.node.nodeType === Node.TEXT_NODE) return [u.node, rest];
        return [u.node.parentNode, Array.prototype.indexOf.call(u.node.parentNode.childNodes, u.node)];
      }
      rest -= u.length;
      last = u;
    }
    if (!last) return [el, 0];
    return last.node.nodeType === Node.TEXT_NODE
      ? [last.node, last.length]
      : [last.node.parentNode, Array.prototype.indexOf.call(last.node.parentNode.childNodes, last.node) + 1];
  }

  function makeRange(b1, o1, b2, o2) {
    const a = $(b1), b = $(b2);
    if (!a || !b) return null;
    const r = document.createRange();
    r.setStart(...boundary(a, o1));
    r.setEnd(...boundary(b, o2));
    return r;
  }

  const lengthOf = (el) => { let n = 0; for (const u of units(el)) n += u.length; return n; };

  // Offset of a DOM point within its block.
  function offsetIn(el, node, nodeOffset) {
    const r = document.createRange();
    r.selectNodeContents(el);
    r.setEnd(node, nodeOffset);
    const f = r.cloneContents();
    return f.textContent.length + f.querySelectorAll('br').length;
  }

  // Leading edge along the reading axis, in document coordinates; null if not rendered.
  function edge(rect) {
    if (!rect || (rect.width === 0 && rect.height === 0)) return null;
    return cfg.paged ? rect.left + scrollX : rect.bottom + scrollY;
  }

  function charEdge(el, offset, total) {
    for (let o = offset; o < Math.min(total, offset + 40); o++) {
      const r = document.createRange();
      r.setStart(...boundary(el, o));
      r.setEnd(...boundary(el, o + 1));
      const rects = r.getClientRects();
      const e = edge(rects[rects.length - 1]);
      if (e !== null) return e;
    }
    return null;
  }

  // First (block, offset) at or after `start` on the reading axis.
  function locate(start) {
    const all = blocks();
    if (!all.length) return { block: 0, offset: 0 };
    let lo = 0, hi = all.length - 1;
    while (lo < hi) {  // first block whose end lies past start
      const mid = (lo + hi) >> 1;
      const rects = all[mid].getClientRects();
      const e = edge(rects[rects.length - 1]);
      if (e === null || e >= start - 1 + (cfg.paged ? 0 : 2)) hi = mid; else lo = mid + 1;
    }
    const el = all[lo], total = lengthOf(el);
    let a = 0, b = total;
    while (a < b) {
      const mid = (a + b) >> 1;
      const e = charEdge(el, mid, total);
      if (e === null || e >= start - 1 + (cfg.paged ? 0 : 2)) b = mid; else a = mid + 1;
    }
    return { block: Number(el.dataset.b), offset: a >= total ? 0 : a };
  }

  // Document coordinate to scroll to so that the position is visible.
  function position(block, offset) {
    let el = $(block);
    if (!el) return 0;
    const total = lengthOf(el), r = document.createRange();
    const o = Math.min(offset, Math.max(0, total - 1));
    r.setStart(...boundary(el, o));
    r.setEnd(...boundary(el, Math.min(total, o + 1)));
    const rects = r.getClientRects();
    const rect = rects[0] || el.getBoundingClientRect();
    return cfg.paged
      ? Math.floor((rect.left + scrollX + 1) / cfg.width) * cfg.width
      : Math.max(0, rect.top + scrollY - (offset > 0 ? 8 : cfg.topInset || 24));
  }

  function extent() {
    const s = document.scrollingElement;
    if (!cfg.paged) return s.scrollHeight;
    // Measure real content: an overflowing last column would otherwise round up to a blank page.
    let right = 0;
    for (const el of [...document.body.children].slice(-3)) {
      for (const r of el.getClientRects()) right = Math.max(right, r.right + scrollX);
    }
    return Math.max(1, Math.ceil((right - 1) / cfg.width)) * cfg.width;
  }

  // Publishers set body text anywhere from 0.6 to 1.5 rem. Scale so that the bulk of the text gets the chosen size.
  function normalizeFontSize() {
    const root = document.documentElement;
    root.style.removeProperty('font-size');
    const base = parseFloat(getComputedStyle(root).fontSize);
    const lengths = new Map();
    let total = 0;
    for (const el of [...blocks()].slice(0, 300)) {
      if (/^h[1-6]$/.test(el.localName)) continue;
      const size = parseFloat(getComputedStyle(el).fontSize), n = el.textContent.length;
      lengths.set(size, (lengths.get(size) || 0) + n);
      total += n;
    }
    let ratio = cfg.fontRatio || 1;  // short chapters follow the rest of the book
    if (total > 600) ratio = [...lengths].reduce((a, b) => (b[1] > a[1] ? b : a))[0] / base;
    if (ratio < 0.3 || ratio > 3) ratio = 1;
    if (Math.abs(ratio - 1) > 0.02) root.style.setProperty('font-size', `${base / ratio}px`, 'important');
    return ratio;
  }

  async function configure(next) {
    cfg = next;
    let style = document.getElementById('reader-style');
    if (!style) {
      style = document.createElement('style');
      style.id = 'reader-style';
      document.head.appendChild(style);
    }
    style.textContent = cfg.css;
    const root = document.documentElement;
    root.classList.toggle('reader-paged', cfg.paged);
    root.classList.toggle('reader-focus', cfg.focus);
    root.classList.toggle('reader-image', !document.querySelector('[data-b]') && document.images.length === 1);
    let footer = document.getElementById('reader-footer');
    if (footer) footer.remove();
    if (!cfg.paged && cfg.nextLabel) {
      footer = document.createElement('div');
      footer.id = 'reader-footer';
      footer.textContent = cfg.nextLabel;
      document.body.appendChild(footer);
    }
    await Promise.race([document.fonts.ready, new Promise((r) => setTimeout(r, 1500))]);
    const fontRatio = normalizeFontSize();
    await new Promise((r) => setTimeout(r, 0));
    return { extent: extent(), fontRatio };
  }

  function hitTest(x, y) {
    const el = document.elementFromPoint(x, y);
    if (!el) return {};
    if (el.closest('#reader-footer')) return { next: true };
    if (el.closest('a[href]')) return { link: true };
    const b = el.closest('[data-b]');
    if (b) {
      for (const [id, range] of highlightRanges) {
        for (const r of range.getClientRects()) {
          if (x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) return { highlight: id };
        }
      }
      return { block: Number(b.dataset.b) };
    }
    return {};
  }

  let highlightRanges = new Map();
  function setHighlights(list) {
    highlightRanges = new Map();
    for (const color of ['yellow', 'green', 'blue', 'pink']) {
      const ranges = [];
      for (const h of list.filter((h) => h.color === color)) {
        const r = makeRange(h.startBlock, h.startOffset, h.endBlock, h.endOffset);
        if (r) { ranges.push(r); highlightRanges.set(h.id, r); }
      }
      CSS.highlights.set(`reader-${color}`, new Highlight(...ranges));
    }
  }

  function mark(name, block, start, end) {
    if (block === null) { CSS.highlights.delete(name); return null; }
    // Replacing an entry leaves the old words painted in WebKit; deleting repaints them.
    CSS.highlights.delete(name);
    const r = makeRange(block, start, block, end);
    if (!r) return null;
    const h = new Highlight(r);
    h.priority = 1;
    CSS.highlights.set(name, h);
    const rect = r.getClientRects()[0];
    if (!rect) return null;
    return { page: position(block, start), top: rect.top + scrollY, bottom: rect.bottom + scrollY };
  }

  function selection() {
    const s = getSelection();
    if (!s || s.rangeCount === 0 || s.isCollapsed) return null;
    const r = s.getRangeAt(0);
    const inside = [...blocks()].filter((b) => r.intersectsNode(b));
    if (!inside.length) return null;
    const first = inside[0], last = inside[inside.length - 1];
    const so = first.contains(r.startContainer) ? offsetIn(first, r.startContainer, r.startOffset) : 0;
    const eo = last.contains(r.endContainer) ? offsetIn(last, r.endContainer, r.endOffset) : lengthOf(last);
    return {
      startBlock: Number(first.dataset.b), startOffset: so, endBlock: Number(last.dataset.b), endOffset: eo,
      text: s.toString(),
    };
  }

  // Focus mode: dims everything except one block; returns where to scroll to center it.
  function focus(block) {
    for (const el of document.querySelectorAll('.reader-current')) el.classList.remove('reader-current');
    const el = $(block);
    if (!el) return null;
    el.classList.add('reader-current');
    const r = el.getBoundingClientRect();
    const room = cfg.height - r.height;
    return Math.max(0, r.top + scrollY - Math.max(cfg.height * 0.12, room / 2));
  }

  function blockAtCenter(y) {
    let best = 0, distance = Infinity;
    for (const el of blocks()) {
      const r = el.getBoundingClientRect(), top = r.top + scrollY, bottom = r.bottom + scrollY;
      const d = y < top ? top - y : y > bottom ? y - bottom : 0;
      if (d < distance) { distance = d; best = Number(el.dataset.b); }
      if (top > y) break;
    }
    return best;
  }

  globalThis.Reader = {
    configure, locate, position, extent, hitTest, setHighlights, mark, selection, focus, blockAtCenter,
    clearSelection: () => getSelection().removeAllRanges(),
    blockText: (n) => { let t = ''; for (const u of units($(n))) t += u.node.data ?? '\n'; return t; },
  };
})();
