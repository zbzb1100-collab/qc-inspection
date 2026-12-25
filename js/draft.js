/* 草稿：表單填到一半，app 被系統關掉、不小心重新整理，都能接著填
   文字和選項放 localStorage，還沒上傳的照片放 IndexedDB；每台裝置各自保存 */
const DRAFT_KEY = 'qc-drafts', DRAFT_DAYS = 7;
const Draft = {
  all() { try { return JSON.parse(localStorage.getItem(DRAFT_KEY) || '{}'); } catch (e) { return {}; } },
  put(all) { try { localStorage.setItem(DRAFT_KEY, JSON.stringify(all)); } catch (e) { /* 無痕模式、空間滿了 */ } },
  _db: null,
  db() {
    return Draft._db || (Draft._db = new Promise((res, rej) => {
      const r = indexedDB.open('qc-draft', 1);
      r.onupgradeneeded = () => r.result.createObjectStore('photos'); r.onsuccess = () => res(r.result); r.onerror = () => rej(r.error);
    }).catch(e => { Draft._db = null; throw e; }));
  },
  _q: Promise.resolve(),
  store(mode, fn) { return Draft._q = Draft._q.catch(() => {}).then(() => Draft._run(mode, fn)); },      // 照順序做，先存後刪不會顛倒
  async _run(mode, fn) {
    const db = await Draft.db();
    return new Promise((res, rej) => { const tx = db.transaction('photos', mode), rq = fn(tx.objectStore('photos')); tx.oncomplete = () => res(rq && rq.result); tx.onerror = tx.onabort = () => rej(tx.error); });
  },
  save(key, rec) { const all = Draft.all(); all[key] = { ...rec, at: Date.now() }; Draft.put(all); },
  async savePhotos(key, list) {              // list：[{kind, blob, path}]
    try {
      const rows = [], ready = Draft._q = Draft._q.catch(() => {}).then(async () => { for (const p of list) rows.push({ kind: p.kind, path: p.path || null, buf: await p.blob.arrayBuffer() }); });
      await Promise.all([ready, Draft.store('readwrite', st => rows.length ? st.put(rows, key) : st.delete(key))]);
    } catch (e) { console.warn('草稿照片沒有存到', e); }
  },
  async photos(key) {
    try { return ((await Draft.store('readonly', st => st.get(key))) || []).map(p => ({ kind: p.kind, path: p.path, blob: new Blob([p.buf], { type: 'image/jpeg' }) })); }
    catch (e) { console.warn(e); return []; }
  },
  drop(key) {
    const all = Draft.all(); if (key in all) { delete all[key]; Draft.put(all); }
    Draft.store('readwrite', st => st.delete(key)).catch(() => {});
  },
  mine() {                                   // 目前帳號的草稿，新的在前；太舊的順便清掉
    const all = Draft.all(), old = Date.now() - DRAFT_DAYS * 864e5;
    Object.keys(all).filter(k => all[k].at < old).forEach(k => { delete all[k]; Draft.drop(k); });
    return Object.entries(all).filter(([, d]) => S.user && d.uid === S.user.id).sort((a, b) => b[1].at - a[1].at);
  }
};

function drawDrafts() {
  const box = $('draftbar'); box.innerHTML = '';
  const list = S.user && $('sheet').hidden ? Draft.mine() : []; box.hidden = !list.length;
  list.slice(0, 5).forEach(([key, d]) => {
    const r = el('div', 'banner warn draftrow'), c = d.cur;
    r.append(el('div', null, `有一筆沒存完：${M.name('buildings', c.building_id)} ${c.floor} ${M.unitCode(c.unit_id)}　${M.name('items', c.item_id) || '還沒選缺失內容'}` +
      `${d.nPhoto ? `，${d.nPhoto} 張照片還沒上傳` : ''}（${fmtTime(new Date(d.at).toISOString()).slice(5)}）`));
    const go = el('button', 'btn small', '接著填'), no = el('button', 'btn ghost small', '丟掉'); go.type = no.type = 'button';
    go.onclick = () => guard(go, () => resumeDraft(key, d));
    no.onclick = () => { if (!no.dataset.arm) { no.dataset.arm = '1'; no.textContent = '再按一次丟掉'; setTimeout(() => { delete no.dataset.arm; no.textContent = '丟掉'; }, 4000); return; } Draft.drop(key); drawDrafts(); };
    const bs = el('div', 'row'); bs.append(go, no); r.appendChild(bs); box.appendChild(r);
  });
}
async function resumeDraft(key, d) {
  const c = d.cur; let row = null;
  if (!M.list('sites').some(s => s.id === c.site_id)) throw new Error('你的帳號現在看不到這個案場，沒辦法接著填');
  if (c.id) {
    const { data, error } = await sb.from('defects').select('*').eq('id', c.id); if (error) throw error;
    row = data[0];
  } else if (!S.noClientId && c.client_id) {      // 斷線時其實已經建好了：接著改那一筆，不要再新增
    const { data, error } = await sb.from('defects').select('*').eq('client_id', c.client_id); if (error && isNetErr(error)) throw error;
    row = data && data[0];
  }
  if (c.id && !row) { Draft.drop(key); drawDrafts(); throw new Error('這筆缺失已經被刪除，草稿已清掉'); }
  if (row && row.status === 'closed') { Draft.drop(key); drawDrafts(); throw new Error('這筆缺失已經結案，草稿已清掉'); }
  const changed = row && c.id && row.updated_at !== c.updated_at;
  setSite(c.site_id);
  Object.assign(S.sel, { zoneId: M.unitZone(M.get('units', c.unit_id)), typeId: c.inspect_type_id, bldId: c.building_id, floor: c.floor, unitId: c.unit_id }); saveSel();
  S.fillFilter = null;
  if (isVendor()) show('report'); else show('fill');
  const photos = await Draft.photos(key);
  await openDefect(row, { no: d.no, create: row ? null : c, draft: { key, cur: c, ui: d.ui || {}, photos }, onDone: isVendor() ? runReport : renderFill, onClose: isVendor() ? null : renderFill, canPlace: !!row && !isVendor(), onPlace: startPlacing });
  if (changed) toast('這筆在你離開後有人改過，請看一下內容再儲存');
}
