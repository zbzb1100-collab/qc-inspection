# 品質查驗系統

工地完工品質檢查：手機填寫缺失（平面圖點位、照片）、修繕與複驗流程、報表匯出、清單自行維護。

- 前端：純 HTML/JS，放 GitHub Pages（本 repo）。
- 後端：Supabase（資料庫、登入、照片儲存）。連線設定在 `config.js`（公開金鑰，安全靠資料庫權限規則）。
- 資料庫建表：`db/schema.sql`（在 Supabase SQL Editor 執行一次）。初始清單另見專案共享資料夾 `03_系統/2_初始清單.sql`。

## 開發

`dev/` 是測試用：`node dev/smoke.mjs` 以模擬資料庫在無頭瀏覽器跑整套流程（需 Playwright）。正式網頁不會載入 `dev/`。

## Excel 批次設定
管理 → 「Excel 批次設定」：匯出目前設定／下載空白範本／選檔匯入（只新增與修改，不刪除）。測試：`node dev/smoke_excel.mjs`（需 `npm i xlsx@0.18.5` 於 /tmp/claude-0/xl）。

## 放進照相 app
見 [docs/放進照相app_整合說明.md](docs/放進照相app_整合說明.md)。弱網、草稿、返回鍵、app 接口的測試：`node dev/smoke_robust.mjs`；資料庫規則測試見 `dev/pgtest/README.md`。
