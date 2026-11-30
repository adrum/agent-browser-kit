// Function body, after agent-cursor.js. Arguments: actions (JSON string),
// showCursor, cursorColor. Returns per-action results.
const list = JSON.parse(actions);
const results = [];
const find = a => {
  if (a.selector) {
    const el = document.querySelector(a.selector);
    if (!el) throw new Error(`nothing matches ${a.selector}`);
    return el;
  }
  if (a.x !== undefined || a.y !== undefined) {
    const el = document.elementFromPoint(a.x || 0, a.y || 0);
    if (!el) throw new Error(`nothing at ${a.x}, ${a.y}`);
    return el;
  }
  return document.activeElement || document.body;
};
const mouse = (el, type) => {
  const r = el.getBoundingClientRect();
  el.dispatchEvent(new MouseEvent(type, { bubbles: true, cancelable: true, view: window,
    clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 }));
};
const setValue = (el, value) => {
  const proto = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
  const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
  if (setter) setter.call(el, value); else el.value = value;
  el.dispatchEvent(new Event('input', { bubbles: true }));
  el.dispatchEvent(new Event('change', { bubbles: true }));
};
for (const a of list) {
  try {
    switch (a.type) {
      case 'click': {
        const el = find(a);
        el.scrollIntoView({ block: 'center', inline: 'center' });
        await glide(el);
        cursor?.pulse();
        for (const t of ['pointerdown', 'mousedown', 'pointerup', 'mouseup']) mouse(el, t);
        el.click();
        break;
      }
      case 'hover': {
        const el = find(a);
        await glide(el);
        for (const t of ['pointerover', 'mouseover', 'mouseenter', 'mousemove']) mouse(el, t);
        break;
      }
      case 'type': {
        const el = find(a);
        await glide(el);
        el.focus();
        if (el.isContentEditable) document.execCommand('insertText', false, a.text || '');
        else setValue(el, (el.value || '') + (a.text || ''));
        break;
      }
      case 'keyPress': {
        const el = document.activeElement || document.body;
        const init = { key: a.key, bubbles: true, cancelable: true };
        const proceed = el.dispatchEvent(new KeyboardEvent('keydown', init));
        el.dispatchEvent(new KeyboardEvent('keyup', init));
        if (proceed && a.key === 'Enter' && el.form) el.form.requestSubmit ? el.form.requestSubmit() : el.form.submit();
        break;
      }
      case 'scroll': {
        if (a.selector) { const el = find(a); el.scrollIntoView({ block: 'center' }); await glide(el); }
        else window.scrollBy(0, a.deltaY || 0);
        break;
      }
      case 'selectOption': {
        const el = find(a);
        await glide(el);
        cursor?.pulse();
        const opt = Array.from(el.options || []).find(o => o.value === a.text || o.label === a.text || o.text === a.text);
        if (!opt) throw new Error(`no option ${a.text}`);
        el.value = opt.value;
        el.dispatchEvent(new Event('input', { bubbles: true }));
        el.dispatchEvent(new Event('change', { bubbles: true }));
        break;
      }
      default:
        throw new Error(`unknown action ${a.type}`);
    }
    results.push({ type: a.type, ok: true });
  } catch (e) {
    results.push({ type: a.type, ok: false, error: String(e && e.message || e) });
    break;
  }
}
return results;
