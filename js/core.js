/* 共用：資料庫連線、主資料、小工具 */
const $ = id => document.getElementById(id);
function el(tag, cls, txt) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (txt != null) e.textContent = txt;
  return e;
}
// 每個連線都有時限：工地訊號差時不會一直轉圈。上傳依檔案大小放寬（以每秒 20KB 估）
function bodySize(b) {
  if (!b) return 0; if (b.size != null) return b.size; if (b.byteLength != null) return b.byteLength;
  let n = 0; if (typeof FormData !== 'undefined' && b instanceof FormData) b.forEach(v => { n += v && v.size || 0; }); return n;
}
function timedFetch(input, init = {}) {
  const url = String((input && input.url) || input), file = /\/storage\/v1\/object\//.test(url) && !/\/sign\//.test(url), up = file && /^(POST|PUT)$/i.test(init.method || '');
  const ms = up ? 60e3 + bodySize(init.body) / 20 : file ? 180e3 : /\/auth\/v1\/token/.test(url) ? 12e3 : 30e3;
  // 已登入卻只帶公開金鑰＝登入憑證過期、又連不上換不了新的：不要用訪客身分送出去，直接當作連不上
  if (/\/(rest|storage|functions)\/v1\//.test(url) && !/\/object\/sign\/.*token=/.test(url) && S.user) {
    const au = new Headers(init.headers || {}).get('Authorization');
    if (au === 'Bearer ' + window.QC_CONFIG.key) return Promise.reject(new DOMException('連線逾時', 'TimeoutError'));
  }
  const ac = new AbortController(), h = setTimeout(() => ac.abort(new DOMException('連線逾時', 'TimeoutError')), ms);
  if (init.signal) init.signal.addEventListener('abort', () => ac.abort(init.signal.reason), { once: true });
  return fetch(input, { ...init, signal: ac.signal }).catch(e => { clearTimeout(h); throw e; });   // 收到回應後時限繼續算到內容收完；收完才到時沒有影響
}
const sb = window.supabase.createClient(window.QC_CONFIG.url, window.QC_CONFIG.key, {
  auth: { persistSession: true, autoRefreshToken: true }, global: { fetch: timedFetch }
});

// 登入憑證過期又連不上時，supabase 每個動作都會先重試換憑證 25 秒以上、而且一個排一個；這裡最多等 8 秒就回報
if (sb.auth.getSession) {
  const real = sb.auth.getSession.bind(sb.auth); let going = null;
  const down = () => ({ data: { session: null }, error: Object.assign(new Error('連線逾時'), { name: 'AuthRetryableFetchError', status: 0 }) });
  sb.auth.getSession = () => { going = going || real().finally(() => { going = null; }); let h; return Promise.race([going, new Promise(r => { h = setTimeout(() => r(down()), 8000); })]).finally(() => clearTimeout(h)); };
}

// ---- 全域狀態 ----
const S = {
  user: null,        // auth user
  profile: null,     // {id,name,role,active}
  m: {},             // 主資料（各清單）
  sel: {},           // 選戶畫面的選擇
  unitDefects: [],   // 目前這戶的缺失
};
const isAdmin = () => S.profile && S.profile.role === 'admin' && S.profile.active;   // 總管理者：所有案場
// 案管理者：帳號頁在這個案場勾了「案管理者」（27_清單各案場一份與案管理者.sql）
const isSiteAdmin = (sid = S.sel.siteId) => isAdmin() || (!!S.profile && S.profile.role === 'user' && S.profile.active &&
  (S.m.user_sites || []).some(u => u.user_id === S.user.id && u.site_id === sid && u.is_admin));
const isAnySiteAdmin = () => isAdmin() || (!!S.profile && S.profile.role === 'user' && S.profile.active &&
  (S.m.user_sites || []).some(u => u.user_id === S.user.id && u.is_admin));
const isVendor = () => !!S.profile && S.profile.role === 'vendor';   // 廠商帳號：只看自己的缺失、只能回報修繕完成

const MASTER_TABLES = ['sites', 'inspect_types', 'buildings', 'units', 'spaces', 'categories', 'items',
  'vendors', 'category_vendors', 'repair_methods', 'plans', 'plan_spaces', 'profiles'];
