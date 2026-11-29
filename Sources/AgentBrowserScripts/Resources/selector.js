// Prepended to scripts that need __selectorFor(el): a unique-enough CSS selector.
const __esc = s => (window.CSS && CSS.escape) ? CSS.escape(s) : String(s).replace(/[^a-zA-Z0-9_-]/g, '\\$&');
const __selectorFor = el => {
  if (!el || el.nodeType !== 1) return '';
  if (el === document.documentElement) return 'html';
  if (el === document.body) return 'body';
  if (el.id && document.querySelectorAll('#' + __esc(el.id)).length === 1) return '#' + __esc(el.id);
  const parts = [];
  for (let e = el; e && e.nodeType === 1 && e !== document.body && e !== document.documentElement; e = e.parentElement) {
    if (e.id && document.querySelectorAll('#' + __esc(e.id)).length === 1) { parts.unshift('#' + __esc(e.id)); break; }
    let part = e.tagName.toLowerCase();
    const sib = e.parentElement ? Array.from(e.parentElement.children).filter(c => c.tagName === e.tagName) : [];
    if (sib.length > 1) part += `:nth-of-type(${sib.indexOf(e) + 1})`;
    parts.unshift(part);
  }
  return (parts[0] && parts[0].startsWith('#') ? '' : 'body > ') + parts.join(' > ');
};
