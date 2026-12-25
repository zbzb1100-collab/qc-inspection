/* 登入、畫面切換、啟動 */
const SCREENS = ['pick', 'fill', 'report', 'jobs', 'admin'];
let screenNow = '';
navBack = () => {                                     // 沒有東西開著時按手機的返回：填寫頁回選戶，其他頁照瀏覽器的
  if (screenNow !== 'fill' || $('app').hidden || !$('login').hidden) return false;
  S.placing = null; show('pick'); return true;
};
function show(name) {
  screenNow = name; if (name === 'fill') backPad();
  drawDrafts();
  SCREENS.forEach(s => { $('s-' + s).hidden = s !== name; $('t-' + s).classList.toggle('on', s === name); });
  document.querySelector('main').scrollTop = 0;
  const b = S.sel && M.get('buildings', S.sel.bldId), u = S.sel && M.get('units', S.sel.unitId);
  $('crumb').textContent = { pick: '選戶', fill: b && u ? `${b.name} ${S.sel.floor} ${u.code}` : '填寫', report: '報表', jobs: '驗屋報告', admin: '管理' }[name];
  const run = { pick: renderPick, fill: renderFill, report: async () => { initReportFilters(); await runReport(); }, jobs: renderJobs, admin: async () => renderAdmin() }[name];
  Promise.resolve(run()).catch(e => { console.error(e); toast(errMsg(e)); });
}
SCREENS.forEach(s => $('t-' + s).onclick = () => {
  if (s === 'fill' && !S.sel.unitId) { toast('請先在「選戶」選好戶別'); return; }
  show(s);
});

function showLogin(msg, ok) {
  $('boot').hidden = true; $('login').classList.remove('again');
  $('app').hidden = true; $('login').hidden = false; $('l-err').textContent = msg || ''; $('l-err').classList.toggle('ok', !!ok); $('l-pass').value = '';
}
try { const m = localStorage.getItem('qc-email'); if (m) { $('l-email').value = m; $('l-remember').checked = true; } } catch (e) {}
$('l-eye').onclick = () => { const p = $('l-pass'), show = p.type === 'password'; p.type = show ? 'text' : 'password'; $('l-eye').classList.toggle('on', show); $('l-eye').setAttribute('aria-label', show ? '隱藏密碼' : '顯示密碼'); };
$('login-form').onsubmit = async e => {
  e.preventDefault();
  const btn = $('l-go'); $('l-err').textContent = ''; $('l-err').classList.remove('ok');
  await guard(btn, async () => {
    await outWait;                                     // 前一次登出還沒做完就先等，不然會把剛登入的又清掉
    const { data, error } = await sb.auth.signInWithPassword({ email: $('l-email').value.trim(), password: $('l-pass').value });
    if (error) { $('l-err').textContent = /Invalid login/i.test(error.message) ? '帳號或密碼錯誤' : errMsg(error); return; }
    try { if ($('l-remember').checked) localStorage.setItem('qc-email', $('l-email').value.trim()); else localStorage.removeItem('qc-email'); } catch (e) {}
    if (S.user && $('login').classList.contains('again') && data.user.id === S.user.id) { $('login').hidden = true; $('login').classList.remove('again'); toast('已重新登入，剛才的內容還在'); return; }
    if (S.user) resetApp();
    await enter(data.user);
  });
};
// 申請帳號：建好的帳號先停用（19_申請帳號.sql），管理者在後台「帳號」開通
const showApply = on => { $('login-form').hidden = on; $('apply-form').hidden = !on; $('a-err').textContent = ''; (on ? $('a-name') : $('l-email')).focus(); };
$('l-apply').onclick = () => { $('a-email').value = $('l-email').value.trim(); showApply(true); };
$('a-back').onclick = () => showApply(false);
$('apply-form').onsubmit = async e => {
  e.preventDefault();
  const err = $('a-err'); err.textContent = '';
  const name = $('a-name').value.trim(), email = $('a-email').value.trim(), pw = $('a-pass').value;
  if (pw !== $('a-pass2').value) { err.textContent = '兩次輸入的密碼不一樣'; return; }
  await guard($('a-go'), async () => {
    const { data, error } = await sb.auth.signUp({ email, password: pw, options: { data: { name } } });
    if (error) {
      err.textContent = /already|registered|exists/i.test(error.message) ? '這個 Email 已經申請過了，請直接登入，或請管理者幫你開通。'
        : /not allowed|disabled/i.test(error.message) ? '目前沒有開放申請，請聯絡管理者。'
        : /password/i.test(error.message) ? '密碼太簡單，至少要 6 碼。' : errMsg(error);
      return;
    }
    if (data && data.session) await sb.auth.signOut({ scope: 'local' });   // 申請完不要直接登入，等開通
    ['a-name', 'a-pass', 'a-pass2'].forEach(id => { $(id).value = ''; });
    $('l-email').value = email; showApply(false);
    showLogin(`已送出申請（${email}）。請等管理者開通後，再用這組 Email 和密碼登入。`, true);
  });
};
let logoutArm = 0;
$('userbtn').onclick = async () => {
  const b = $('userbtn');
  if (!logoutArm) { logoutArm = setTimeout(() => { logoutArm = 0; b.textContent = S.profile ? S.profile.name || S.profile.email : ''; }, 3000); b.textContent = '登出？'; return; }
  clearTimeout(logoutArm); logoutArm = 0; showLogin(); logout();
};

