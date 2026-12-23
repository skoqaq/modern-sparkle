"use strict";

// Upstream positions the proxy list with `element.offsetTop`, which is measured
// against the nearest positioned ancestor (not the `.scroll-view` itself) and
// indexes groups through `$refs.list` (Vue 2 v-for ref arrays keep creation
// order, so keyed moves can make `$refs.list[i]` disagree with the rendered
// order). These helpers measure content positions from viewport rects instead
// and take elements in DOM order.

function contentTop(el, scroller) {
  return (
    el.getBoundingClientRect().top -
    scroller.getBoundingClientRect().top +
    scroller.scrollTop
  );
}

// Index of the last element whose top has reached `inset` below the scroller's
// top; 0 when none has reached it or the list is empty.
function activeIndex(elements, scroller, inset) {
  const line = scroller.scrollTop + inset;
  let active = 0;
  for (let i = 0; i < elements.length; i++) {
    if (contentTop(elements[i], scroller) <= line) active = i;
  }
  return active;
}

// Scroll offset that puts `el`'s top `inset` below the scroller's top, clamped
// to the scrollable range.
function revealOffset(el, scroller, inset) {
  const max = Math.max(0, scroller.scrollHeight - scroller.clientHeight);
  return Math.min(Math.max(0, contentTop(el, scroller) - inset), max);
}

// Direct children of `scroller` that contain a `selector` match: the group
// wrappers. The upstream template renders the absolutely-positioned mini
// navigator as the last child of the same `.scroll-view`, so raw child indices
// do not line up with `proxyInMode`.
function groupElements(scroller, selector) {
  return Array.prototype.filter.call(
    scroller.children,
    (child) => !!child.querySelector(selector || ".proxy-list"),
  );
}

module.exports = { contentTop, activeIndex, revealOffset, groupElements };
