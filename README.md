# 撒麥 Sabai 糖葫蘆攤位管理系統

本專案是供兩位工作人員使用的跨裝置攤位管理網站，包含前台 POS、後台製作、顧客公開查詢、營業報表、成本結算、商品與品牌管理、糖鍋管理及 QR 立牌。

## 技術

- HTML、CSS、原生 JavaScript
- Supabase Auth、PostgreSQL、Realtime、Storage
- 即時操作採 Supabase RPC、資料列鎖定、冪等識別碼及資料庫約束
- CSV／Excel／列印式 PDF、QR Code

## 前置需求

1. 免費 Supabase 帳號。
2. 可部署靜態網站的平台，例如 Netlify、GitHub Pages 或 Vercel。
3. 建議使用 HTTPS，才能完整使用全螢幕與防休眠功能。

## 1. 建立 Supabase 專案

1. 在 Supabase 建立新專案並選擇距離台灣較近的區域。
2. 左側進入「SQL Editor」。
3. 開啟本 Repository 的 `database.sql`，完整貼入並執行。
4. SQL 會建立資料表、初始商品、初始折扣、公開查詢函式、交易 RPC 及 RLS。

## 2. 建立工作人員登入

Supabase 左側進入 Authentication → Users → Add user：

- 建立共用 Email 與密碼。
- 前台及後台共用同一組帳號。
- 兩台裝置可同時登入，不會互相登出。

正式上線前建議將 Email Confirmation 設為必要或建立自訂管理流程。

## 3. 建立 Storage Buckets

在 Supabase Storage 建立：

| Bucket | 建議設定 |
|---|---|
| `brand` | Public |
| `products` | Public |

Logo 與商品照片允許 PNG、JPG、WebP。前端限制檔案大小為 3 MB。

如果 Supabase 儲存桶由其他程式管理，可在 Storage Policy 中允許 authenticated 使用者上傳及讀取公開圖片。

## 4. 設定前端

編輯 `config.js`：

```js
window.SABAI_CONFIG = Object.freeze({
  supabaseUrl: "https://YOUR_PROJECT_REF.supabase.co",
  supabaseAnonKey: "YOUR_SUPABASE_ANON_KEY",
  publicSiteUrl: "https://正式網域/track"
});
```

取得方式：

1. Supabase Dashboard → Project Settings → API。
2. 複製 Project URL。
3. 複製 Publishable / anon key。

**絕對不要使用或填入 service_role key、資料庫密碼、私鑰或保密 token。** `.env.example`僅作為平台環境變數參考，不會由純靜態頁面自動讀取。

## 5. 部署

### Netlify

1. 將 Repository 匯入 Netlify。
2. Build command 留空。
3. Publish directory 設為 `/` 或根目錄。
4. 部署後把正式網址填入 `publicSiteUrl`。

### Vercel

1. 匯入 Repository。
2. Framework preset 選 Other。
3. Root directory 保持根目錄。
4. 不需要 build command。

### GitHub Pages

1. 推送至 GitHub。
2. Settings → Pages。
3. 選擇部署分支及根目錄。
4. 使用 HTTPS 網址作為正式顧客網址。

## 6. 首次開攤

1. 開啟正式網址並登入。
2. 確認品牌、商品、優惠及糖鍋設定。
3. 在主選單按「開始營業」建立營業日。
4. 系統會建立訂單序號 A001 起的當日紀錄及糖鍋紀錄。
5. 前台建立訂單：
   - 未付款：先建立但不進入製作佇列。
   - 確認收款：付款後立即進入後台。
6. 後台進行備料及製作。
7. 前台確認領取，或使用現貨供應。
8. 收攤前可關閉營業；成本結算可隔天補填。

顧客固定 QR 網址使用 `/track`，可在「QR 立牌」產生 QR Code 與列印畫面。

## 7. 主要資料一致性

- 訂單編號由資料庫交易與營業日欄位保護。
- 訂單建立、付款、備料、製作、現貨、領取及糖鍋數量採 Supabase RPC 或版本檢查。
- 單位糖量不可為負數。
- 現貨供應不會重複扣除糖鍋。
- 顧客公開查詢只由 `get_public_tracking()` 回傳受限欄位。
- 關閉營業後公開函式不會回傳訂單。
- 所有成本、退款及取消仍保留歷史紀錄。

## 8. 報表匯出

- CSV：UTF-8 BOM，適合 Excel 開啟。
- Excel：由真實訂單、成本及營業資料產生工作表。
- PDF：使用瀏覽器列印／儲存為 PDF，可保留繁體中文。

報表會依目前 Supabase 資料即時產生，不使用假資料。

## 9. 備份與還原

建議在 Supabase Dashboard：

1. 使用 Database Backups 建立定期備份。
2. 必要時於備份服務建立手動還原點。
3. 重大部署前先匯出 `database.sql`。
4. 不要只依賴瀏覽器 LocalStorage，訂單與營業資料均儲存在 Supabase。

若尚未使用付費備份，應定期由 Supabase 匯出資料或自行建立備份。

## 10. 網路斷線與復原

- 离線時會顯示連線中斷橫幅。
- 購物車草稿保存在 LocalStorage，重新連線後仍可繼續。
- 付款、領取及糖鍋操作離線時不送出。
- 成功操作會顯示短暫「復原」按鈕；原始稽核紀錄不應刪除。
- 訂單修改、取消、退款與糖量需人工確認複雜衝突。

## 11. 測試案例

請至少執行：

1. 購買 1 至 10 串的折扣。
2. 未付款訂單不得進入後台製作。
3. 付款後後台立即收到訂單。
4. 修改、取消及退款。
5. A001、A002、A003 跳單製作。
6. 批次製作糖量只扣一次。
7. 現貨供應後不再重複扣糖或製作。
8. 部分領取與完全送出。
9. 關閉營業後公開 API 無資料。
10. 重新開啟營業後訂單號不重置。
11. 新營業日訂單重新從 A001 開始。
12. 成本補填及利潤重新計算。
13. 前台、後台、顧客手機三台裝置即時同步。

## 12. 已知限制與尚未完成項目

目前提交為可實際連接 Supabase 的完整核心網站。以下可能仍需依實際雲端環境與市集流程補強：

- 完整歷史成本修改介面已可新增／刪除／草稿／結算，但個別成本項目目前未提供獨立編輯表單。
- 商品顯示順序尚未提供拖曳排序介面。
- 商品移除照片尚未提供獨立按鈕；可於編輯商品時重新上傳，但不會移除既有照片。
- PDF 為瀏覽器列印格式，不是純伺服器產生的 PDF；繁體中文由瀏覽器列印引擎處理。
- 等待時間目前由核心資料建立基礎，需依實際營運增加完整每鍋模擬與手動覆寫介面。
- 晚上逾時未領取仍需工作人員在前台人工確認作廢，尚未加入定時後端作業。
- 完整批次撤銷及所有設定項目的逐項撤銷需持續補齊，避免複雜操作覆蓋其他裝置較新資料。
- 需在 Supabase 建立品牌與商品 Storage Bucket。
- 需設定正式域名及合法工作人員帳號。
- 需在實機 iOS／Android 執行完整付款、領取、糖鍋及關閉營業測試。
