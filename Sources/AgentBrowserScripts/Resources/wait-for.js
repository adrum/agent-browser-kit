// Function body. Arguments: selector, text, gone, visible, timeout (ms).
const deadline = Date.now() + (timeout || 10000);
const present = () => {
  if (selector) { const el = document.querySelector(selector); return !!el && (el.getClientRects().length > 0 || !visible); }
  if (text) return (document.body ? document.body.innerText : '').includes(text);
  return document.readyState === 'complete';
};
while (Date.now() < deadline) {
  if (present() !== !!gone) return { ok: true, waited: (timeout || 10000) - (deadline - Date.now()) };
  await new Promise(r => setTimeout(r, 100));
}
throw new Error(`timed out after ${timeout || 10000} ms waiting for ${selector || JSON.stringify(text) || 'the page'} to ${gone ? 'disappear' : 'appear'}`);