// 各案場一份的清單：S.all 放全部，S.m 只放目前案場的（還沒執行 27 時沒有 site_id，就全部都算）
const SITE_TABLES = ['inspect_types', 'spaces', 'categories', 'items', 'category_vendors', 'repair_methods'];
function applySite() {
  SITE_TABLES.forEach(t => { S.m[t] = (S.all[t] || []).filter(r => r.site_id == null || r.site_id === S.sel.siteId); });
}
const siteRow = () => (S.all.categories || []).some(r => 'site_id' in r) || (S.all.inspect_types || []).some(r => 'site_id' in r) ? { site_id: S.sel.siteId } : {};

// 沒有 id 的對照表：用兩個欄位一起排序分頁
const PAIR_KEYS = { category_vendors: ['category_id', 'vendor_id'], unit_spaces: ['unit_id', 'space_id'], user_sites: ['user_id', 'site_id'], user_vendors: ['user_id', 'vendor_id'] };
const fetchTable = t => PAIR_KEYS[t] ? fetchAll(() => sb.from(t).select('*').order(PAIR_KEYS[t][0]).order(PAIR_KEYS[t][1])) : fetchById(() => sb.from(t).select('*'));
// 後來才加的表：還沒執行那支 SQL 時當作沒有，不要讓整個系統壞掉；網路斷了就要報錯，不能當成沒有
const OPT_TABLES = ['unit_spaces', 'user_sites', 'user_vendors', 'zones'];
async function loadMaster() {
  const names = MASTER_TABLES.concat(OPT_TABLES);
  const got = await Promise.all(names.map(t => fetchTable(t).then(rows => ({ rows }), error => {
    if (OPT_TABLES.includes(t) && isNoTable(error)) return { rows: [], none: true };      // 只有明確是「沒有這張表」才算
    if (isNetErr(error)) throw error;
    throw new Error(t + '：' + (error.message || error));
  })));
  const m = {}, none = {}; names.forEach((t, i) => { m[t] = got[i].rows; none[t] = !!got[i].none; });
  Object.assign(S.m, m);                     // 全部讀到才換上去，讀到一半斷線不會變成半套清單
  S.all = {}; SITE_TABLES.forEach(t => { S.all[t] = m[t]; });
  applySite();
  S.noUnitSpaces = none.unit_spaces;         // 3_戶別空間.sql
  S.noUserSites = none.user_sites;           // 23_案場權限.sql：管理者拿到全部，其他人只拿到自己的
  S.noUserVendors = none.user_vendors;       // 26_廠商帳號多家公司.sql：還沒執行時一個帳號只對一家
  S.noZones = none.zones;                    // 12_專有公設.sql：還沒執行時就當作只有一區，畫面跟以前一樣
  S.noSpaceZones = S.noZones || (S.all.spaces.length > 0 && !('zone_ids' in S.all.spaces[0]));   // 16_空間別分區.sql 還沒執行
  S.noItemZones = S.noZones || (S.all.items.length > 0 && !('zone_id' in S.all.items[0]));       // 18_缺失內容各區一份.sql 還沒執行
}
const bySort = (a, b) => (a.sort ?? 0) - (b.sort ?? 0) || String(a.name ?? a.code ?? '').localeCompare(String(b.name ?? b.code ?? ''), 'zh-Hant', { numeric: true });
const act = rows => rows.filter(r => r.active !== false);
const M = {
  list: (t, onlyActive = true) => (onlyActive ? act(S.m[t]) : S.m[t]).slice().sort(bySort),
  get: (t, id) => S.m[t].find(r => r.id === id) || (S.all && S.all[t] ? S.all[t].find(r => r.id === id) : undefined),
  name: (t, id) => { const r = M.get(t, id); return r ? (r.name ?? r.code) : ''; },
  unitCode: id => { const u = M.get('units', id); return u ? u.code : ''; },
  userName: id => { const p = S.m.profiles.find(p => p.id === id); return p ? (p.name || p.email || '') : ''; },
  itemsOf: (cid, zid) => M.list('items').filter(i => i.category_id === cid && M.itemIn(i, zid)),   // zid 有給：只列這一區的缺失內容
  // 缺失內容各區一份（items.zone_id）；還沒執行 18 的舊資料照 zone_ids，再舊的每區都有
  itemIn: (i, zid) => !zid || (i.zone_id != null ? i.zone_id === zid : M.inZone(i, zid)),
  vendorsOfCat: cid => S.m.category_vendors.filter(cv => cv.category_id === cid).sort((a, b) => a.sort - b.sort)
    .map(cv => M.get('vendors', cv.vendor_id)).filter(v => v && v.active !== false),
  // 空間別是一份總清單（可分專有戶／公設）；每戶設定了哪些空間，填寫時就只出現那些（＋全室）。這戶沒設定時，改看平面圖標記；都沒有就顯示這一區全部。
  spacesFor: (unitId, floor, keepId) => {
    const zid = M.unitZone(M.get('units', unitId)), all = M.list('spaces').filter(sp => M.inZone(sp, zid) || sp.id === keepId); const plan = typeof pickPlan === 'function' ? pickPlan(unitId, floor) : null;
    const bound = new Set(S.m.unit_spaces.filter(m => m.unit_id === unitId).map(m => m.space_id));
    if (bound.size) return all.filter(sp => bound.has(sp.id) || sp.id === keepId);         // 這戶有設定：只出現勾選的
    const ids = new Set(plan ? S.m.plan_spaces.filter(m => m.plan_id === plan.id).map(m => m.space_id) : []);
    if (!ids.size) return all;
    return all.filter(sp => ids.has(sp.id) || sp.name === '全室' || sp.id === keepId);
  },
  // floor 有給：只列這層有的戶別／使用空間（沒設定樓層＝每層都有）
  unitsOf: (bid, floor) => M.list('units').filter(u => u.building_id === bid && (floor == null || !(u.floors || []).length || u.floors.includes(floor))),
  buildingsOf: (sid, zid) => M.list('buildings').filter(b => b.site_id === sid && (zid == null || M.bldZone(b) === zid)),
  // 專有戶／公設：一棟只屬一區（沒設定＝第一區），兩區可以各有同名的棟；戶別跟著棟；檢查類型、工項可屬多區（沒勾＝每區都有）
  bldZone: b => b ? (b.zone_id || (M.list('zones')[0] || {}).id || null) : null,
  // 兩區有同名的棟時，名稱後面加註區分（例：A棟（公設））
  bldLabel: (b, list) => b.name + (list.some(x => x !== b && x.name === b.name) ? `（${M.name('zones', M.bldZone(b))}）` : ''),
  unitZone: u => u ? M.bldZone(M.get('buildings', u.building_id)) : null,
  inZone: (r, zid) => !zid || !(r.zone_ids || []).length || r.zone_ids.includes(zid),
  typesOf: zid => M.list('inspect_types').filter(t => M.inZone(t, zid)),
  catsOf: zid => M.list('categories').filter(c => M.inZone(c, zid)),
  unitLabel: zid => (M.get('zones', zid) || {}).unit_label || '戶別',
};

