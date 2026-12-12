// 公開的 Supabase anon key 與專案 URL 可放在前端；
// 絕對不可在此填入 service_role key、資料庫密碼或任何私人金鑰。
window.SABAI_CONFIG = Object.freeze({
  supabaseUrl: "https://YOUR_PROJECT_REF.supabase.co",
  supabaseAnonKey: "YOUR_SUPABASE_ANON_KEY",
  publicSiteUrl: "https://YOUR_DEPLOYED_DOMAIN/track"
});
