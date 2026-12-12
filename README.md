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
  publicSiteUrl: "https://YOUR_DOMAIN/#/track"
});
```

在 **Project Settings → API** 取得 Project URL 與 publishable/anon key。這個公開 key 會出現在瀏覽器，安全性依賴 Auth、allowlist、RLS 及 RPC 權限政策。**絕不可將 `service_role` key、資料庫密碼或私人 token 放入 `config.js`、HTML 或任何前端檔案。** `.env.example` 只是範例，純靜態網站不會自動載入環境變數。

網站以 `index.html` 作為入口；套件使用版本固定的 CDN URL，使用者瀏覽器需能連線至 CDN。此環境無法連線 CDN 取得檔案雜湊，因此尚未設定 SRI `integrity` 屬性。

## 部署

- **GitHub Pages：** Repository → Settings → Pages，選擇部署分支及根目錄。
- **Netlify：** 匯入 Repository，Build command 留空，Publish directory 設為 Repository 根目錄。
- **Vercel：** 選擇 Other，Root Directory 為 Repository 根目錄，不需 build command。

部署完成後，將 `config.js` 的 `publicSiteUrl` 改為正式網站根路徑加上 `#/track`，並以 HTTPS 開啟網站。QR 頁面會使用此網址產生顧客查詢 QR Code。

## 開始營業及日常操作

1. 登入後檢查品牌、商品、優惠與糖鍋設定；資料庫已含番茄、番茄＋蜜餞、葡萄、蘋果、草莓及 2/3 串優惠範例。
2. 從「營業場次」建立具名稱的新場次。場次可同日多次建立；每一場的訂單編號自 A001 起算，前一場資料保留。工作人員可重新開啟同一場次，建立新場次則須以管理員身份確認尚未完成的訂單。
3. 糖鍋預設煮糖15分鐘，可按「提前完成煮糖」或與其不同的「結束本鍋」。結束後按「開始煮糖」會建立下一鍋。鍋量是預估值，不會因尚未煮好、容量不足或超過預估產量而阻擋製作；備料仍須先完成。超量只記錄提示及糖量統計，不會扣成負數。
4. 前台建單可選擇先記錄未付款或立即收款；未付款訂單不會進入製作。已付款訂單可修改、補款、退款、取消或在逾時後由工作人員確認作廢。
5. 後台先完成備料，再完成製作。糖鍋產量僅供管理參考，製作數量可高於每鍋預估25串；修正製作數量時，減少數量不會錯誤回補已用糖量。
6. 前台可逐串部分領取、全部送出或直接交付已付款訂單；直接交付不需先備料或製作，也不會重複扣糖。每串有獨立識別碼，資料庫鎖定及版本檢查會避免跨裝置重複領取或覆蓋較新狀態。
7. 顧客 `/track` 只透過受限 RPC 取得訂單編號、製作/領取狀態與預估等待時間，不回傳購買明細、金額或付款紀錄。關閉營業後 RPC 立即停止回傳訂單，已開啟的查詢頁透過營業狀態 Realtime 與輪詢更新。
8. 收攤後可新增成本、保存結算草稿、完成結算及匯出 CSV/Excel/列印報表。逾時訂單不會自動取消，前台須人工確認；若攤商延遲，應保留訂單。

## V2 增量資料庫 migration

目前已部署的 Supabase 專案**不要重跑根目錄 `database.sql`**。先在 Supabase 建立資料庫備份／還原點，再依序確認：

1. `database.sql` 已成功套用，且現有 Auth、`staff_members` allowlist、RLS、Storage buckets 及 Realtime 正常。
2. 將 `migrations/20261212_sabai_v2.sql` 全文貼入 Supabase **SQL Editor**，一次執行。migration 以單一 transaction 套用，會增加場次名稱、逐串領取資料及 RPC，並調整糖鍋估算限制；既有訂單會回填逐串識別，營業資料、商品、帳號及設定不會在 migration 中清除。
3. 只有 migration 成功後才部署本分支的網站檔案。部署前確認 GitHub Pages 使用原本的專案根路徑及固定 `#/track` 查詢網址；保留 `config.js` 目前的 Supabase URL、公鑰和正式 `publicSiteUrl`。
4. 管理員及工作人員在前後台各自重新登入，確認新 RPC 成功、Realtime 更新正常。測試時勿使用正式營業場次或進行實際付款。