// ---- 小工具 ----
// 樓層輸入：逗號、頓號、空白、句點、斜線都當分隔；只打數字的補 F（1.2.R → 1F、2F、R）
// 範圍用 ~：B1F~B3F → B1F、B2F、B3F；1~19 → 1F…19F。數字前後文字不同（R1F~PRF）就沒辦法展開，回傳 bad
function parseFloors(str) {
  const out = [], bad = [];
  const fix = x => /^\d+$/.test(x) ? x + 'F' : x;
  String(str || '').split(/[,，、\s.。．\/／;；]+/).map(x => x.trim()).filter(Boolean).forEach(tok => {
    const r = tok.split(/[~～]/);
    if (r.length === 1) { out.push(fix(tok)); return; }
    const m1 = fix(r[0]).match(/^(\D*)(\d+)(\D*)$/), m2 = fix(r[1]).match(/^(\D*)(\d+)(\D*)$/);
    if (r.length !== 2 || !m1 || !m2 || m1[1] !== m2[1] || m1[3] !== m2[3]) { bad.push(tok); return; }
    const a = Number(m1[2]), b = Number(m2[2]), st = a <= b ? 1 : -1;
    for (let i = a; st > 0 ? i <= b : i >= b; i += st) out.push(m1[1] + i + m1[3]);
  });
  out.bad = bad; return out;
}
function toast(m) {
  const t = $('toast'); t.textContent = m; t.classList.add('show');
  clearTimeout(t._h); t._h = setTimeout(() => t.classList.remove('show'), Math.min(8000, Math.max(2200, String(m).length * 130)));   // 字多的停久一點
}
const pad = n => String(n).padStart(2, '0');
function today(plusDays = 0) {                       // 本地日期（台灣時間），不用 UTC
  const d = new Date(); d.setDate(d.getDate() + plusDays);
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
}
function fmtTime(iso) {
  if (!iso) return '';
  const d = new Date(iso);
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}
function chips(box, rows, currentId, onpick, opt = {}) {
  box.innerHTML = '';
  rows.forEach(r => {
    const b = el('button', 'chip' + (r.id === currentId ? ' on' : ''), opt.label ? opt.label(r) : (r.name ?? r.code));
    b.type = 'button'; b.onclick = () => onpick(r); box.appendChild(b);
  });
  if (!rows.length && opt.empty) box.appendChild(el('span', 'hint', opt.empty));
}
function fillSelect(sel, rows, current, firstLabel, label = r => r.name ?? r.code) {
  sel.innerHTML = '';
  if (firstLabel != null) { const o = el('option', null, firstLabel); o.value = ''; sel.appendChild(o); }
  rows.forEach(r => { const o = el('option', null, label(r)); o.value = r.id; sel.appendChild(o); });
  sel.value = current == null ? '' : String(current);
}
// 雲端閘道回的錯誤頁（502／503／504）：不是資料庫的回答，也不知道有沒有存到
const isGateErr = e => !(e && e.code) && /<html|<!doctype|Bad Gateway|Service (Temporarily )?Unavailable|Gateway Time-?out|is not valid JSON|Unexpected token/i.test((e && e.message) || '');
// 網路斷線或逾時：不知道雲端到底有沒有收到
const isNoTable = e => !!e && (['42P01', 'PGRST205'].includes(e.code) || /relation .* does not exist|Could not find the table/i.test(e.message || ''));
const isNetErr = e => isGateErr(e) || /Failed to fetch|NetworkError|Load failed|network connection|TimeoutError|AbortError|aborted|連線逾時|fetch failed/i.test(((e && e.name) || '') + ' ' + ((e && e.message) || e));
const isDup = e => !!e && (e.code === '23505' || /duplicate key|unique constraint/i.test(e.message || ''));
function errMsg(e) {
  const m = (e && (e.message || e.error_description)) || String(e);
  if (/連線逾時|TimeoutError|AbortError|aborted/i.test(m)) return '網路太慢，雲端沒有回應，請再試一次。';
  if (isGateErr(e)) return '雲端暫時沒有回應，請稍後再試一次。';
  if (isNetErr(e)) return '連不上雲端，請確認網路。';
  if (/statement timeout/i.test(m)) return '雲端忙不過來，請再試一次；一直這樣請縮小查詢範圍。';
  if (/JWT expired|invalid JWT|JWT/i.test(m)) { if (typeof needRelogin === 'function') needRelogin(); return '登入已過期，請重新登入。'; }
  if (/foreign key/i.test(m)) return '選的項目已被合併或刪除，請重新整理頁面再選一次。';
  if (/row-level security|permission denied/i.test(m)) return '沒有這個操作的權限。';
  if (/duplicate key|unique constraint/i.test(m)) return '已經有同名的項目了（可能在「已停用」裡）。';
  return m;
}
async function guard(btn, fn) {          // 按鈕處理：防連點、顯示錯誤
  if (btn.dataset.busy) return;
  btn.dataset.busy = '1'; const old = btn.innerHTML; btn.classList.add('busy');
  btn.innerHTML = '<span class="spin"></span>處理中…';
  try { return await fn(); }
  catch (e) { console.warn(e); toast(errMsg(e)); }
  finally { delete btn.dataset.busy; btn.classList.remove('busy'); btn.innerHTML = old; }
}

