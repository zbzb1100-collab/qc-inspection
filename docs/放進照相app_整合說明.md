# 查驗系統放進照相 app：整合說明

給做照相 app 的人（或 Claude）看。網頁端已經準備好，app 端照下面接。

## 建議做法：app 裡開一個內嵌網頁（WebView）

- 載入線上網址 `https://zbzb1100-collab.github.io/qc-inspection/`，不要把檔案包進 app。網頁一更新，app 裡就是新版，不用重新上架。
- 查驗系統和照相 app 目前是**兩個不同的 Supabase 專案**，帳號互不相通。內嵌後使用者要在查驗頁再登入一次，之後會記住。
- 一般金鑰（publishable key）已在網頁裡。**service key 絕對不能放進 app 或網頁。**

## 網址要帶的參數

告訴網頁這個 app 接好了哪些功能，有做的才寫：

`https://zbzb1100-collab.github.io/qc-inspection/?app=saveFile,camera,openUrl`

沒寫的功能，網頁會請使用者改用手機瀏覽器，不會按了沒反應。

網址的 `?app=` 只在 React Native 的 WebView 有效。照相 app 如果是別的技術（Flutter、原生 iOS／Android），請在網頁載入前注入 `window.QC_APP = { saveFile: true, camera: true, openUrl: true, post: s => 把字串 s 交給 app 的函式 }`，其他約定都一樣。

## 網頁 → app（`window.ReactNativeWebView.postMessage`，內容是 JSON 字串）

| type | 什麼時候 | 內容 | app 要做的 |
|---|---|---|---|
| `qc-save-file` | 匯出 Excel／PDF、下載範本、完整同步前的備份 | `id, name, mime, size, part, parts, data`（data 是 base64，大檔分段，part 從 1 開始） | 同一個 id 收齊 parts 段，**每段各自解碼**後接起來存檔或開分享畫面，再呼叫 `QC.reply` |
| `qc-camera` | 按「用 app 相機拍」 | `kind`（`before` 修繕前／`after` 修繕後）、`defectId` | 開相機，拍好呼叫 `QC.addPhotos` |
| `qc-form-open` | 打開一筆缺失（有接 camera 才會發） | `defectId, canBefore, canAfter` | 手上有還沒放進去的照片就在這時補送 |
| `qc-photos-result` | `QC.addPhotos` 做完 | `kind, n`（放進幾張） | `n` 是 0 就保留原照片，等下一次 `qc-form-open` 再送 |
| `qc-open-url` | 看驗屋報告原檔 | `url`（8 小時有效的私人網址） | 用系統瀏覽器或 PDF 檢視器開 |

`qc-save-file` 一定要回覆，120 秒沒回覆網頁會當作沒存成功；完整同步也會因此停下來，不會在沒有備份的情況下刪東西。

## app → 網頁（`webView.injectJavaScript`，結尾加 `true;`）

| 呼叫 | 用途 |
|---|---|
| `QC.reply({id, ok:true})` 或 `QC.reply({id, ok:false, error:'空間不足'})` | 回覆存檔結果 |
| `QC.addPhotos(['data:image/jpeg;base64,…'], 'before', defectId)` | 把照片放進目前開著的缺失表單。`defectId` 請帶 `qc-camera` 給的那個（新增中的缺失是 `null`），跟現在開著的不是同一筆就不收，回 `n:0`。網頁會壓到 1280px，並讓使用者標註 |
| `QC.back()` | 手機返回鍵：關掉最上面一層，或從填寫頁回選戶。回傳 `false` 表示沒有東西可關，由 app 決定要不要離開 |
| `QC.setSession({access_token, refresh_token})` | 之後兩邊改用同一個 Supabase 專案時，直接帶入登入狀態 |

`injectJavaScript` 拿不到回傳值，所以結果一律用 `qc-photos-result` 訊息告訴 app。放不進去的情況：沒開表單、`defectId` 不是現在這筆、已結案、新增中的缺失拍修繕後、廠商帳號拍修繕前。

開相機後網頁可能被手機系統收掉重載。照片請先留在 app，收到 `qc-photos-result` 而且 `n` 大於 0 才算交出去；網頁重載後使用者按「接著填」，會再發一次 `qc-form-open`。`qc-form-open` 的 `defectId` 跟當時 `qc-camera` 的一樣才補送，照片才不會放到別筆缺失。

注入前網頁可能還沒載完，每次都先判斷 `window.QC` 在不在。

## react-native-webview 要設的

```jsx
<WebView
  source={{ uri: 'https://zbzb1100-collab.github.io/qc-inspection/?app=saveFile,camera,openUrl' }}
  originWhitelist={['https://*']}
  domStorageEnabled                 // Android：登入狀態、草稿文字
  incognito={false}                 // 不可用無痕，否則每次都要重新登入、草稿也會不見
  textZoom={100}                    // Android：不受系統字體放大影響版面
  pullToRefreshEnabled={false}      // 往下拉不要變成重新整理
  setSupportMultipleWindows={false}
  onMessage={handleMessage}
  onContentProcessDidTerminate={() => ref.current.reload()}   // iOS：開相機後網頁被系統收掉時重載
  onRenderProcessGone={() => setKey(k => k + 1)}              // Android：同上，要重建 WebView
/>
```

- **權限**：iOS 的 `Info.plist` 要有 `NSCameraUsageDescription`、`NSPhotoLibraryUsageDescription`。沒有的話，按網頁裡的「拍照」整個 app 會閃退。要存進相簿再加 `NSPhotoLibraryAddUsageDescription`。Android 要有 `CAMERA` 權限，並在開網頁前先問過使用者。
- **Android 返回鍵**：攔下返回鍵，注入 `window.ReactNativeWebView.postMessage(JSON.stringify({type:'back', done: !!(window.QC && QC.back())})); true;`，收到 `done:false` 才離開。
- **鍵盤**：Android 用 `adjustResize`，輸入框才不會被蓋住。
- **安全區域**：網頁已自己避開瀏海和底部橫條，WebView 請鋪滿，不要再加一層 SafeAreaView，不然會空兩次。

## 網頁端已經處理的

- 表單填到一半被系統關掉：重開後最上面會出現「接著填」，文字、選項、還沒上傳的照片都在，保留 7 天，存在那台手機上。
- 網路斷線重送：缺失和照片都不會重複（資料庫要先執行 `28_速度與防呆.sql`）。
- 儲存仍然需要網路。沒有訊號時內容會留在草稿，恢復後要自己按儲存，不會自動補傳。

## 上架前請用真機試一輪

模擬環境測不到這些：拍照後回到表單、匯出後檔案打得開、飛航模式按儲存再恢復、填到一半把 app 滑掉再開、返回鍵、登入後隔天再開。
