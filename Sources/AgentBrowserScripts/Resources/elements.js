// Function body. Arguments: selector, limit. Interactive elements with selectors.
const interactive = 'a[href], button, input, select, textarea, summary, [role=button], [role=link], [role=checkbox], [role=tab], [role=menuitem], [onclick], [contenteditable=""], [contenteditable=true], [tabindex]:not([tabindex="-1"])';
const nodes = Array.from(document.querySelectorAll(selector || interactive));
const esc = s => (window.CSS && CSS.escape) ? CSS.escape(s) : s.replace(/[^a-zA-Z0-9_-]/g, '\\$&');
const selectorFor = el => {
  if (el.id && document.querySelectorAll('#' + esc(el.id)).length === 1) return '#' + esc(el.id);
  for (const attr of ['data-testid', 'data-test', 'name', 'aria-label']) {
    const v = el.getAttribute(attr);
    if (v) { const s = `${el.tagName.toLowerCase()}[${attr}="${v.replace(/"/g, '\\"')}"]`; if (document.querySelectorAll(s).length === 1) return s; }
  }
  const parts = [];
  for (let e = el; e && e.nodeType === 1 && e !== document.body; e = e.parentElement) {
    let part = e.tagName.toLowerCase();
    if (e.id && document.querySelectorAll('#' + esc(e.id)).length === 1) { parts.unshift('#' + esc(e.id)); break; }
    const siblings = e.parentElement ? Array.from(e.parentElement.children).filter(c => c.tagName === e.tagName) : [];
    if (siblings.length > 1) part += `:nth-of-type(${siblings.indexOf(e) + 1})`;
    parts.unshift(part);
  }
  return (parts[0] && parts[0].startsWith('#') ? '' : 'body > ') + parts.join(' > ');
};
const out = [];
for (const el of nodes) {
  if (out.length >= (limit || 200)) break;
  const r = el.getBoundingClientRect();
  const style = getComputedStyle(el);
  const visible = r.width > 0 && r.height > 0 && style.visibility !== 'hidden' && style.display !== 'none';
  const text = (el.innerText || el.value || el.getAttribute('aria-label') || el.getAttribute('placeholder') || el.getAttribute('title') || el.getAttribute('alt') || '').trim().replace(/\s+/g, ' ').slice(0, 120);
  out.push({ selector: selectorFor(el), tag: el.tagName.toLowerCase(), role: el.getAttribute('role') || undefined,
    type: el.getAttribute('type') || undefined, text, href: el.getAttribute('href') || undefined,
    disabled: el.disabled || el.getAttribute('aria-disabled') === 'true' || undefined, visible,
    x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2) });
}
return { count: nodes.length, elements: out };