// ---- 私有檔案的暫時網址（登入者才拿得到）----
const urlCache = new Map();           // key → { url, exp }；網址 8 小時有效，7 小時後重新簽
async function signedUrls(bucket, paths) {
  const now = Date.now(); const fresh = p => { const c = urlCache.get(bucket + '/' + p); return c && c.exp > now; };
  const need = [...new Set(paths.filter(p => p && !fresh(p)))];
  if (need.length) {
    const { data, error } = await sb.storage.from(bucket).createSignedUrls(need, 60 * 60 * 8);
    if (error) throw error;
    (data || []).forEach(d => { if (d.signedUrl) urlCache.set(bucket + '/' + d.path, { url: d.signedUrl, exp: now + 7 * 3600e3 }); });
  }
  return paths.map(p => (urlCache.get(bucket + '/' + p) || {}).url || '');
}
// 上傳照片後寫資料表。path 由呼叫的地方固定給同一個：重試時同一張照片不會變成兩張
const newPhotoPath = (defectId, kind) => `${defectId}/${kind}_${Date.now()}_${Math.random().toString(36).slice(2, 7)}.jpg`;
async function uploadPhoto(defectId, kind, blob, path = newPhotoPath(defectId, kind), retry = false) {
  const find = async () => { const r = await sb.from('defect_photos').select('*').eq('path', path).order('id').limit(1); if (r.error) throw r.error; return r.data[0]; };
  if (retry) { const old = await find(); if (old) return old; }     // 上次其實有存進去，只是沒收到回應
  const up = await sb.storage.from('photos').upload(path, blob, { contentType: 'image/jpeg' });
  if (up.error && !/already exists|Duplicate/i.test((up.error.message || '') + (up.error.error || ''))) throw up.error;
  const ins = await sb.from('defect_photos').insert({ defect_id: defectId, kind, path, created_by: S.user.id }).select().single();
  if (ins.error) {
    if (isDup(ins.error)) { const old = await find(); if (old) return old; }
    if (!isNetErr(ins.error)) await sb.storage.from('photos').remove([path]);   // 確定沒寫進資料表才刪檔；斷線時不知道，留著給重試用
    throw ins.error;
  }
  return ins.data;
}
// 新增一筆缺失。client_id 是這張表單的編號：斷線重送時資料庫認得出是同一筆，不會變兩筆（28_速度與防呆.sql）
const uuid = () => (window.crypto && crypto.randomUUID) ? crypto.randomUUID()
  : 'xxxxxxxx-xxxx-4xxx-8xxx-xxxxxxxxxxxx'.replace(/x/g, () => Math.floor(Math.random() * 16).toString(16));
