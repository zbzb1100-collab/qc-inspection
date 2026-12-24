// 穩定性測試：弱網重送、草稿、返回鍵、簽名重試、1000 筆截斷、多案場、照相 app 接口
import { createRequire } from 'module';
import fs from 'fs';
const require = createRequire('/opt/node22/lib/node_modules/');
const { chromium } = require('playwright');
const root = new URL('..', import.meta.url).pathname;
const mock = fs.readFileSync(root + 'dev/mock-supabase.js', 'utf8');
const LIB = '/tmp/claude-0/xl/node_modules/';
const src = { exceljs: LIB + 'exceljs/dist/exceljs.min.js', jspdf: LIB + 'jspdf/dist/jspdf.umd.min.js', xlsx: LIB + 'xlsx/dist/xlsx.full.min.js' };
let nFail = 0; const ok = (c, m) => { console.log((c ? 'PASS ' : 'FAIL ') + m); if (!c) nFail++; };
const browser = await chromium.launch({ args: ['--no-sandbox'] });
const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAoAAAAKCAYAAACNMs+9AAAAFUlEQVR42mNk+M9Qz0AEYBxVSF+FAP5FDvcfRYWgAAAAAElFTkSuQmCC', 'base64');
const errors = [];
const SITE = 'https://qc.test/';      // 用真的網址形式開（file:// 重新整理時瀏覽器會隨機清掉 localStorage，測不準草稿）
async function open(setup, init, query) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, hasTouch: true }), page = await ctx.newPage();
  page.setDefaultTimeout(6000);
  page.on('pageerror', e => errors.push('pageerror: ' + e.message));
  if (init) await page.addInitScript(init);
  await page.addInitScript(mock);
  await page.addInitScript(() => { const T = window.__db.T; T.plans.push({ id: 1, unit_id: 1, variant: '標準層', path: 'a.png' }); });
  if (setup) await page.addInitScript(setup);
  await page.route('**/*', r => { const u = r.request().url(); if (/^(blob|data):/.test(u)) return r.continue();
    if (u.startsWith(SITE)) { const f = new URL(u).pathname.slice(1) || 'index.html'; return r.fulfill({ contentType: (f.endsWith('html') ? 'text/html' : f.endsWith('css') ? 'text/css' : 'application/javascript') + '; charset=utf-8', body: fs.readFileSync(root + f) }); }
    const k = Object.keys(src).find(k => u.includes(k)); return r.fulfill(k ? { contentType: 'application/javascript', body: fs.readFileSync(src[k], 'utf8') } : { contentType: 'text/css', body: '' }); });
  await page.goto(SITE + (query || ''));
  return page;
}
const login = async (page, email = 'boss@x.com') => { await page.fill('#l-email', email); await page.fill('#l-pass', 'pw'); await page.click('#l-go'); await page.waitForSelector('#app:not([hidden])'); };
const toUnit = async page => { await page.click('#bld .chip'); await page.click('#floor .chip:has-text("3F")'); await page.click('#units button'); await page.click('#go'); await page.waitForSelector('#s-fill:not([hidden])'); await page.waitForTimeout(200); };
const fill = async page => { await page.click('#add-nopos'); await page.waitForSelector('#sheet:not([hidden])'); await page.click('#sh-space .chip:nth-child(2)'); await page.click('#sh-cat .chip'); await page.click('#sh-item .chip'); };
const pic = (page, n = 1, sel = '#sh-photos') => page.setInputFiles(sel + ' input', Array.from({ length: n }, (_, i) => ({ name: `p${i}.png`, mimeType: 'image/png', buffer: png }))).then(() => page.waitForTimeout(400));
const db = (page, f) => page.evaluate(f);
const tst = page => page.textContent('#toast');

