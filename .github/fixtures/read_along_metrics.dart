const readAlongMetrics = r'''
window.absorbSizingContent = function() {
  return rendition.getContents().find(c => c.document.getElementById('p2'));
};
window.absorbSizing = function() {
  const content = absorbSizingContent();
  const doc = content.document;
  const view = doc.defaultView;
  const style = element => {
    const css = view.getComputedStyle(element);
    return [css.fontSize, css.lineHeight, css.fontFamily, css.fontWeight,
      css.fontStyle, css.getPropertyValue('-webkit-text-size-adjust'),
      css.letterSpacing, css.getPropertyValue('font-kerning'), css.zoom];
  };
  function sample(id, words) {
    const container = doc.getElementById(id);
    const walker = doc.createTreeWalker(container, NodeFilter.SHOW_TEXT);
    let node;
    while ((node = walker.nextNode())) {
      const start = node.data.indexOf(words);
      if (start < 0) continue;
      const range = doc.createRange();
      range.setStart(node, start);
      range.setEnd(node, start + words.length);
      const glyphs = Array.from(range.getClientRects(), r =>
        [r.x, r.y, r.width, r.height].map(v => Math.round(v * 1000) / 1000));
      const element = node.parentElement;
      return {parent: element.tagName, classes: element.className,
        css: style(element), glyphs, color: view.getComputedStyle(element).color};
    }
    return null;
  }
  const normal = doc.getElementById('p1');
  const frame = view.frameElement.getBoundingClientRect();
  return JSON.stringify({
    viewport: [innerWidth, innerHeight, visualViewport.width, visualViewport.height, visualViewport.scale],
    frame: [frame.width, frame.height, view.innerWidth, view.innerHeight],
    body: style(doc.body), paragraph: style(normal),
    tracked: sample('p1', 'keeper'), untracked: sample('p2', 'keeper'),
    marked: doc.querySelectorAll('.absorb-ra, .absorb-mo-on').length,
  });
};
window.absorbSizingPolicy = function(policy) {
  const doc = absorbSizingContent().document;
  doc.getElementById('sizingTestPolicy')?.remove();
  if (policy === 'default') return;
  const css = doc.createElement('style');
  css.id = 'sizingTestPolicy';
  const rules = {
    inherit: 'span.absorb-ra {font-size: inherit !important;}',
    'no-adjust': 'html, body { -webkit-text-size-adjust: none !important; text-size-adjust: none !important; }',
    'book-rule': 'span {font-size: 75% !important;}',
  };
  css.textContent = rules[policy];
  doc.head.appendChild(css);
};
''';