async function insertDefect(row, clientId) {
  const put = r => sb.from('defects').insert(r).select().single();
  let r = await put(S.noClientId ? row : { ...row, client_id: clientId });
  if (r.error && !S.noClientId && /client_id/.test(r.error.message || '') && !isDup(r.error)) { S.noClientId = true; r = await put(row); }   // 還沒執行 28
  if (r.error && isDup(r.error)) {
    const old = await sb.from('defects').select('*').eq('client_id', clientId).limit(1); if (old.error) throw old.error;
    if (old.data[0]) return { row: old.data[0], existed: true };
  }
  if (r.error) throw r.error;
  return { row: r.data, existed: false };
}
// 刪雲端檔案；失敗只提示，不擋主要動作
async function removeFiles(bucket, paths) {
  if (!paths.length) return;
  const { error } = await sb.storage.from(bucket).remove(paths);
  if (error) { console.warn(error); toast('資料已刪除，但雲端檔案沒刪乾淨（不影響使用）'); }
}
const PHOTO_PICK_MAX = 20, PHOTO_FILE_MAX = 40 * 1024 * 1024;
const signedUrl = async (bucket, path) => (await signedUrls(bucket, [path]))[0];

// ---- 照片壓縮（長邊 1280px、JPEG）----
function compressImage(file, maxSide = 1280, quality = 0.72) {
  return new Promise((resolve, reject) => {
    const url = URL.createObjectURL(file); const img = new Image();
    img.onload = () => {
      const s = Math.min(1, maxSide / Math.max(img.width, img.height));
      const c = document.createElement('canvas'); c.width = Math.round(img.width * s); c.height = Math.round(img.height * s);
      c.getContext('2d').drawImage(img, 0, 0, c.width, c.height);
      URL.revokeObjectURL(url);
      c.toBlob(b => b ? resolve(b) : reject(new Error('照片處理失敗')), 'image/jpeg', quality);
    };
    img.onerror = () => { URL.revokeObjectURL(url); reject(new Error('無法讀取這張照片')); };
    img.src = url;
  });
}

