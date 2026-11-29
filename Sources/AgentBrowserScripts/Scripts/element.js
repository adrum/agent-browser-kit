// Function body (needs selector.js). Arguments: selector, properties.
const el = document.querySelector(selector);
if (!el) throw new Error(`nothing matches ${selector}`);
const cs = getComputedStyle(el);
const common = ['display','position','top','right','bottom','left','width','height','min-width','max-width','min-height','max-height',
  'margin','padding','border','border-radius','box-sizing','overflow','z-index','opacity','visibility',
  'color','background-color','background-image','font-family','font-size','font-weight','line-height','letter-spacing','text-align','text-decoration',
  'flex-direction','flex-wrap','justify-content','align-items','gap','grid-template-columns','grid-template-rows','transform','transition','cursor','pointer-events'];
const styles = {};
for (const p of common.concat(properties || [])) { const v = cs.getPropertyValue(p); if (v) styles[p] = v; }
const r = el.getBoundingClientRect();
const px = p => parseFloat(cs.getPropertyValue(p)) || 0;
const side = k => ({ top: px(`${k}-top${k === 'border' ? '-width' : ''}`), right: px(`${k}-right${k === 'border' ? '-width' : ''}`),
  bottom: px(`${k}-bottom${k === 'border' ? '-width' : ''}`), left: px(`${k}-left${k === 'border' ? '-width' : ''}`) });
const rules = [], unreadable = [];
const walk = (list, sheet, media) => {
  for (const rule of Array.from(list || [])) {
    if (rule.cssRules && !rule.selectorText) {
      const m = rule.media ? rule.media.mediaText : (rule.conditionText || '');
      if (!rule.media || window.matchMedia(m).matches) walk(rule.cssRules, sheet, m || media);
      continue;
    }
    if (!rule.selectorText) continue;
    let hit = false; try { hit = el.matches(rule.selectorText); } catch {}
    if (hit) rules.push({ selector: rule.selectorText, style: rule.style.cssText, source: sheet.href || 'inline <style>', media: media || undefined });
  }
};
for (const sheet of Array.from(document.styleSheets)) {
  try { walk(sheet.cssRules, sheet, ''); } catch { unreadable.push(sheet.href); }
}
const html = el.outerHTML;
return { selector: __selectorFor(el), tag: el.tagName.toLowerCase(),
  attributes: Object.fromEntries(Array.from(el.attributes).map(a => [a.name, a.value])),
  inlineStyle: el.getAttribute('style') || undefined,
  text: (el.innerText || '').trim().slice(0, 2000),
  outerHTML: html.length > 20000 ? html.slice(0, 20000) + `\n…[cut at 20000 of ${html.length} characters]` : html,
  box: { x: r.left, y: r.top, width: r.width, height: r.height, margin: side('margin'), padding: side('padding'), border: side('border') },
  styles, rules, unreadableStylesheets: unreadable.length ? unreadable : undefined };
