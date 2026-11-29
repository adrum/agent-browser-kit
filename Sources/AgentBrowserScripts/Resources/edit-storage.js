// Function body. Arguments: area (local|session|indexedDB), action (set|remove|clear), key, value.
const s = area === 'session' ? sessionStorage : localStorage;
if (area === 'indexedDB') {
  const names = action === 'clear' ? (await indexedDB.databases()).map(d => d.name) : [key];
  for (const n of names) await new Promise((ok, fail) => { const r = indexedDB.deleteDatabase(n); r.onsuccess = ok; r.onerror = () => fail(r.error); r.onblocked = ok; });
  return { ok: true };
}
if (action === 'set') s.setItem(key, value);
else if (action === 'remove') s.removeItem(key);
else if (action === 'clear') s.clear();
else throw new Error(`unknown action ${action}`);
return { ok: true };