// ---- 分頁抓全部（雲端一次最多給 1000 筆，超過不會報錯、只會少）----
async function fetchAll(makeQuery) {
  const out = []; const size = 1000;
  for (let from = 0; ; from += size) {
    const { data, error } = await makeQuery().range(from, from + size - 1);
    if (error) throw error;
    out.push(...data);
    if (data.length < size) break;
  }
  return out;
}
// 有 id 的表：從上一頁最後一筆接著抓，抓的途中有人新增、刪除也不會漏或重複
async function fetchById(makeQuery, asc = true) {
  const out = []; const size = 1000; let last = null;
  for (;;) {
    let qy = makeQuery().order('id', { ascending: asc }).limit(size);
    if (last != null) qy = asc ? qy.gt('id', last) : qy.lt('id', last);
    const { data, error } = await qy;
    if (error) throw error;
    out.push(...data);
    if (data.length < size) return out;
    last = data[data.length - 1].id;
  }
}

// ---- 返回鍵：手機的「返回」關掉最上面那一層，不會整個離開系統 ----
// 有東西開著時多放一筆瀏覽紀錄當墊子；關的時候不退回（退回是非同步的，會跟下一個開啟打架），墊子留給下一次用
const Layers = [];
let navBack = null;                                   // 沒有任何一層開著時按返回：由 main.js 決定（填寫→選戶）
function backPad() { try { if (!(history.state && history.state.qc)) history.pushState({ qc: 1 }, ''); } catch (e) { /* ignore */ } }
function openLayer(onBack) {                          // onBack() 關掉自己；回傳 false＝先不關（例如要再按一次確認）
  const L = { onBack }; Layers.push(L); backPad();
  return () => { const i = Layers.indexOf(L); if (i >= 0) Layers.splice(i, 1); };
}
window.addEventListener('popstate', () => {
  if (history.state && history.state.qc) return;
  const top = Layers[Layers.length - 1];
  if (top) { top.onBack(); backPad(); return; }
  if (navBack && navBack()) return;
  try { history.back(); } catch (e) { /* ignore */ }
});
// 不能中斷的動作（批次匯入…）：蓋住整個畫面，做完才放開
function busyOverlay(text) {
  const ov = el('div', 'overlay busyov'), box = el('div', 'card'), t = el('b', null, text), n = el('div', 'hint', '請不要關閉畫面');
  box.append(t, n); ov.appendChild(box); document.body.appendChild(ov);
  const off = openLayer(() => { toast('還在處理，請等它做完'); return false; });
  return { set: m => { n.textContent = m; }, close: () => { off(); ov.remove(); } };
}

