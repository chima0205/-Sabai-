# 撒麥 Sabai 糖葫蘆攤位管理系統

以繁體中文、復古市集風格打造的靜態網站，使用 Supabase Auth、PostgreSQL、Realtime 與 Storage，提供工作人員 POS、後台製作、顧客查詢、報表、成本結算、糖鍋和品牌設定。

## 需求

- Supabase 專案及可登入的工作人員帳號。
- 靜態網站代管（GitHub Pages、Netlify、Vercel 等）。
- 部署網域使用 HTTPS。網站不需要建置步驟。

## 建立 Supabase

1. 建立 Supabase 專案並選擇適用的資料區域。
2. 進入 **SQL Editor**，將 Repository 根目錄 `database.sql` 全文貼上並執行。這份初始 migration 會建立資料表、範例商品與折扣、安全政策、RPC、Realtime publication、公開圖片 Buckets 及 Storage policies。請先在全新資料庫執行；若要重跑於已使用的資料庫，先備份並檢查遷移差異。
3. 在 **Authentication → Users** 建立每位工作人員的 Supabase Auth 使用者。請使用個別帳號，不要共用密碼；每台裝置可同時登入。
4. 將帳號加入工作人員 allowlist。把下列 SQL 的 Email 與角色換成實際值後，在 SQL Editor 執行：

   ```sql
   insert into public.staff_members (store_id, user_id, role)
   select s.id, u.id, 'admin'
   from public.stores s
   join auth.users u on lower(u.email) = lower('manager@example.com')
   where s.name = '撒麥 Sabai'
   on conflict (store_id, user_id)
   do update set role = excluded.role, active = true;
   ```

   將 `role` 設為 `admin` 或 `staff`。移除權限時將該使用者的 `active` 設為 `false`；不要將 `staff_members` 設為匿名可讀或開放寫入。尚未加入 allowlist 的已登入帳號無法進入內部介面。
5. 確認 **Database → Replication** 中使用 `supabase_realtime` publication；migration 會加入營運資料表與公開營業狀態。Supabase Realtime/Postgres Changes 必須在專案中啟用。
6. Migration 會建立 `brand`、`products` 公開圖片 bucket（每檔 3 MB、PNG/JPEG/WebP）及限制工作人員只能寫入自己 store UUID 路徑的 policy。若你的 Supabase 專案停用 Storage，請在 Dashboard 確認 buckets 與 policies 已成功建立。

## 設定前端

編輯根目錄 `config.js`：

```js
window.SABAI_CONFIG = Object.freeze({
  supabaseUrl: "https://YOUR_PROJECT_REF.supabase.co",
  supabaseAnonKey: "YOUR_SUPABASE_PUBLISHABLE_OR_ANON_KEY",
  publicSiteUrl: "https://YOUR_DOMAIN/track"
});
```

在 **Project Settings → API** 取得 Project URL 與 publishable/anon key。這個公開 key 會出現在瀏覽器，安全性依賴 Auth、allowlist、RLS 及 RPC 權限政策。**絕不可將 `service_role` key、資料庫密碼或私人 token 放入 `config.js`、HTML 或任何前端檔案。** `.env.example` 只是範例，純靜態網站不會自動載入環境變數。

網站以 `index.html` 作為入口；套件使用版本固定的 CDN URL，使用者瀏覽器需能連線至 CDN。此環境無法連線 CDN 取得檔案雜湊，因此尚未設定 SRI `integrity` 屬性。

## 部署

- **GitHub Pages：** Repository → Settings → Pages，選擇部署分支及根目錄。
- **Netlify：** 匯入 Repository，Build command 留空，Publish directory 設為 Repository 根目錄。
- **Vercel：** 選擇 Other，Root Directory 為 Repository 根目錄，不需 build command。

部署完成後，將 `config.js` 的 `publicSiteUrl` 改為正式網域的 `/track`，並以 HTTPS 開啟網站。QR 頁面會使用此網址產生顧客查詢 QR Code。

## 開始營業及日常操作

1. 登入後檢查品牌、商品、優惠與糖鍋設定；資料庫已含番茄、番茄＋蜜餞、葡萄、蘋果、草莓及 2/3 串優惠範例。
2. 選擇「開始營業」。系統會建立台灣時區營業日與第一鍋（尚未煮糖）。
3. 糖鍋頁按「開始煮糖」，到預估時間後由工作人員確認完成。未煮好的糖鍋不能製作；容量修正只允許在糖鍋可用時操作。
4. 前台建單可選擇先記錄未付款或立即收款；未付款訂單不會進入製作。已付款訂單可修改、補款、退款、取消或在逾時後由工作人員確認作廢。
5. 後台先完成備料，再完成製作。跨鍋製作會在同一資料庫交易中逐鍋扣糖；容量不足時只記錄實際完成數量。
6. 前台可供應現貨、部分領取或一次送出已備妥商品。短時間的復原操作會使用具版本檢查的 RPC；若後續裝置已有操作，資料庫會拒絕不安全的復原。
7. 顧客 `/track` 只透過受限 RPC 取得訂單編號、製作/領取狀態與預估等待時間，不回傳購買明細、金額或付款紀錄。關閉營業後 RPC 立即停止回傳訂單，已開啟的查詢頁透過營業狀態 Realtime 與輪詢更新。
8. 收攤後可新增成本、保存結算草稿、完成結算及匯出 CSV/Excel/列印報表。逾時訂單不會自動取消，前台須人工確認；若攤商延遲，應保留訂單。

## 資料一致性與安全

- 訂單編號由營業日序號交易產生，超過 999 仍保留完整數字。
- 建單、收款、修改、現金調整、取消/作廢、備料、製作、現貨、領取及糖鍋操作由受限 RPC 執行，使用資料列鎖、冪等識別碼與操作收據。
- 內部資料表只授權 authenticated，並由 RLS 限制至 `staff_members` allowlist；匿名使用者只可讀取公開營業狀態及執行公開查詢函式。
- 不要透過 SQL Editor 或 service role 從前端繞過操作 RPC。定期備份 Supabase 資料庫，重要 migration 前建立還原點。

## 本地檢查與限制

- JavaScript 語法：`node --check app.js`
- PostgreSQL migration 與交易測試：需要 Supabase 相容的 `auth`、`storage`、`auth.uid()` 與 `supabase_realtime`。本次變更已在本機 PostgreSQL 16 相容測試資料庫執行 migration 及建單冪等、折扣、首鍋/糖鍋容量、跨鍋製作、取消/退款、作廢退款及關閉公開查詢測試。
- 本地驗證未連接實際 Supabase 專案，因此正式 Auth、Storage、Realtime、手機瀏覽器與 CDN 載入仍需部署後驗收。PDF 採用瀏覽器列印/儲存為 PDF。
