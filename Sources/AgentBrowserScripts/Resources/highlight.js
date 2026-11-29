// Function body. Arguments: selector (empty removes the highlight).
let box = document.getElementById('__agent_highlight');
if (!selector) { if (box) box.remove(); return null; }
const el = document.querySelector(selector);
if (!el) { if (box) box.remove(); return null; }
if (!box) {
  box = document.createElement('div');
  box.id = '__agent_highlight';
  box.setAttribute('data-agent-overlay', '');
  box.style.cssText = 'position:fixed;pointer-events:none;z-index:2147483647;background:rgba(232,120,48,.25);outline:2px solid #e87830;transition:all .05s';
  document.documentElement.appendChild(box);
}
const r = el.getBoundingClientRect();
Object.assign(box.style, { left: r.left + 'px', top: r.top + 'px', width: r.width + 'px', height: r.height + 'px' });
return null;