// ---- 放在照相 app 裡用（WebView）：網頁跟 app 之間的約定，見 docs/放進照相app_整合說明.md ----
// app 有支援哪些功能：網址加 ?app=saveFile,camera,openUrl，或在網頁載入前設 window.QC_APP = { saveFile:true, … }
const APP_CAPS = (() => { const v = new URLSearchParams(location.search).get('app'), o = {}; if (v != null && window.ReactNativeWebView) v.split(',').forEach(k => { o[k.trim()] = true; }); return o; })();
const appCfg = () => window.QC_APP || APP_CAPS;
const inApp = () => !!(window.QC_APP || window.ReactNativeWebView);
function appPost(msg) {
  const s = JSON.stringify(msg);
  if (window.ReactNativeWebView) window.ReactNativeWebView.postMessage(s);
  else if (typeof appCfg().post === 'function') appCfg().post(s);
  else throw new Error('這個 app 還沒接好，請用手機瀏覽器打開系統再試');
}
const appWait = new Map();
function appSaveFile(blob, name) {                   // 分段轉成 base64 交給 app；app 存好後回 QC.reply({id, ok})
  const id = uuid(), PART = 768 * 1024, parts = Math.max(1, Math.ceil(blob.size / PART));
  const b64 = b => new Promise((res, rej) => { const r = new FileReader(); r.onload = () => res(String(r.result).split(',')[1] || ''); r.onerror = () => rej(r.error); r.readAsDataURL(b); });
  return new Promise((res, rej) => {
    const h = setTimeout(() => { appWait.delete(id); rej(new Error('檔案沒有存成功：app 沒有回應')); }, 120e3);
    appWait.set(id, r => { clearTimeout(h); appWait.delete(id); r.ok ? res() : rej(new Error('檔案沒有存成功' + (r.error ? '：' + r.error : ''))); });
    (async () => {
      for (let i = 0; i < parts; i++) appPost({ type: 'qc-save-file', id, name, mime: blob.type, size: blob.size, part: i + 1, parts, data: await b64(blob.slice(i * PART, (i + 1) * PART)) });
    })().catch(e => { clearTimeout(h); appWait.delete(id); rej(e); });
  });
}
// 所有匯出都走這裡：瀏覽器＝下載；app 裡＝交給 app 存（存好才算完成）
async function saveFile(blob, name) {
  if (inApp()) {
    if (!appCfg().saveFile) throw new Error('這個 app 還不能存檔案，請用手機瀏覽器打開系統匯出');
    return appSaveFile(blob, name);
  }
  const a = document.createElement('a'); a.href = URL.createObjectURL(blob); a.download = name; document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(a.href), 60e3);
}
const XLSX_MIME = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
const LIB = { ExcelJS: 'https://cdnjs.cloudflare.com/ajax/libs/exceljs/4.4.0/exceljs.min.js', XLSX: 'https://cdnjs.cloudflare.com/ajax/libs/xlsx/0.18.5/xlsx.full.min.js',
  JSZip: 'https://cdnjs.cloudflare.com/ajax/libs/jszip/3.10.1/jszip.min.js', jspdf: 'https://cdnjs.cloudflare.com/ajax/libs/jspdf/2.5.1/jspdf.umd.min.js' };
const libWait = {};
function needLib(name) {                             // 用到才載入；載入失敗可以再按一次重試
  if (window[name]) return Promise.resolve();
  return libWait[name] || (libWait[name] = new Promise((res, rej) => {
    const t = document.createElement('script'); t.src = LIB[name]; t.onload = res;
    t.onerror = () => { t.remove(); rej(new Error('元件載入失敗，請確認網路後再按一次')); }; document.head.appendChild(t);
  }).finally(() => { delete libWait[name]; }));
}

let viewerOff = () => {};
function closeViewer() { $('viewer').hidden = true; viewerOff(); viewerOff = () => {}; }
// 看大圖；onDelete 有給才出現「刪除」，要按兩次才算數
function showViewer(url, onDelete, onEdit) {
  $('viewer-img').src = url; $('viewer').hidden = false;
  viewerOff(); viewerOff = openLayer(closeViewer);
  const ed = $('viewer-edit'); ed.hidden = !onEdit; ed.onclick = e => { e.stopPropagation(); closeViewer(); onEdit(); };
  const d = $('viewer-del'); d.hidden = !onDelete; delete d.dataset.arm; d.textContent = '刪除這張照片';
  d.onclick = e => {
    e.stopPropagation();
    if (!d.dataset.arm) { d.dataset.arm = '1'; d.textContent = '再按一次確定刪除'; return; }
    closeViewer(); onDelete();
  };
}
$('viewer').onclick = e => { if (e.target.id !== 'viewer-del' && e.target.id !== 'viewer-edit') closeViewer(); };

const STATUS = { todo: '待修', fixed: '已修繕', signing: '待簽認', closed: '結案' };
const isNofix = d => d.status === 'fixed' && d.close_type === '不修';   // 提出不修、等複驗確認
const statusText = d => isNofix(d) ? '不修待確認' : STATUS[d.status];
const needSign = typeId => !!(M.get('inspect_types', typeId) || {}).need_sign;   // 這個檢查類型複驗後要客戶簽認