// 只登出這台（scope: local）：同一個帳號在其他手機上的登入不受影響
// 畫面先登出，不等網路；沒網路時 supabase 不會清掉這台的登入狀態，要自己清，不然下一個人打開還是前一個人的帳號
let outWait = Promise.resolve();
function logout() {
  resetApp(); S.user = null;
  const wipe = () => { try { Object.keys(localStorage).filter(k => /^sb-.*-auth-token/.test(k)).forEach(k => localStorage.removeItem(k)); } catch (e) { /* ignore */ } };
  // 伺服器上的這次登入也作廢：先拿出登入憑證再清，送出去就好、不等結果
  try { const k = Object.keys(localStorage).find(x => /^sb-.*-auth-token$/.test(x)), t = k && JSON.parse(localStorage.getItem(k)).access_token;
    if (t) fetch(window.QC_CONFIG.url + '/auth/v1/logout?scope=local', { method: 'POST', keepalive: true, headers: { apikey: window.QC_CONFIG.key, Authorization: 'Bearer ' + t } }).catch(() => {}); } catch (e) { /* ignore */ }
  wipe(); outWait = sb.auth.signOut({ scope: 'local' }).then(r => { if (r && r.error) wipe(); }, e => { console.warn(e); wipe(); });
  return Promise.race([outWait, new Promise(r => setTimeout(r, 1500))]);
}
function resetApp() {                                 // 換人登入：前一個人的表單和畫面都收掉（沒存完的已在草稿裡，本人再登入時看得到）
  if (cur) { saveDraft(); cur.draftKey = 'none'; closeSheet(); }
  S.unitSigns = {}; S.unitDefects = []; fillShown = ''; reportRows = [];
}
// 登入過期（換手機、被系統清掉）：登入畫面蓋在上面，下面正在填的表單不動，登入後接著做
function needRelogin() {
  if (!S.user || $('app').hidden || $('login').classList.contains('again')) return;
  saveDraft();
  $('login').classList.add('again'); $('login').hidden = false; $('l-pass').value = ''; $('login-form').hidden = false; $('apply-form').hidden = true;
  $('l-err').textContent = '登入已過期，請重新登入。剛才填的內容還在。'; if (S.profile && S.profile.email) $('l-email').value = S.profile.email;
}
function bootWait(msg, retry) {                       // 開啟中／讀取失敗：網路不好時不要把人登出，給他重試
  const b = $('boot'); b.hidden = false; b.innerHTML = ''; const c = el('div', 'card stack'); b.appendChild(c);
  if (!retry) { const t = el('b'); t.innerHTML = '<span class="spin"></span>'; t.append(msg); c.appendChild(t); return; }
  const go = el('button', 'btn block', '再試一次'), out = el('button', 'btn ghost block', '用別的帳號登入');
  go.onclick = () => guard(go, retry); out.onclick = () => { showLogin(); logout(); };
  c.append(el('b', null, msg), go, out);
}

async function enter(user) {
  S.user = user; $('login').hidden = true; $('login').classList.remove('again'); bootWait('讀取資料中…');
  try { await loadMaster(); }
  catch (e) { console.error(e); if (/JWT/i.test(e.message || '')) { await logout(); showLogin('登入已過期，請重新登入。'); return; } bootWait('讀取資料失敗：' + errMsg(e), () => enter(user)); return; }
  S.profile = S.m.profiles.find(p => p.id === user.id);
  if (!S.profile || !S.profile.active) {
    await logout(); showLogin(S.profile && S.profile.pending ? '帳號申請已收到，還在等管理者開通。' : '這個帳號已停用或尚未啟用，請聯絡管理者。'); return;
  }
  S.sel = loadSel(); normalizeSel();
  $('boot').hidden = true; $('login').hidden = true; $('app').hidden = false;
  $('userbtn').textContent = S.profile.name || S.profile.email || '我';
  $('t-admin').hidden = !isAnySiteAdmin();
  { const w = isAnySiteAdmin() ? S.m.profiles.filter(p => p.pending && !p.active).length : 0; if (w) setTimeout(() => toast(`有 ${w} 個帳號申請等你開通（管理 → 帳號）`), 600); }
  $('t-jobs').hidden = isVendor();
  show(isVendor() ? 'report' : 'pick');   // 廠商一進來就看自己的缺失清單
}

async function boot() {
  if (window.__lost) return;                         // 有程式沒載到：畫面停在「重新載入」（index.html）
  bootWait('開啟中…');
  try {
    const { data, error } = await sb.auth.getSession();
    if (error && isNetErr(error)) throw error;
    if (data && data.session) await enter(data.session.user); else showLogin();
  } catch (e) { console.error(e); bootWait('無法連線：' + errMsg(e), boot); }
}
sb.auth.onAuthStateChange((ev, session) => setTimeout(() => {      // 不能在這個回呼裡直接呼叫 supabase（會卡住），所以延後
  if (ev === 'SIGNED_OUT' && S.user) needRelogin();
}, 0));
boot();

