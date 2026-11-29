// Function body (needs selector.js). Arguments: selector, depth.
const root = selector ? document.querySelector(selector) : document.body;
if (!root) throw new Error(`nothing matches ${selector}`);
const node = (el, d) => {
  const kids = Array.from(el.children).filter(c => !c.hasAttribute('data-agent-overlay'));
  const own = Array.from(el.childNodes).filter(n => n.nodeType === 3).map(n => n.textContent.trim()).join(' ').replace(/\s+/g, ' ').slice(0, 80);
  return { selector: __selectorFor(el), tag: el.tagName.toLowerCase(), id: el.id || undefined,
    classes: el.classList.length ? Array.from(el.classList).join(' ') : undefined,
    text: own || undefined, childCount: kids.length,
    children: d > 0 ? kids.slice(0, 200).map(c => node(c, d - 1)) : undefined };
};
return node(root, depth || 3);
