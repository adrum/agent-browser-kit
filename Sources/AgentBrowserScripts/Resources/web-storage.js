// Function body. localStorage, sessionStorage, IndexedDB database names.
const area = s => { const o = {}; try { for (let i = 0; i < s.length; i++) { const k = s.key(i); o[k] = s.getItem(k); } } catch {} return o; };
let dbs = [];
try { dbs = (await indexedDB.databases()).map(d => ({ name: d.name, version: d.version })); } catch {}
return { origin: location.origin, localStorage: area(localStorage), sessionStorage: area(sessionStorage), indexedDB: dbs };