const T = {
  async 弱網() {
    const page = await open(); await login(page); await toUnit(page); await fill(page); await pic(page, 2);
    await db(page, () => { let n = 0; window.__net = (op, t) => op === 'insert' && t === 'defects' && !n++ ? 'after' : null; });
    await page.click('#sh-save'); await page.waitForTimeout(300);
    ok(await page.locator('#sheet').isVisible(), '新增時沒收到回應：表單還在');
    ok(await db(page, () => window.__db.T.defects.length) === 1, '（雲端其實已建立 1 筆）');
    await page.fill('#sh-desc', '後來補的說明');
    await db(page, () => { let n = 0; window.__net = (op, t) => op === 'insert' && t === 'defect_photos' && ++n === 2 ? 'after' : null; });
    await page.click('#sh-save'); await page.waitForTimeout(400);
    ok((await tst(page)).includes('還有 1 張照片沒傳上去'), '照片傳一半斷線：說清楚還剩幾張'); ok((await page.textContent('#sh-title')).includes('缺失已存'), '標題說明缺失已存');
    await db(page, () => { window.__net = null; });
    await page.click('#sh-save'); await page.waitForTimeout(400);
    const r = await db(page, () => ({ d: window.__db.T.defects, p: window.__db.T.defect_photos.length, s: document.getElementById('sheet').hidden }));
    ok(r.s && r.d.length === 1 && r.p === 2, `重送三次：缺失 1 筆、照片 2 張，沒有重複（${r.d.length}/${r.p}）`); ok(r.d[0].description === '後來補的說明', '斷線後補改的內容有存進去');
    // 更新有存、沒收到回應：再按一次不會誤說別人改過
    await page.click('#dlist .item'); await page.waitForTimeout(200); await page.fill('#sh-desc', '再改');
    await db(page, () => { let n = 0; window.__net = (op, t) => op === 'update' && t === 'defects' && !n++ ? 'after' : null; });
    await page.click('#sh-save'); await page.waitForTimeout(200); await page.click('#sh-save'); await page.waitForTimeout(300);
    ok(await page.locator('#sheet').isHidden(), '更新沒收到回應，再按一次就成功');
    // 讀不到缺失：不會留著上一戶的
    await page.click('#back'); await db(page, () => { window.__net = (op, t) => op === 'select' && t === 'defects' ? 'before' : null; });
    await page.click('#units button:nth-child(2)'); await page.click('#go'); await page.waitForTimeout(300);
    ok(await page.locator('#dlist .item').count() === 0 && (await page.textContent('#dlist')).includes('讀不出來'), '換戶讀取失敗：不顯示上一戶的缺失，有重新讀取');
    await db(page, () => { window.__net = null; }); await page.click('#dlist .btn'); await page.waitForTimeout(200);
    ok((await page.textContent('#dlist')).includes('目前沒有缺失'), '按重新讀取恢復');
  },
  async 沒有28() {
    const page = await open(() => { window.__noClientId = true; }); await login(page); await toUnit(page); await fill(page); await page.click('#sh-save'); await page.waitForTimeout(300);
    ok(await db(page, () => window.__db.T.defects.length) === 1 && await page.locator('#sheet').isHidden(), '資料庫還沒執行 28：照樣能新增');
  },
  async 小圖改位置() {
    const page = await open(); await login(page); await toUnit(page);
    await page.waitForFunction(() => document.getElementById('planimg').naturalWidth); const b = await page.locator('#planimg').boundingBox(); await page.mouse.click(b.x + b.width * .3, b.y + b.height * .3);
    await page.waitForSelector('#sheet:not([hidden])'); await page.waitForTimeout(200); await page.click('#sh-mini'); await page.click('.pv-move');
    await page.mouse.click(320, 600); await page.waitForTimeout(200);
    ok(await db(page, () => window.__db.T.defects.length) === 0, '新增表單裡改位置：不會先建立一筆空白缺失');
    await page.click('#sh-space .chip'); await page.click('#sh-cat .chip'); await page.click('#sh-item .chip'); await page.click('#sh-save'); await page.waitForTimeout(300);
    const d = await db(page, () => window.__db.T.defects[0]); ok(Math.abs(d.x - .3) > .1, '儲存後是新的位置');
  },
  async 草稿與返回() {
    const page = await open(); await login(page); await toUnit(page); await fill(page); await page.fill('#sh-desc', '草稿測試'); await pic(page, 2); await page.waitForTimeout(600);
    await page.reload(); await login(page);
    ok((await page.textContent('#draftbar')).includes('2 張照片'), '重新開啟：提示有一筆沒存完、2 張照片');
    await page.click('#draftbar .btn'); await page.waitForSelector('#sheet:not([hidden])'); await page.waitForTimeout(200);
    ok(await page.inputValue('#sh-desc') === '草稿測試' && await page.locator('#sh-photos .ph').count() === 2 && await page.locator('#sh-item .chip.on').count() === 1, '接著填：文字、選項、照片都回來');
    await db(page, () => history.back()); await page.waitForTimeout(200);
    ok(await page.locator('#sheet').isVisible() && (await tst(page)).includes('再按一次'), '有內容時按返回鍵：先提醒');
    await page.click('#sh-save'); await page.waitForTimeout(400);
    ok(await db(page, () => window.__db.T.defects.length === 1 && window.__db.T.defect_photos.length === 2 && localStorage.getItem('qc-drafts') === '{}'), '存好後草稿清掉');
    ok(await db(page, () => Draft.store('readonly', s => s.getAllKeys())).then(k => k.length) === 0, '草稿照片也清掉');
    await page.click('#dlist .item'); await page.waitForTimeout(200); await db(page, () => history.back()); await page.waitForTimeout(200);
    ok(await page.locator('#sheet').isHidden() && await page.locator('#s-fill').isVisible(), '沒改過：返回鍵直接關表單，留在填寫頁');
    await db(page, () => history.back()); await page.waitForTimeout(200); ok(await page.locator('#s-pick').isVisible(), '再按返回：回選戶');
    await page.click('#go'); await page.waitForTimeout(200); await fill(page); await page.waitForTimeout(500); await page.click('#sh-cancel'); await page.click('#sh-cancel'); await page.waitForTimeout(200);
    ok(await page.locator('#sheet').isHidden() && await page.locator('#draftbar').isHidden(), '確定放棄：草稿不會再跳出來');
  },
  async 儲存中鎖定() {
    const page = await open(); await login(page); await toUnit(page); await fill(page);
    await db(page, () => { const o = window.__mockSb.from; window.__mockSb.from = t => { const b = o(t), th = b.then; if (t === 'defects') b.then = (a, c) => new Promise(r => { window.__go ? r() : (window.__rel = window.__rel || []).push(r); }).then(() => th.call(b, a, c)); return b; }; });
    await page.click('#sh-save'); await page.waitForTimeout(150); await db(page, () => { history.back(); }); await db(page, () => document.getElementById('sh-cancel').click()); await page.waitForTimeout(100);
    ok(await page.locator('#sheet').isVisible(), '儲存中按取消、返回鍵都關不掉'); await db(page, () => { window.__go = true; window.__rel.forEach(r => r()); }); await page.waitForSelector('#sheet', { state: 'hidden' }); await page.waitForTimeout(200);
    ok(await page.locator('#sheet').isHidden() && await db(page, () => window.__db.T.defects.length) === 1, '存完自動關，只有 1 筆');
  },
  async 整戶簽認() {
    const page = await open(() => { const T = window.__db.T; T.inspect_types[0].need_sign = true; T.sign_records = [];
      T.defects = [1, 2, 3].map(i => ({ id: i, site_id: 1, inspect_type_id: 1, building_id: 1, floor: '3F', unit_id: 1, space_id: 1, category_id: 1, item_id: 1, status: 'signing', created_at: '2026-01-01', updated_at: '2026-01-01' })); });
    await login(page); await toUnit(page);
    await db(page, () => { let n = 0; window.__net = (op, t) => op === 'update' && t === 'defects' && ++n === 2 ? 'after' : null; });
    const sign = async () => { const b = await page.locator('#sp-canvas').boundingBox(); await page.mouse.move(b.x + 20, b.y + 40); await page.mouse.down(); await page.mouse.move(b.x + 200, b.y + 90, { steps: 6 }); await page.mouse.up(); await page.click('#sp-ok'); await page.waitForTimeout(500); };
    await page.click('#unitsign .btn.block'); await sign();
    let r = await db(page, () => ({ c: window.__db.T.defects.filter(d => d.status === 'closed').length, rec: window.__db.T.sign_records.map(x => x.defect_ids) }));
    ok(r.c === 2 && r.rec.length === 1 && r.rec[0].join() === '1', '第 2 筆斷線：已完成的有留簽認紀錄'); ok((await page.textContent('#unitsign')).includes('重試剩下'), '出現「重試剩下」，不用重簽');
    await db(page, () => { window.__net = null; }); await page.click('#unitsign .btn.block'); await page.waitForTimeout(500);
    r = await db(page, () => ({ c: window.__db.T.defects.filter(d => d.status === 'closed').length, ids: window.__db.T.sign_records.flatMap(x => x.defect_ids).sort().join(), p: window.__db.T.defect_photos.length }));
    ok(r.c === 3 && r.p === 3 && r.ids === '1,2,3', `重試後 3 筆都結案、簽名不重複（簽認紀錄涵蓋 ${r.ids}）`);
  },
  async 單筆簽認重試() {
    const page = await open(() => { const T = window.__db.T; T.inspect_types[0].need_sign = true; T.sign_records = []; T.defects = [{ id: 1, site_id: 1, inspect_type_id: 1, building_id: 1, floor: '3F', unit_id: 1, space_id: 1, category_id: 1, item_id: 1, status: 'signing', updated_at: '2026-01-01' }]; });
    await login(page); await toUnit(page); await page.click('#dlist .item'); await page.waitForTimeout(200);
    await db(page, () => { let n = 0; window.__net = op => op === 'upload' && !n++ ? 'before' : null; });
    await page.click('#sh-signgo'); await page.waitForSelector('#signpad:not([hidden])');
    const b = await page.locator('#sp-canvas').boundingBox(); await page.mouse.move(b.x + 20, b.y + 40); await page.mouse.down(); await page.mouse.move(b.x + 200, b.y + 90, { steps: 6 }); await page.mouse.up(); await page.click('#sp-ok'); await page.waitForTimeout(300);
    ok((await tst(page)).includes('簽名已保留'), '簽名上傳失敗：簽名保留'); await page.click('#sh-signgo'); await page.waitForTimeout(400);
    ok(await page.locator('#signpad').isHidden() && await db(page, () => window.__db.T.defects[0].status) === 'closed', '再按一次直接完成，不用重簽');
  },
  async 整戶最後一筆沒回應() {
    const page = await open(() => { const T = window.__db.T; T.inspect_types[0].need_sign = true; T.sign_records = [];
      T.defects = [1, 2].map(i => ({ id: i, site_id: 1, inspect_type_id: 1, building_id: 1, floor: '3F', unit_id: 1, space_id: 1, category_id: 1, item_id: 1, status: 'signing', created_at: '2026-01-01', updated_at: '2026-01-01' })); });
    await login(page); await toUnit(page); await db(page, () => { let n = 0; window.__net = (op, t) => op === 'update' && t === 'defects' && ++n === 2 ? 'after' : null; });
    await page.click('#unitsign .btn.block'); const b = await page.locator('#sp-canvas').boundingBox(); await page.mouse.move(b.x + 20, b.y + 40); await page.mouse.down(); await page.mouse.move(b.x + 200, b.y + 90, { steps: 6 }); await page.mouse.up(); await page.click('#sp-ok'); await page.waitForTimeout(500);
    ok(await page.locator('#unitsign .btn.block').first().isVisible(), '最後一筆沒收到回應：重試按鈕還在'); await page.click('#unitsign .btn.block'); await page.waitForTimeout(500);
    const r = await db(page, () => [window.__db.T.sign_records.flatMap(x => x.defect_ids).sort().join(), window.__db.T.defect_photos.length, document.getElementById('unitsign').hidden]);
    ok(r[0] === '1,2' && r[1] === 2 && r[2], '重試後簽認紀錄補齊，簽名沒有重複');
  },
  async 結案沒回應() {
    const page = await open(() => { const T = window.__db.T; T.sign_records = []; T.inspect_types.push({ id: 5, name: '驗交屋', need_sign: true, sort: 5, active: true }); const d = { site_id: 1, inspect_type_id: 1, building_id: 1, floor: '3F', unit_id: 1, space_id: 1, category_id: 1, item_id: 1, updated_at: '2026-01-01' }; T.defects = [{ ...d, id: 1, status: 'fixed' }, { ...d, id: 2, inspect_type_id: 5, status: 'signing' }]; });
    await login(page); await toUnit(page); await page.click('#dlist .item'); await page.waitForTimeout(200);
    await db(page, () => { let n = 0; window.__net = (op, t) => op === 'update' && t === 'defects' && ++n === 2 ? 'after' : null; }); await page.click('#sh-pass'); await page.waitForTimeout(300); await page.click('#sh-pass'); await page.waitForTimeout(300);
    ok(await page.locator('#sheet').isHidden(), '複驗結案沒收到回應，再按一次就完成'); await page.click('#dlist .btn.ghost.block'); await page.waitForTimeout(300); await page.click('#dlist .item'); await page.waitForTimeout(200);
    await db(page, () => { let n = 0; window.__net = (op, t) => op === 'update' && t === 'defects' && ++n === 2 ? 'after' : null; }); await page.click('#sh-signgo'); const b = await page.locator('#sp-canvas').boundingBox(); await page.mouse.move(b.x + 20, b.y + 40); await page.mouse.down(); await page.mouse.move(b.x + 200, b.y + 90, { steps: 6 }); await page.mouse.up(); await page.click('#sp-ok'); await page.waitForTimeout(400);
    await page.click('#sh-signgo'); await page.waitForTimeout(400); const r = await db(page, () => [window.__db.T.sign_records.length, window.__db.T.defect_photos.length, document.getElementById('sheet').hidden]);
    ok(r[0] === 1 && r[1] === 1 && r[2], '簽名結案沒收到回應，再按一次：完成、有簽認紀錄、簽名 1 張');
  },
  async 從清單點開草稿() {
    const one = () => { window.__db.T.defects = [{ id: 1, site_id: 1, inspect_type_id: 1, building_id: 1, floor: '3F', unit_id: 1, space_id: 1, category_id: 1, item_id: 1, status: 'todo', updated_at: '2026-01-01' }]; };
    const page = await open(one); await login(page); await toUnit(page); await page.click('#dlist .item'); await page.waitForTimeout(200); await page.fill('#sh-desc', '沒存完'); await pic(page, 2, '#sh-afterphotos'); await page.waitForTimeout(500);
    await page.reload(); await login(page, 'staff@x.com'); await toUnit(page); await page.click('#dlist .item'); await page.waitForTimeout(200); await page.click('#sh-desc'); await page.waitForTimeout(500);
    ok(await page.inputValue('#sh-desc') === '', '別人點開同一筆：看不到我的草稿'); await page.click('#sh-cancel');
    await page.reload(); await login(page); await toUnit(page); await page.click('#dlist .item'); await page.waitForTimeout(400);
    ok(await page.inputValue('#sh-desc') === '沒存完' && await page.locator('#sh-afterphotos .ph').count() === 2, '不按「接著填」、直接從清單點開：內容和照片一樣帶回來');
    await db(page, () => { let n = 0; window.__net = (op, t) => op === 'update' && t === 'defects' && !n++ ? 'after' : null; }); await page.click('#sh-save'); await page.waitForTimeout(200); await page.fill('#sh-desc', '沒存完，再補一句'); await page.click('#sh-save'); await page.waitForTimeout(500);
    ok(await page.locator('#sheet').isHidden() && await db(page, () => window.__db.T.defects[0].description) === '沒存完，再補一句', '更新沒收到回應、又補了內容：不會誤說被別人改過');
  },
  async 匯入中斷() {
    const page = await open(() => { const r = n => ({ 棟別: 'A棟', 樓層: '3F', 戶別: 'A1', 檢查類型: '交屋檢查', 空間: '全室', 工項: '01防水', 缺失內容: '有漏水或滲水情況', 照片: n + '.jpg', 缺失說明: n });
      window.__db.T.units[1].floors = ['8F']; window.__db.T.report_jobs = [{ id: 7, site_id: 1, status: 'done', path: 'x/report.pdf', building_id: 1, floor: '3F', unit_id: 1, inspect_type_id: 1, created_by: 'u-admin', result: { rows: [r('1'), r('2')] } }]; });
    await db(page, async () => { const c = document.createElement('canvas'); c.width = c.height = 9; const b = await new Promise(r => c.toBlob(r, 'image/jpeg')); window.__db.files['reports/x/photos/1.jpg'] = b; window.__db.files['reports/x/photos/2.jpg'] = b; });
    await login(page); await page.click('#t-jobs'); await page.waitForTimeout(200); await page.selectOption('#job-bld', '1'); await page.selectOption('#job-floor', '3F');
    ok(await page.locator('#job-unit option', { hasText: 'A2' }).count() === 0, '上傳報告：不在這層的戶別不會出現'); await page.click('button:has-text("確認匯入")'); await page.waitForTimeout(200);
    await db(page, () => { let n = 0; window.__net = (op) => op === 'rpc' && !n++ ? 'after' : null; }); await page.click('#im-go'); await page.waitForFunction(() => document.getElementById('toast').textContent.includes('連不上') && !document.getElementById('im-go').disabled); await db(page, () => { let n = 0; window.__net = op => op === 'upload' && !n++ ? 'before' : null; }); await page.click('#im-go'); await page.waitForSelector('button:has-text("補傳 1 張")');
    ok(await db(page, () => window.__db.T.defects.length) === 2 && await page.locator('button:has-text("補傳 1 張")').isVisible(), '報告匯入沒收到回應：再按一次接著傳照片，缺失沒有重複'); await page.click('button:has-text("補傳 1 張")'); await page.waitForFunction(() => window.__db.T.defect_photos.length === 2); ok(await db(page, () => window.__db.T.defect_photos.length) === 2, '照片補傳完成');
  },
  async 大量與多案場() {
    const page = await open(() => { const T = window.__db.T; T.sites.push({ id: 2, name: '第二案場', sort: 2, active: true }); T.buildings.push({ id: 9, site_id: 2, name: 'Z棟', floors: ['5F'], sort: 1, active: true }); T.units.push({ id: 9, building_id: 9, code: 'Z1', sort: 1, active: true });
      T.inspect_types.forEach(x => { x.site_id = 1; }); T.inspect_types.push({ id: 9, site_id: 2, name: '第二類型', sort: 1, active: true });
      ['spaces', 'categories', 'items', 'repair_methods'].forEach(t => T[t].forEach(x => { x.site_id = 1; }));
      for (let i = 0; i < 2300; i++) T.items.push({ id: 100 + i, category_id: 1, site_id: 2, name: 'x' + i, sort: i, active: true });
      T.items.push({ id: 9999, category_id: 1, site_id: 1, name: '最後一個', sort: 9999, active: true });
      for (let i = 1; i <= 2100; i++) T.defects.push({ id: i, site_id: i <= 2050 ? 1 : 2, inspect_type_id: i <= 2050 ? 1 : 9, building_id: i <= 2050 ? 1 : 9, floor: i <= 2050 ? '3F' : '5F', unit_id: i <= 2050 ? 1 : 9, status: 'todo', updated_at: '2026-01-01' });
      localStorage.setItem('qc-recent', JSON.stringify([{ siteId: 2, zoneId: null, typeId: 9, bldId: 9, floor: '5F', unitId: 9 }])); });
    await login(page);
    ok(await db(page, () => S.m.items.some(i => i.id === 9999)), '清單超過 1000 筆：後面的也讀得到');
    await page.click('#recent .chip'); await page.waitForTimeout(300);
    ok(await db(page, () => S.sel.siteId === 2 && S.m.inspect_types.every(t => t.site_id === 2)) && await page.locator('#dlist .item').count() === 50, '從「最近」進別的案場：清單一起換');
    await page.click('#t-report'); await page.waitForTimeout(400); ok(await page.textContent('#st-all') === '50', '報表只算目前案場（50）');
    await page.selectOption('#f-site', '1'); await page.waitForTimeout(700); ok(await page.textContent('#st-all') === '2050', '切到第一案場：2050 筆全部算到（不會停在 1000）');
  },
  async 登入過期與開啟失敗() {
    const page = await open(); await db(page, () => { window.__net = (op, t) => t === 'units' ? 'before' : null; });
    await page.fill('#l-email', 'boss@x.com'); await page.fill('#l-pass', 'pw'); await page.click('#l-go'); await page.waitForTimeout(300);
    ok((await page.textContent('#boot')).includes('再試一次'), '讀取失敗：給重試，不會被登出'); await db(page, () => { window.__net = null; }); await page.click('#boot .btn'); await page.waitForSelector('#app:not([hidden])');
    await toUnit(page); await fill(page); await page.fill('#sh-desc', '過期測試'); await db(page, () => needRelogin()); await page.waitForTimeout(100);
    ok(await page.locator('#login.again').isVisible(), '登入過期：登入畫面蓋在上面'); await page.fill('#l-pass', 'pw'); await page.click('#l-go'); await page.waitForTimeout(300);
    ok(await page.locator('#login').isHidden() && await page.inputValue('#sh-desc') === '過期測試', '重新登入後，填到一半的內容還在'); await page.click('#sh-save'); await page.waitForTimeout(300); ok(await db(page, () => window.__db.T.defects.length) === 1, '接著存成功');
    await db(page, () => needRelogin()); await page.fill('#l-email', 'staff@x.com'); await page.fill('#l-pass', 'pw'); await page.click('#l-go'); await page.waitForTimeout(400); await db(page, () => needRelogin()); ok(await page.locator('#login.again').isVisible(), '換人登入後再過期，登入畫面照樣會跳出來');
  },
  async 程式少載到() {
    const page = await (await browser.newContext()).newPage(); await page.route('**/*', r => { const u = r.request().url(); if (u.includes('js/sheet.js')) return r.abort(); return u.startsWith(SITE) ? r.fulfill({ contentType: (u.includes('.js') ? 'application/javascript' : u.includes('.css') ? 'text/css' : 'text/html') + '; charset=utf-8', body: fs.readFileSync(root + (new URL(u).pathname.slice(1) || 'index.html')) }) : r.abort(); });
    await page.goto(SITE); await page.waitForTimeout(300); ok(await page.locator('#boot button', { hasText: '重新載入' }).isVisible() && await page.locator('#login').isHidden(), '少載到一支程式：給「重新載入」，不會停在開啟中'); await page.unroute('**/*');
  },
  async 登出作廢() {
    const page = await open(); await login(page); const hit = []; await page.route('**/auth/v1/logout**', r => { hit.push(r.request().headers().authorization); return r.fulfill({ status: 204, body: '' }); });
    await db(page, () => { localStorage.setItem('sb-x-auth-token', JSON.stringify({ access_token: 'TK' })); }); await page.click('#userbtn'); await page.click('#userbtn'); await page.waitForTimeout(300);
    ok(hit[0] === 'Bearer TK' && await db(page, () => !localStorage.getItem('sb-x-auth-token')) && await page.locator('#login').isVisible(), '登出：這台馬上清掉，伺服器上的登入也作廢');
  },
  async 照相app() {
    const page = await open(() => { const T = window.__db.T; for (let i = 1; i <= 60; i++) T.defects.push({ id: i, site_id: 1, inspect_type_id: 1, building_id: 1, floor: '3F', unit_id: 1, space_id: 1, category_id: 1, item_id: 1, description: '說明'.repeat(i), status: 'todo', created_at: '2026-01-01', updated_at: '2026-01-01' }); },
      () => { window.QC_APP = { saveFile: true, camera: true }; window.__msgs = []; const parts = {};
        window.ReactNativeWebView = { postMessage: s => { const m = JSON.parse(s); window.__msgs.push({ ...m, data: undefined }); if (m.type !== 'qc-save-file') return; (parts[m.id] = parts[m.id] || []).push(m.data);
          if (m.part === m.parts) { window.__saved = { name: m.name, size: m.size, bytes: parts[m.id].map(atob).join('') }; setTimeout(() => window.QC.reply({ id: m.id, ok: !window.__noSpace, error: '空間不足' }), 20); } } }; });
    await login(page); await page.click('#t-report'); await page.waitForTimeout(400);
    await page.click('#f-export'); await page.waitForFunction(() => window.__saved, null, { timeout: 15000 });
    let r = await db(page, () => ({ n: window.__saved.name, ok: window.__saved.bytes.length === window.__saved.size, h: window.__saved.bytes.slice(0, 2) })); ok(/\.xlsx$/.test(r.n) && r.ok && r.h === 'PK', 'app 裡匯出 Excel：完整交給 app');
    await db(page, () => { window.__saved = null; }); await page.waitForTimeout(200); await page.click('#f-pdf'); await page.waitForFunction(() => window.__saved, null, { timeout: 20000 });
    r = await db(page, () => ({ n: window.__saved.name, h: window.__saved.bytes.slice(0, 5), b: window.__saved.bytes })); ok(/\.pdf$/.test(r.n) && r.h === '%PDF-', 'app 裡匯出文字 PDF：直接產生檔案'); fs.writeFileSync('/tmp/claude-0/xl/app_table.pdf', Buffer.from(r.b, 'latin1'));
    await db(page, () => { window.__noSpace = true; }); await page.waitForTimeout(200); await page.click('#f-export'); await page.waitForTimeout(1500); ok((await tst(page)).includes('空間不足'), 'app 沒存成功：會說明');
    await page.click('#t-pick'); await toUnit(page); ok(await db(page, () => QC.addPhotos(['data:image/png;base64,AAAA'])) === 0, '沒開表單時不收照片'); await fill(page);
    const n = await page.evaluate(b => QC.addPhotos(['data:image/png;base64,' + b], 'before'), png.toString('base64')); await page.waitForTimeout(200); ok(n === 1 && await page.locator('#sh-photos .ph').count() === 1, 'app 相機拍的照片放進表單');
    ok(await page.evaluate(b => QC.addPhotos(['data:image/png;base64,' + b], 'before', 5), png.toString('base64')) === 0 && await page.evaluate(b => QC.addPhotos(['data:image/png;base64,' + b], 'before', null), png.toString('base64')) === 1, '別筆缺失的照片不收、同一筆才收');
    ok(await page.locator('#sh-photos button', { hasText: '用 app 相機拍' }).isVisible(), '有「用 app 相機拍」'); ok(await db(page, () => QC.back()) === true, 'app 的返回鍵可以呼叫 QC.back()');
  },
};
const only = process.argv[2];
await Promise.all(Object.entries(T).filter(([k]) => !only || k === only).map(([k, f]) => f().catch(e => { ok(false, `${k} 中斷：${String(e.message).split('\n').slice(0, 3).join(' ')}`); })));
ok(!errors.length, 'JS 沒有錯誤 ' + errors.join(' | ')); await browser.close(); process.exit(nFail ? 1 : 0);
