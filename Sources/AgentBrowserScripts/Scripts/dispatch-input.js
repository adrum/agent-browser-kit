// Function body. Arguments: events (JSON string): dispatch_input events, in
// viewport CSS pixels. Synthesizes the DOM events a real device would cause.
// Returns how many were applied.
const list = JSON.parse(events);
const state = window.__agentInput || (window.__agentInput = { down: null, moved: false, touch: null });
const mods = m => ({ altKey: !!(m & 1), ctrlKey: !!(m & 2), metaKey: !!(m & 4), shiftKey: !!(m & 8) });
const at = (x, y) => document.elementFromPoint(x, y) || document.body;
const buttons = { left: 0, middle: 1, right: 2, none: 0 };
const pointer = (el, type, e, extra) => {
  const init = Object.assign({ bubbles: true, cancelable: true, composed: true, view: window,
    clientX: e.x, clientY: e.y, button: buttons[e.button] ?? 0, detail: e.clickCount || 1 }, mods(e.modifiers), extra);
  const Ctor = type.startsWith('pointer') && window.PointerEvent ? PointerEvent : MouseEvent;
  return el.dispatchEvent(new Ctor(type, init));
};
const editable = el => el && (el.isContentEditable || el instanceof HTMLTextAreaElement ||
  (el instanceof HTMLInputElement && !['checkbox', 'radio', 'button', 'submit', 'reset', 'file', 'range', 'color'].includes(el.type)));
const insert = text => {
  const el = document.activeElement;
  if (!editable(el)) return;
  if (el.isContentEditable) { document.execCommand('insertText', false, text); return; }
  const start = el.selectionStart ?? el.value.length, end = el.selectionEnd ?? start;
  el.setRangeText(text, start, end, 'end');
  el.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertText', data: text }));
};
const erase = () => {
  const el = document.activeElement;
  if (!editable(el)) return;
  if (el.isContentEditable) { document.execCommand('delete'); return; }
  let start = el.selectionStart ?? el.value.length, end = el.selectionEnd ?? start;
  if (start === end && start > 0) start -= 1;
  el.setRangeText('', start, end, 'end');
  el.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'deleteContentBackward' }));
};
const scrollable = el => {
  for (let n = el; n && n !== document.body; n = n.parentElement) {
    const s = getComputedStyle(n);
    if (/(auto|scroll)/.test(s.overflowY + s.overflowX) && (n.scrollHeight > n.clientHeight || n.scrollWidth > n.clientWidth)) return n;
  }
  return null;
};
const press = (e, el) => {
  state.down = { el, x: e.x, y: e.y };
  state.moved = false;
  pointer(el, 'pointerdown', e, { pointerType: e.pointerType || 'mouse', isPrimary: true });
  if (pointer(el, 'mousedown', e)) {
    const focusable = el.closest('input, textarea, select, button, a[href], [tabindex], [contenteditable]');
    if (focusable) focusable.focus(); else if (document.activeElement && document.activeElement !== document.body) document.activeElement.blur();
  }
};
const release = (e, el) => {
  pointer(el, 'pointerup', e, { pointerType: e.pointerType || 'mouse', isPrimary: true });
  pointer(el, 'mouseup', e);
  const d = state.down;
  if (d && !state.moved && (d.el === el || d.el.contains(el) || el.contains(d.el))) {
    if (e.button === 'right') pointer(el, 'contextmenu', e);
    else {
      el.click ? el.click() : pointer(el, 'click', e);
      if ((e.clickCount || 1) === 2) pointer(el, 'dblclick', e);
    }
  }
  state.down = null;
};
const move = (e, el) => {
  const d = state.down;
  if (d && Math.hypot(e.x - d.x, e.y - d.y) > 4) state.moved = true;
  pointer(el, 'pointermove', e, { pointerType: e.pointerType || 'mouse', isPrimary: true });
  pointer(el, 'mousemove', e);
};
let applied = 0;
for (const e of list) {
  switch (e.kind) {
    case 'mouse': {
      const el = at(e.x, e.y);
      if (e.type === 'pressed') press(e, el);
      else if (e.type === 'released') release(e, el);
      else move(e, el);
      break;
    }
    case 'wheel': {
      const el = at(e.x, e.y);
      const go = el.dispatchEvent(new WheelEvent('wheel', Object.assign({ bubbles: true, cancelable: true,
        clientX: e.x, clientY: e.y, deltaX: e.deltaX || 0, deltaY: e.deltaY || 0, deltaMode: 0 }, mods(e.modifiers))));
      if (go) (scrollable(el) || window).scrollBy(e.deltaX || 0, e.deltaY || 0);
      break;
    }
    case 'key': {
      const el = document.activeElement || document.body;
      const init = Object.assign({ key: e.key || '', code: e.code || '', keyCode: e.keyCode || 0, which: e.keyCode || 0,
        bubbles: true, cancelable: true, composed: true }, mods(e.modifiers));
      if (e.type === 'up') { el.dispatchEvent(new KeyboardEvent('keyup', init)); break; }
      if (e.type === 'char') { insert(e.text || e.key || ''); break; }
      if (!el.dispatchEvent(new KeyboardEvent('keydown', init))) break;
      const shortcut = e.modifiers & (2 | 4);
      if (e.text && !shortcut) insert(e.text);
      else if (e.key === 'Backspace') erase();
      else if (e.key === 'Enter') {
        if (el instanceof HTMLTextAreaElement || el.isContentEditable) insert('\n');
        else if (el.form) el.form.requestSubmit ? el.form.requestSubmit() : el.form.submit();
        else if (el instanceof HTMLAnchorElement || el instanceof HTMLButtonElement) el.click();
      } else if (e.key === 'Tab') {
        const all = Array.from(document.querySelectorAll('input, textarea, select, button, a[href], [tabindex]:not([tabindex="-1"])'))
          .filter(n => !n.disabled && n.offsetParent !== null);
        const i = all.indexOf(el), next = all[(i + (e.modifiers & 8 ? -1 : 1) + all.length) % all.length];
        if (next) next.focus();
      } else if (!shortcut && e.key && e.key.length === 1) insert(e.key);
      break;
    }
    case 'touch': {
      const p = (e.points || [])[0];
      if (e.type === 'start' && p) press(Object.assign({}, e, p, { pointerType: 'touch' }), at(p.x, p.y));
      else if (e.type === 'move' && p) {
        const last = state.touch || p;
        if (state.down && state.moved) (scrollable(state.down.el) || window).scrollBy(last.x - p.x, last.y - p.y);
        move(Object.assign({}, e, p, { pointerType: 'touch' }), at(p.x, p.y));
      } else if (e.type === 'end') {
        const last = p || state.touch || state.down || { x: 0, y: 0 };
        release(Object.assign({}, e, last, { pointerType: 'touch' }), at(last.x, last.y));
      } else if (e.type === 'cancel') state.down = null;
      state.touch = e.type === 'end' || e.type === 'cancel' ? null : (p || state.touch);
      break;
    }
    default:
      throw new Error(`unknown input kind ${e.kind}`);
  }
  applied += 1;
}
return applied;