// 簽名板：回傳簽名 JPEG（白底黑字），取消回傳 null
function openSignPad(title) {
  const ov = $('signpad'), cv = $('sp-canvas');
  $('sp-title').textContent = title || '請客戶在框內簽名';
  ov.hidden = false;
  const r = cv.getBoundingClientRect(), dpr = Math.min(window.devicePixelRatio || 1, 2);
  cv.width = Math.round(r.width * dpr); cv.height = Math.round(r.height * dpr);
  const g = cv.getContext('2d');
  const clear = () => { g.fillStyle = '#fff'; g.fillRect(0, 0, cv.width, cv.height); inked = 0; };
  let inked = 0, last = null; clear();
  g.strokeStyle = '#111'; g.lineWidth = 2.6 * dpr; g.lineCap = 'round'; g.lineJoin = 'round';
  const pt = e => { const b = cv.getBoundingClientRect(); return [(e.clientX - b.left) * dpr, (e.clientY - b.top) * dpr]; };
  cv.onpointerdown = e => { e.preventDefault(); cv.setPointerCapture(e.pointerId); last = pt(e); g.beginPath(); g.arc(last[0], last[1], g.lineWidth / 2, 0, 7); g.fillStyle = '#111'; g.fill(); inked++; };
  cv.onpointermove = e => { if (!last) return; const p = pt(e); g.beginPath(); g.moveTo(...last); g.lineTo(...p); g.stroke(); inked += Math.hypot(p[0] - last[0], p[1] - last[1]); last = p; };
  cv.onpointerup = cv.onpointercancel = () => { last = null; };
  return new Promise(res => {
    let armed = false;
    const off = openLayer(() => { if (inked && !armed) { armed = true; toast('簽名還沒確認，再按一次返回就取消'); return false; } end(null); });
    const end = v => { off(); ov.hidden = true; cv.onpointerdown = cv.onpointermove = cv.onpointerup = cv.onpointercancel = null; res(v); };
    $('sp-clear').onclick = clear;
    $('sp-cancel').onclick = () => end(null);
    $('sp-ok').onclick = () => {
      if (inked < 30 * dpr) { toast('請先簽名'); return; }
      const w = Math.min(cv.width, 1000), h = Math.round(cv.height * w / cv.width);   // 存檔不超過 1000px 寬
      const o = document.createElement('canvas'); o.width = w; o.height = h; o.getContext('2d').drawImage(cv, 0, 0, w, h);
      o.toBlob(b => end(b), 'image/jpeg', 0.85);
    };
  });
}

// 平面圖顯示大小：寬度填滿，但高度不超過畫面的一定比例（直長的圖不會拉很長）
function fitPlan(box, img, vh) {
  const fit = () => {
    if (!img.naturalWidth || box.hidden) return;
    box.style.width = '';
    const full = box.parentElement.clientWidth; if (!full) return;   // 畫面還沒顯示
    const maxH = Math.max(260, window.innerHeight * vh);
    box.style.width = Math.min(full, maxH * img.naturalWidth / img.naturalHeight) + 'px';
  };
  img.addEventListener('load', fit); window.addEventListener('resize', fit);
  return fit;
}
const fitMainPlan = fitPlan($('plan'), $('planimg'), 0.6);
const fitMiniPlan = fitPlan($('sh-mini'), $('sh-miniimg'), 0.32);

// 簽認紀錄（24_簽認紀錄.sql）：記下這次簽名涵蓋哪些缺失和當時的內容；資料表還沒建就略過
async function recordSign(rows, name, date, path, nos = {}) {
  if (!rows.length) return true;
  const d0 = rows[0];
  const snapshot = rows.map(d => ({ id: d.id, 編號: nos[d.id] || d.id, 空間: M.name('spaces', d.space_id), 工項: M.name('categories', d.category_id),
    缺失內容: M.name('items', d.item_id), 說明: d.description || '', 結案方式: d.close_type || '複驗合格' }));
  const put = () => sb.from('sign_records').insert({ site_id: d0.site_id, inspect_type_id: d0.inspect_type_id, unit_id: d0.unit_id, floor: d0.floor,
    defect_ids: rows.map(d => d.id), snapshot, signed_name: name, signed_date: date, sign_path: path || null, by_user: S.user.id });
  let { error } = await put(); if (error && isNetErr(error)) ({ error } = await put());
  if (error) console.warn('簽認紀錄沒有寫入：', errMsg(error));
  return !error || /does not exist|schema cache|Could not find/i.test(error.message || '');   // 資料表還沒建不算失敗
}
