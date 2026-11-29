// Function body (needs selector.js). Starts pick mode; posts {selector} to agentPick.
if (window.__agentPickStop) window.__agentPickStop();
let box = document.createElement('div');
box.setAttribute('data-agent-overlay', '');
box.style.cssText = 'position:fixed;pointer-events:none;z-index:2147483647;background:rgba(232,120,48,.25);outline:2px solid #e87830';
document.documentElement.appendChild(box);
const move = e => {
  const el = document.elementFromPoint(e.clientX, e.clientY); if (!el || el === box) return;
  const r = el.getBoundingClientRect();
  Object.assign(box.style, { left: r.left + 'px', top: r.top + 'px', width: r.width + 'px', height: r.height + 'px' });
};
const click = e => {
  e.preventDefault(); e.stopPropagation();
  const el = document.elementFromPoint(e.clientX, e.clientY);
  stop();
  try { window.webkit.messageHandlers.agentPick.postMessage({ selector: __selectorFor(el) }); } catch {}
};
const key = e => { if (e.key === 'Escape') { stop(); try { window.webkit.messageHandlers.agentPick.postMessage({ selector: '' }); } catch {} } };
const stop = () => {
  document.removeEventListener('mousemove', move, true);
  document.removeEventListener('click', click, true);
  document.removeEventListener('keydown', key, true);
  box.remove(); window.__agentPickStop = null;
};
document.addEventListener('mousemove', move, true);
document.addEventListener('click', click, true);
document.addEventListener('keydown', key, true);
window.__agentPickStop = stop;
return null;
