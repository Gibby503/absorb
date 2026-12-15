const readAlongDiagnosticsEnabled = bool.fromEnvironment(
  'ABSORB_READ_ALONG_DIAGNOSTICS',
);

// Installed in the reader's outer WebView page only after an explicit tap.
// Keep the export to measurements and fixed labels. Text nodes and offsets
// are transient handles used to measure the same glyphs across DOM changes.
const readAlongSizingCapture = r'''
(() => {
  const started = performance.now();
  const events = [];
  const paragraphs = 'p,li,blockquote,h1,h2,h3,h4,h5,h6';
  const tags = new Set(['html', 'body', 'div', 'p', 'span', 'em', 'i', 'b',
    'strong', 'a', 'li', 'td', 'blockquote', 'section', 'article', 'ruby',
    'rt', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'absorb-highlight']);
  let current = null;
  let stopped = false;
  const number = value => Number.isFinite(value) ? Math.round(value * 100) / 100 : null;
  const size = value => number(parseFloat(value));
  const viewport = view => {
    const vv = view.visualViewport;
    return {
      layout: [view.innerWidth, view.innerHeight],
      visual: vv ? [vv.width, vv.height, vv.scale].map(number) : null,
      dpr: view.devicePixelRatio,
    };
  };
  function style(el) {
    const s = el.ownerDocument.defaultView.getComputedStyle(el);
    const adjust = s.getPropertyValue('-webkit-text-size-adjust');
    return {
      tag: tags.has(el.localName) ? el.localName : 'other',
      px: size(s.fontSize), linePx: size(s.lineHeight), weight: size(s.fontWeight),
      spacingPx: size(s.letterSpacing), italic: s.fontStyle !== 'normal',
      adjust: adjust === 'auto' || adjust === 'none' ? adjust : size(adjust),
      zoom: size(s.zoom), transformed: s.transform !== 'none',
      inlineSize: !!el.style?.fontSize,
      wrapper: el.classList.contains('absorb-ra'),
      entering: el.classList.contains('absorb-ra-in'),
      narrationMark: el.classList.contains('absorb-mo-on'),
    };
  }
  function firstText(scope) {
    if (!scope) return null;
    const walker = scope.ownerDocument.createTreeWalker(scope, NodeFilter.SHOW_TEXT);
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      if (node.parentElement.closest('script,style')) continue;
      const start = node.data.search(/\S/);
      if (start !== -1) return {node, start};
    }
    return null;
  }
  function anchor(node, start, length) {
    const scope = node.parentElement;
    const walker = scope.ownerDocument.createTreeWalker(scope, NodeFilter.SHOW_TEXT);
    let offset = start;
    for (let item = walker.nextNode(); item; item = walker.nextNode()) {
      if (item === node) return {scope, offset, length: Math.min(length, 6)};
      offset += item.length;
    }
    return null;
  }
  function glyphs(target) {
    if (!target?.scope.isConnected) return null;
    const doc = target.scope.ownerDocument;
    const walker = doc.createTreeWalker(target.scope, NodeFilter.SHOW_TEXT);
    let offset = target.offset;
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      if (offset >= node.length) { offset -= node.length; continue; }
      const range = doc.createRange();
      range.setStart(node, offset);
      range.setEnd(node, Math.min(node.length, offset + target.length));
      const ancestors = [];
      for (let el = node.parentElement; el && ancestors.length < 4; el = el.parentElement) {
        ancestors.push(style(el));
      }
      return {
        rects: Array.from(range.getClientRects()).slice(0, 3).map(r =>
          [r.x, r.y, r.width, r.height].map(number)),
        ancestors,
      };
    }
    return null;
  }
  function paragraph(block) {
    if (!block?.isConnected) return null;
    const first = firstText(block);
    const view = block.ownerDocument.defaultView;
    return {
      ms: number(performance.now() - started),
      host: viewport(window), section: viewport(view),
      style: style(block),
      firstGlyphs: first ? glyphs(anchor(first.node, first.start, 6))?.rects : null,
    };
  }
  // Match the exact element across activation. A jump to another section can
  // replace the paragraph, so in that case there is no comparable baseline.
  function visibleParagraphs() {
    const readings = new WeakMap();
    try {
      for (const {document: doc} of rendition.getContents()) {
        const frame = doc.defaultView.frameElement?.getBoundingClientRect();
        if (!frame) continue;
        let count = 0;
        for (const block of doc.querySelectorAll(paragraphs)) {
          const onScreen = Array.from(block.getClientRects()).some(r =>
            r.right + frame.left > 0 && r.left + frame.left < innerWidth &&
            r.bottom + frame.top > 0 && r.top + frame.top < innerHeight);
          if (onScreen) {
            readings.set(block, paragraph(block));
            if (++count === 12) break;
          }
        }
      }
    } catch (_) { /* The section can change while the reader opens. */ }
    return readings;
  }
  const beforeActivation = visibleParagraphs();
  let atActivation = new WeakMap();
  function sample(track, phase) {
    try {
      const view = track.doc.defaultView;
      const frame = view?.frameElement?.getBoundingClientRect();
      track.event.samples.push({
        phase, ms: number(performance.now() - started),
        host: viewport(window), section: view ? viewport(view) : null,
        frame: frame ? [frame.x, frame.y, frame.width, frame.height].map(number) : null,
        tracked: glyphs(track.target), nearby: glyphs(track.nearby),
        body: track.doc.body && view ? style(track.doc.body) : null,
        inkActive: window.__absorbInk?.on === true,
      });
    } catch (_) { /* The EPUB section may have just unloaded. */ }
  }
  function begin(kind, node, start, length, paint) {
    if (stopped || events.length >= 4 || !node?.parentElement) return;
    try {
      const target = anchor(node, start, length);
      if (!target || target.length < 1) return;
      const block = target.scope.closest(paragraphs) || target.scope;
      const neighbor = firstText(block.nextElementSibling || block.previousElementSibling);
      const doc = node.ownerDocument;
      const view = doc.defaultView;
      const event = {
        kind, paint, rangesSupported: !!view?.CSS?.highlights && typeof view.Highlight === 'function',
        paragraph: {
          captureStart: beforeActivation.get(block) || null,
          readAlongStarted: atActivation.get(block) || null,
          beforeHighlight: paragraph(block),
        },
        samples: [],
      };
      current = {doc, event, target, nearby: neighbor && anchor(neighbor.node, neighbor.start, 6)};
      events.push(event);
      sample(current, 'before');
    } catch (_) { /* Capture must never interrupt Read Along. */ }
  }
  const timeout = setTimeout(() => { stopped = true; }, 45000);
  window.__absorbSizingCapture = {
    readAlongStarted() {
      if (!stopped) atActivation = visibleParagraphs();
    },
    transcript(map, word, wordMode, paint) {
      if (stopped || events.length >= 4 || !word) return;
      const [start, end] = word;
      const entry = map.nodes.find(n => n.start < end && start < n.start + n.len);
      if (entry) {
        const from = Math.max(start, entry.start);
        begin(wordMode ? 'transcript-word' : 'transcript-sentence',
          entry.node, from - entry.start, Math.min(end, entry.start + entry.len) - from, paint);
      }
    },
    narration(el, paint) {
      if (stopped || events.length >= 4) return;
      try {
        const first = firstText(el);
        if (first) begin('embedded-narration', first.node, first.start, first.node.length - first.start, paint);
      } catch (_) {}
    },
    active(doc) {
      const track = current;
      if (stopped || !track || track.doc !== doc || track.event.samples.length !== 1) return;
      sample(track, 'inserted');
      requestAnimationFrame(() => {
        if (!stopped && current === track) sample(track, 'next-frame');
      });
      setTimeout(() => {
        if (!stopped && current === track) sample(track, 'settled');
      }, 220);
    },
    cleared(doc) {
      if (!current || current.doc !== doc) return;
      if (!stopped) sample(current, 'cleared');
      current = null;
    },
    finish() {
      if (current && !stopped) sample(current, 'at-copy');
      stopped = true;
      current = null;
      clearTimeout(timeout);
      delete window.__absorbSizingCapture;
      return JSON.stringify({schema: 2, screen: [screen.width, screen.height], events});
    },
    discard() {
      stopped = true;
      current = null;
      events.length = 0;
      clearTimeout(timeout);
      delete window.__absorbSizingCapture;
    },
  };
  return true;
})()
''';