// ---- 給照相 app 呼叫的接口（docs/放進照相app_整合說明.md）----
window.QC = {
  version: 1,
  // 照片放進目前開著的缺失表單；可以給 File／Blob，或 data:image/jpeg;base64,... 字串
  // defectId（選填）：qc-camera 給的編號。跟現在開著的不是同一筆就不收，免得照片放錯缺失
  // 做完會發 qc-photos-result { kind, n }：n 是放進幾張，0＝沒放進去，app 請保留原照片
  async addPhotos(list, kind = 'before', defectId) {
    kind = kind === 'after' ? 'after' : 'before';
    const tell = n => { if (inApp()) try { appPost({ type: 'qc-photos-result', kind, n }); } catch (e) { /* ignore */ } return n; };
    if (!canAddPhoto(kind) || (kind === 'after' && !cur.id)) { toast('請先打開一筆缺失再拍照'); return tell(0); }
    if (defectId !== undefined && String(defectId || '') !== String(cur.id || '')) { toast('這些照片是另一筆缺失的，沒有放進來'); return tell(0); }
    const files = [].concat(list).map(x => {
      if (typeof x !== 'string') return x;
      const m = x.match(/^data:([^;,]+);base64,(.*)$/s); if (!m) return null;
      const bin = atob(m[2]), u = new Uint8Array(bin.length); for (let i = 0; i < bin.length; i++) u[i] = bin.charCodeAt(i);
      return new Blob([u], { type: m[1] });
    }).filter(Boolean);
    return addPhotoFiles(files, kind, tell);
  },
  // app 存檔結果：{ id, ok, error }
  reply(r) { const f = r && appWait.get(r.id); if (f) f(r); },
  // 手機返回鍵：有東西可以關就關掉並回傳 true；回傳 false＝app 自己處理（離開這個畫面）
  back() {
    const top = Layers[Layers.length - 1];
    if (top) { top.onBack(); return true; }
    return !!navBack();
  },
  // app 已經有同一個 Supabase 專案的登入時，直接帶進來，不用再登入一次
  async setSession(t) {
    const { data, error } = await sb.auth.setSession(t); if (error) return { ok: false, error: errMsg(error) };
    if (S.user && S.user.id === data.user.id && !$('app').hidden) { $('login').hidden = true; $('login').classList.remove('again'); return { ok: true }; }
    if (S.user) resetApp(); await enter(data.user); return { ok: true };
  }
};

// 外觀：每台裝置各自記住
const SKINS = [['pro', '專業藍', '#2f5b8f'], ['soft', '清爽圓角', '#3478d4'], ['m3', 'Material', '#0f7c99'], ['tech', '科技感（深色）', '#22d3ee'], ['xmas', '聖誕節 🎄', '#d7263d']];
function setSkin(k) {
  document.documentElement.dataset.skin = k;
  try { localStorage.setItem('qc-skin', k); } catch (e) {}
  const m = document.querySelector('meta[name=theme-color]'); if (m) m.content = k === 'tech' ? '#0d1626' : k === 'xmas' ? '#8f1424' : '#ffffff';
  snow(k === 'xmas');
}
function snow(on) {                                     // 聖誕節外觀才下雪；雪花數量少，手機也不吃力
  let s = document.querySelector('.xmas-snow');
  if (!on) { if (s) s.remove(); return; }
  if (s) return;
  s = el('div', 'xmas-snow'); s.setAttribute('aria-hidden', 'true');
  for (let i = 0; i < 28; i++) {
    const f = el('i', null, i % 3 ? '•' : '❄'), z = 8 + Math.random() * 14;
    f.style.left = Math.random() * 100 + 'vw'; f.style.fontSize = z + 'px'; f.style.opacity = (0.35 + Math.random() * 0.5).toFixed(2);
    f.style.animationDuration = (9 + Math.random() * 12).toFixed(1) + 's'; f.style.animationDelay = (-Math.random() * 20).toFixed(1) + 's';
    f.style.setProperty('--dx', Math.round(Math.random() * 80 - 40) + 'px'); s.appendChild(f);
  }
  document.body.appendChild(s);
}
$('skinbtn').onclick = e => {
  e.stopPropagation(); const p = $('skinpick');
  if (!p.hidden) { p.hidden = true; return; }
  p.innerHTML = '';
  SKINS.forEach(([k, name, c]) => {
    const b = el('button', document.documentElement.dataset.skin === k ? 'on' : null); const dot = el('i'); dot.style.background = c;
    b.append(dot, name); b.onclick = () => { setSkin(k); p.hidden = true; }; p.appendChild(b);
  });
  p.hidden = false;
};
document.addEventListener('click', e => { const p = $('skinpick'); if (!p.hidden && !p.contains(e.target)) p.hidden = true; });
setSkin(document.documentElement.dataset.skin || 'pro');
