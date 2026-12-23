const test = require('node:test');
const assert = require('node:assert/strict');
const { contentTop, activeIndex, revealOffset, contentChildren } = require('../scroll.cjs');

// Minimal stand-ins for DOM elements: the helpers only read viewport rects and
// the scroller's scroll metrics.
function scroller(scrollTop, clientHeight, scrollHeight, top = 200) {
  return {
    scrollTop,
    clientHeight,
    scrollHeight,
    getBoundingClientRect: () => ({ top }),
  };
}
function el(scrollerRef, top) {
  return {
    getBoundingClientRect: () => ({ top: scrollerRef.getBoundingClientRect().top + top }),
  };
}

test('contentTop is independent of the scroller position on screen and of scrollTop', () => {
  const s = scroller(0, 400, 2000, 200);
  const a = el(s, 0);
  assert.equal(contentTop(a, s), 0);
  s.scrollTop = 600;
  // The element moved up by 600px in the viewport, so contentTop stays 0.
  a.getBoundingClientRect = () => ({ top: 200 - 600 });
  assert.equal(contentTop(a, s), 0);
});

test('contentTop ignores offsetParent quirks: only the rect difference matters', () => {
  const upper = scroller(123, 500, 4000, 47);
  const target = el(upper, 900);
  assert.equal(contentTop(target, upper), 1023);
});

test('activeIndex picks the last element above the inset line and defaults to 0', () => {
  const s = scroller(0, 400, 5000, 223);
  const groups = [el(s, 0), el(s, 300), el(s, 700), el(s, 1200)];
  const place = (scrollTop) => {
    s.scrollTop = scrollTop;
    for (const [i, base] of [0, 300, 700, 1200].entries()) {
      groups[i].getBoundingClientRect = () => ({ top: 223 + base - scrollTop });
    }
  };
  place(0);
  assert.equal(activeIndex(groups, s, 8), 0);
  place(400);
  assert.equal(activeIndex(groups, s, 8), 1);
  place(690);
  assert.equal(activeIndex(groups, s, 8), 1);
  place(692);
  assert.equal(activeIndex(groups, s, 8), 2);
  place(700);
  assert.equal(activeIndex(groups, s, 8), 2);
  assert.equal(activeIndex([], s, 8), 0);
});

test('contentChildren drops the mini navigator and can require a descendant', () => {
  const group = (name) => ({
    classList: { contains: () => false },
    querySelector: (sel) => (sel === '.proxy-list' ? { name } : null),
  });
  const navigator = {
    classList: { contains: (c) => c === 'main-proxy-navigator' },
    querySelector: () => null,
  };
  const scroller = { children: [group('a'), group('b'), navigator] };
  assert.deepEqual(
    contentChildren(scroller, '.proxy-list').map((g) => g.querySelector('.proxy-list').name),
    ['a', 'b'],
  );
  // Collapsed groups keep an (empty) .proxy-list; the editor's sections have none.
  const collapsed = {
    classList: { contains: () => false },
    querySelector: (sel) => (sel === '.proxy-list' ? {} : null),
  };
  const editorSection = {
    classList: { contains: () => false },
    querySelector: () => null,
  };
  assert.equal(contentChildren({ children: [collapsed, navigator] }, '.proxy-list').length, 1);
  assert.equal(contentChildren({ children: [editorSection, navigator] }).length, 1);
});

test('revealOffset lands the anchor just below the inset and clamps to the range', () => {
  const s = scroller(0, 400, 2000, 223);
  const group = el(s, 1300);
  // Move the viewport as the list scrolls.
  let px = 0;
  Object.defineProperty(s, 'scrollTop', {
    get: () => px,
    set: (v) => {
      px = v;
      group.getBoundingClientRect = () => ({ top: 223 + 1300 - px });
    },
  });
  assert.equal(revealOffset(group, s, 8), 1292);
  s.scrollTop = 1292;
  assert.equal(revealOffset(group, s, 8), 1292);
  // A group below the fold when the list is short enough to clamp.
  const short = scroller(0, 400, 1000, 223);
  assert.equal(revealOffset(el(short, 900), short, 8), 600);
  // A group above the fold clamps at 0 instead of scrolling negative.
  assert.equal(revealOffset(el(short, 0), short, 8), 0);
});