Migration 可重複執行，並會保留資料；但已使用 V2 功能後，不建議以 SQL 直接反向刪除新欄位、逐串表或限制，因為這可能破壞已建立的單串操作紀錄。部署遇到問題時，先將網站程式回復到前一版，暫停新增／修改操作並保留 V2 schema；若必須回復資料庫，請使用 migration 前建立的 Supabase 還原點，或由資料庫管理者依實際資料制定向前修復 SQL。**不要在正式資料庫執行 `tests/v2-smoke.sql`，也不要重跑 `database.sql`。**

## 營業場次及資料管理

- 場次名稱、日期及資料均獨立；同一天可多場，切換時訂單號由 `A001` 重啟。舊場次報表、訂單、退款、糖鍋及成本不會併入新場次。
- 建立新場次或結束營業遇到未付款、未製作或未領取訂單時，系統會警告；未完成訂單不會自動取消、退款或標成已領取。若選擇繼續，必須使用管理員帳號確認。
- 「歷史場次」可查看營業收入、訂單、商品數、折扣、退款、支出及淨利，並匯出詳細訂單 CSV 或完整場次 JSON 備份。
- 系統設定的「系統重置」僅管理員可用。先匯出所有場次，再輸入「確認清除所有營業紀錄」；目前開啟的場次必須先結束。資料庫 RPC 會在交易中刪除場次營業資料，但保留商品、品牌、員工、優惠、成本分類及系統設定。
- 顧客查詢路徑仍是固定 `#/track`。查詢僅涵蓋目前營業場次，結束營業後不公開歷史場次；不用因場次更新重印 QR Code。

## 完成訂單管理及提醒

- 前台已全部交付的訂單及後台已全部製作的訂單各自以資料庫完成時間計算10秒隱藏倒數；修改視窗會暫停倒數。隱藏只影響主要列表，可由「查看已交付訂單／查看已完成訂單」找回，並不刪除資料。
- 前台部分領取視窗逐串選取，已領取項目不可在一般領取流程重複選取；「修改領取狀態」可修正誤送，金額及付款紀錄不變。
- 已付款且尚未製作完成的訂單顯示等待分鐘及秒數；10分鐘列入提醒區、15分鐘彈出警示及提示音、20分鐘使用紅色強烈提示。前台及後台分別顯示警示。提示音受瀏覽器自動播放政策影響，可從「提示音設定」啟用及測試。

## 本地測試

本 Repository 的 PostgreSQL smoke 測試會建立和刪除資料，因此僅允許在名稱**完全為 `sabai_v2_test`** 的隔離資料庫執行：

```sh
# 在 Supabase 相容的本地測試環境建立 sabai_v2_test，
# 並先套用 database.sql 及 migrations/20261212_sabai_v2.sql。
psql "$SABAI_TEST_DATABASE_URL" -f tests/v2-smoke.sql
```

測試腳本在資料庫名稱不符時會立即拒絕執行，並在通過時 rollback 所有測試資料。其涵蓋逐串識別、部分領取及更正、未備料直接交付與復原、未開始糖鍋仍可製作、超過容量統計、糖鍋結束及新鍋、製作數量更正不回補糖量、場次冪等與過期裝置防護、同日重複名稱、多場次 `A001`、大於999的訂單號、管理員刪除／重置、資料保留及匿名權限。

## 資料一致性與安全

- 訂單編號由營業日序號交易產生，超過 999 仍保留完整數字。
- 建單、收款、修改、現金調整、取消/作廢、備料、製作、現貨、領取及糖鍋操作由受限 RPC 執行，使用資料列鎖、冪等識別碼與操作收據。
- 內部資料表只授權 authenticated，並由 RLS 限制至 `staff_members` allowlist；匿名使用者只可讀取公開營業狀態及執行公開查詢函式。
- 不要透過 SQL Editor 或 service role 從前端繞過操作 RPC。定期備份 Supabase 資料庫，重要 migration 前建立還原點。

## 本地檢查與限制

- JavaScript 語法：`node --check app.js`
- Migration 已在隔離 PostgreSQL 16 測試資料庫執行，且重複執行通過；`tests/v2-smoke.sql` 的 PostgreSQL 交易及資料權限 assertions 通過。這不是對正式 Supabase 或真實多裝置連線的驗證。
- 本次不連線、不修改也不清除正式 Supabase 資料；正式 Auth、Storage、Realtime、多裝置競態、行動瀏覽器/CDN 載入及 GitHub Pages 路徑，仍須在部署前的測試專案或部署後人工驗收。PDF 匯出採瀏覽器列印／儲存為 PDF。
