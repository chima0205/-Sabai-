(() => {
  "strict";

  const cfg = window.SABAI_CONFIG || {};
  const app = document.getElementById("app");
  const toastRegion = document.getElementById("toast-region");
  let supabase = null;
  let session = null;
  let state = {
    store:null, business:null, settings:null, products:[], rules:[], orders:[],
    items:[], units:[], businessSessions:[], sessionSummaries:[], batch:null, expenses:[], settlement:null, cart:{}, note:"",
    filter:"全部", search:"", selectedKitchen:new Set(), route:"dashboard",
    connection:"online", staffAccess:[], authError:"", deviceId:localStorage.getItem("sabai-device-id") || crypto.randomUUID(),
    operationKeys:{}, pendingOrderKey:null, showDelivered:false, showKitchenCompleted:false,
    pausedHideOrders:new Set(), hideGrace:{}, alertKeys:new Set(), pendingSessionCreate:null,
    pendingSessionCreateName:""
  };
  let liveChannel = null;
  const toastDedupe = new Map();
  localStorage.setItem("sabai-device-id", state.deviceId);

  const hashRoute = () => (location.hash.replace(/^#/, "") || "/dashboard").replace(/\/$/, "");
  const money = n => `NT$${Number(n || 0).toLocaleString("zh-TW")}`;
  const esc = value => String(value ?? "").replace(/[&<>"']/g, c => ({
    "&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#039;"
  })[c]);
  const routeLabel = route => ({
    "/dashboard":"主選單","/pos":"前台 POS","/kitchen":"後台製作",
    "/reports":"營業報表","/settings":"系統設定","/qr":"QR 立牌","/track":"顧客查詢","/history":"歷史場次"
  }[route] || "撒麥 Sabai");

  function toast(message, undo, options={}) {
    const key=options.key||message;
    const previous=toastDedupe.get(key)||0;
    if(Date.now()-previous<2500)return;
    toastDedupe.set(key,Date.now());
    const el = document.createElement("div");
    const level=options.level||(/失敗|錯誤|無法|不足|不可|逾時/.test(message)?"error":"success");
    el.className = `toast toast-${level}`;
    el.innerHTML = `<span class="toast-message">${esc(message)}</span>`;
    if (undo) {
      const btn = document.createElement("button");
      btn.className = "btn secondary";
      btn.textContent = "復原";
      btn.onclick = async () => { await undo(); el.remove(); };
      el.appendChild(btn);
    }
    if(options.persistent||level==="error"||level==="warning"){
      const close=document.createElement("button");
      close.className="toast-close";close.type="button";close.setAttribute("aria-label","關閉通知");
      close.textContent="×";close.onclick=()=>el.remove();el.appendChild(close);
    }
    toastRegion.appendChild(el);
    if(!options.persistent&&level!=="error"&&level!=="warning")
      setTimeout(() => el.remove(), undo ? 9000 : 4000);
  }

  function modal(title, body, footer = "") {
    const backdrop = document.createElement("div");
    backdrop.className = "modal-backdrop";
    backdrop.innerHTML = `<div class="modal"><div class="order-card-header"><h2 style="margin:0">${esc(title)}</h2><button class="btn ghost" data-close>關閉</button></div><div style="margin-top:12px">${body}</div><div class="top-actions" style="margin-top:14px">${footer}</div></div>`;
    backdrop.querySelector("[data-close]").onclick = () => backdrop.remove();
    backdrop.onclick = e => { if (e.target === backdrop) backdrop.remove(); };
    app.appendChild(backdrop);
    return backdrop;
  }

  function getSupabase() {
    if (!cfg.supabaseUrl || cfg.supabaseUrl.includes("YOUR_PROJECT")) return null;
    if (!window.supabase) return null;
    return window.supabase.createClient(cfg.supabaseUrl, cfg.supabaseAnonKey);
  }

  async function init() {
    supabase = getSupabase();
    if (!supabase) {
      app.innerHTML = `<div class="login-wrap"><div class="login-card"><h1>撒麥 Sabai</h1><p>尚未設定 Supabase。</p><ol><li>複製 <code>config.js</code> 中的專案 URL 與 anon key。</li><li>不得填入 service role key。</li><li>在 Supabase 執行 <code>database.sql</code>。</li></ol></div></div>`;
      return;
    }
    const { data } = await supabase.auth.getSession();
    session = data.session;
    supabase.auth.onAuthStateChange((event, newSession) => {
      session = newSession;
      setTimeout(async()=>{
        if (newSession?.access_token) await supabase.realtime.setAuth(newSession.access_token);
        if (hashRoute() !== "/track") {
          await loadAll();
          setupRealtime();
        }
        render();
      },0);
    });
    window.addEventListener("hashchange", async () => {
      await loadAll();
      render();
    });
    document.addEventListener("visibilitychange", () => {
      if (!document.hidden && hashRoute() === "/track") loadPublicTracking().then(render);
    });
    setInterval(() => {
      if (hashRoute() === "/track") loadPublicTracking().then(renderPreservingFocus);
      else if(session&&state.staffAccess.length){ updateTimeoutAlerts(); renderPreservingFocus(); }
    }, 12000);
    setInterval(() => {
      if(session&&state.staffAccess.length&&hashRoute()!=="/track"){updateTimeoutAlerts();renderPreservingFocus();}
    },1000);
    window.addEventListener("offline", () => { state.connection="offline"; toast("連線中斷：資料尚未送出，請確認網路後再操作。"); render(); });
    window.addEventListener("online", () => { state.connection="online"; toast("連線已恢復，正在重新取得最新資料。"); loadAll().then(render); });
    await loadAll();
    setupRealtime();
    render();
  }

  async function loadAll() {
    if (!supabase) return;
    const route = hashRoute();
    if (route === "/track") {
      await loadPublicTracking();
      return;
    }
    if (!session) {
      state.staffAccess=[];
      state.business=null;
      state.orders=[];
      return;
    }
    const {data:staffData,error:staffError}=await supabase.rpc("get_staff_access");
    if(staffError){
      state.authError=`工作人員權限驗證失敗：${staffError.message}`;
      state.staffAccess=[];
      return;
    }
    state.staffAccess=Array.isArray(staffData)?staffData:[];
    if(!state.staffAccess.length){
      state.authError="此帳號尚未獲授權為工作人員，請聯絡管理員設定 staff_members。";
      state.business=null;
      state.orders=[];
      return;
    }
    state.authError="";
    const storeId=state.staffAccess[0].store_id;
    const [store, sessions, settings, products, rules] = await Promise.all([
      supabase.from("stores").select("*").eq("id",storeId).maybeSingle(),
      supabase.from("business_sessions").select("*").eq("store_id",storeId).order("opened_at",{ascending:false}),
      supabase.from("settings").select("*").eq("store_id",storeId).maybeSingle(),
      supabase.from("products").select("*").eq("store_id",storeId).order("display_order"),
      supabase.from("discount_rules").select("*").eq("store_id",storeId).order("required_quantity")
    ]);
    const queryError=[store,sessions,settings,products,rules].find(result=>result.error)?.error;
    if(queryError){
      toast(`資料載入失敗：${queryError.message}`);
      return;
    }
    state.store = store.data;
    state.settings = settings.data;
    state.products = products.data || [];
    state.rules = rules.data || [];
    state.businessSessions=sessions.data||[];
    state.business = (sessions.data || []).find(s => s.status === "open") || (sessions.data || [])[0] || null;
    if(route==="/history"){
      const {data:summaryData,error:summaryError}=await supabase.rpc("get_business_session_summaries",{p_store_id:storeId});
      if(summaryError)toast(`歷史場次統計載入失敗：${summaryError.message}`);
      state.sessionSummaries=summaryData||[];
    }
    if (state.business) await loadBusinessData();
  }

  async function loadBusinessData() {
    const [orders, batches, expenses, settlement, transactions, liveStatus] = await Promise.all([
      supabase.from("orders").select("*,order_items(*)").eq("business_session_id",state.business.id).order("created_at",{ascending:true}),
      supabase.from("sugar_batches").select("*").eq("business_session_id",state.business.id).order("batch_number",{ascending:false}),
      supabase.from("expense_items").select("*").eq("business_session_id",state.business.id),
      supabase.from("settlements").select("*").eq("business_session_id",state.business.id).maybeSingle(),
      supabase.from("payment_transactions").select("*").eq("business_session_id",state.business.id),
      supabase.rpc("get_staff_live_status",{p_session_id:state.business.id,p_extra_quantity:0})
    ]);
    const queryError=[orders,batches,expenses,settlement,transactions].find(result=>result.error)?.error;
    if(queryError){
      toast(`營業資料載入失敗：${queryError.message}`);
      return;
    }
    const orderItemIds=(orders.data||[]).flatMap(o=>(o.order_items||[]).map(i=>i.id));
    const units=orderItemIds.length
      ?await supabase.from("order_item_units").select("id,order_item_id,unit_number,collected_at,collection_source,collection_operation_key")
        .in("order_item_id",orderItemIds)
      :{data:[],error:null};
    state.orders = orders.data || [];
    state.units = units.error ? [] : units.data||[];
    if(units.error)toast(`逐串領取資料載入失敗：${units.error.message}`);
    state.items = (orders.data || []).flatMap(o => o.order_items || []);
    state.batch = (batches.data || [])[0] || null;
    state.expenses = expenses.data || [];
    state.settlement = settlement.data;
    state.transactions = transactions.data || [];
    if(liveStatus.error)toast(`營運狀態載入失敗：${liveStatus.error.message}`);
    else state.staffLiveStatus=liveStatus.data;
  }

  async function loadPublicTracking() {
    if (!supabase) return;
    const { data, error } = await supabase.rpc("get_public_tracking");
    state.publicTracking = error ? {open:false,orders:[],error:error.message} : data;
    state.store = error ? null : data?.store || null;
    if(!error&&!state.store){
      const {data:storeData}=await supabase.rpc("get_public_store");
      state.store=storeData||null;
    }
  }

  function setupRealtime() {
    if (!supabase) return;
    if(liveChannel)supabase.removeChannel(liveChannel);
    const channel = supabase.channel(`sabai-live-${session?.user?.id||"public"}`);
    channel.on("postgres_changes",{event:"*",schema:"public",table:"public_status"},async () => {
      if(hashRoute()==="/track"){await loadPublicTracking();render();}
    });
    const internalTables=session&&state.staffAccess.length?["orders","order_items","order_item_units","payment_transactions","sugar_batches","sugar_usage_logs","fulfillment_logs","business_sessions","products","settings","discount_rules","expense_items","settlements"]: [];
    internalTables.forEach(table => {
      channel.on("postgres_changes",{event:"*",schema:"public",table},async () => {
        await loadAll();
        renderPreservingFocus();
      });
    });
    channel.subscribe(status => {
      if (status === "SUBSCRIBED") state.connection="online";
    });
    liveChannel=channel;
  }

  function brandName() { return state.store?.name || "撒麥 Sabai"; }
  function logoHtml() {
    return state.store?.logo_url
      ? `<img src="${esc(state.store.logo_url)}" alt="${esc(brandName())}">`
      : `<span aria-hidden="true" style="font-size:34px">🍓</span>`;
  }

  function topbar(route) {
    const internal = route !== "/track";
    return `<header class="topbar"><div class="brand">${logoHtml()}<div><div>${esc(brandName())}</div><small>${routeLabel(route)}</small></div></div>${internal ? `
      <div class="topbar-actions"><span class="session-label">${esc(state.business?.session_name||"未營業")}</span>
        <div class="busy-indicator ${busyClass()}">${busyLabel()}<br>${Number(state.staffLiveStatus?.new_order_wait||0)} 分鐘</div>
        <button class="btn ghost" onclick="location.hash='/pos'">前台</button>
        <button class="btn ghost" onclick="location.hash='/kitchen'">後台</button>
        <button class="btn recalculate" onclick="Sabai.recalculate()">重新計算</button>
        <button class="btn ghost" onclick="Sabai.sugarModal()">糖鍋管理</button>
        <details class="more-menu"><summary class="btn ghost">更多</summary><nav class="menu-links">
          <a href="#/dashboard">主選單</a><a href="#/sessions">營業場次</a><a href="#/history">歷史場次</a>
          <a href="#/reports">營業報表</a><a href="#/settings">系統設定</a><a href="#/qr">QR Code 立牌</a>
          <button class="btn ghost" onclick="Sabai.soundModal()">提示音設定</button>
          <button class="btn ghost" onclick="Sabai.toggleWakeLock()">防休眠</button>
          <button class="btn ghost" onclick="Sabai.toggleFullscreen()">全螢幕</button>
          <button class="btn ghost" onclick="Sabai.logout()">登出</button>
        </nav></details>
      </div>` : ""}</header>`;
  }

  function render() {
    if (!supabase) return;
    const route = hashRoute();
    if (route !== "/track" && (!session || !state.staffAccess.length)) {
      renderLogin();
      return;
    }
    if (route === "/track") {
      app.innerHTML = renderTrack();
      return;
    }
    let body = "";
    if (route === "/pos") body = renderPos();
    else if (route === "/kitchen") body = renderKitchen();
    else if (route === "/reports") body = renderReports();
    else if (route === "/settings") body = renderSettings();
    else if (route === "/qr") body = renderQr();
    else if (route === "/sessions") body = renderSessions();
    else if (route === "/history") body = renderHistory();
    else body = renderDashboard();
    app.innerHTML = `<div class="app-shell">${state.connection==="offline" ? '<div class="offline-banner">連線中斷：資料尚未送出，請勿在無網路時確認付款或領取。</div>' : ""}${topbar(route)}${renderTimeoutStrip()}${body}</div>`;
  }
  function renderPreservingFocus(){
    if(app.querySelector(".modal-backdrop") || app.querySelector("details[open]"))return;
    const note=document.getElementById("pos-note");
    if(note)state.note=note.value;
    const active=document.activeElement;
    const id=active?.id;
    const start=typeof active?.selectionStart==="number"?active.selectionStart:null;
    const end=typeof active?.selectionEnd==="number"?active.selectionEnd:null;
    render();
    if(!id)return;
    const next=document.getElementById(id);
    if(next){next.focus();if(start!==null)next.setSelectionRange(start,end);}
  }

  function renderLogin() {
    app.innerHTML = `<div class="login-wrap"><div class="login-card">${logoHtml()}<h1>${esc(brandName())}</h1><p>${hashRoute()==="/pos"?"前台 POS":hashRoute()==="/kitchen"?"後台製作":"工作人員"}登入</p>${state.authError?`<p class="notice">${esc(state.authError)}</p>`:""}<div class="form-grid">
      <input id="login-email" type="email" autocomplete="username" placeholder="Email">
      <input id="login-password" type="password" autocomplete="current-password" placeholder="密碼">
      <button class="btn" id="login-button">登入</button>
      ${session?'<button class="btn ghost" id="logout-button">登出目前帳號</button>':""}
      <small>請使用個別工作人員帳號登入，各裝置可同時登入。</small>
    </div></div></div>`;
    document.getElementById("login-button").onclick = async () => {
      const email = document.getElementById("login-email").value.trim();
      const password = document.getElementById("login-password").value;
      const { error } = await supabase.auth.signInWithPassword({email,password});
      if (error) toast(`登入失敗：${error.message}`);
      else {
        await loadAll();
        if(state.staffAccess.length){if(hashRoute()==="/dashboard")render();else if(!["/pos","/kitchen"].includes(hashRoute()))location.hash="/dashboard";else render();}
        else render();
      }
    };
    document.getElementById("logout-button")?.addEventListener("click",async()=>{
      const {error}=await supabase.auth.signOut();
      if(error)toast(`登出失敗：${error.message}`);
      else{session=null;state.authError="";render();}
    });
  }

  function renderDashboard() {
    if (!state.business) {
      return `<main class="container"><div class="card"><h1>尚未開始營業場次</h1><p>可依不同活動建立獨立場次，訂單編號將從 A001 開始。</p><button class="btn" onclick="Sabai.businessModal()">建立新營業場次</button></div></main>`;
    }
    return `<main class="container"><h1>營業主選單</h1>${liveSummary()}<div class="grid-info">
      ${metric("目前場次",state.business.session_name||"營業場次")}
      ${metric("營業狀態",state.business.status==="open"?"營業中":"已關閉")}
      ${metric("本場訂單",state.orders.length)}
      ${metric("公開查詢",state.business.public_tracking_enabled?"開放":"關閉")}
    </div><div class="top-actions" style="margin-top:10px"><button class="btn" onclick="Sabai.businessModal()">建立新營業場次</button><button class="btn ghost" onclick="location.hash='/sessions'">場次管理</button><button class="btn ghost" onclick="location.hash='/history'">歷史營業紀錄</button></div><div class="kitchen-layout" style="margin-top:14px">
      ${menuCard("/pos","前台 POS","點餐、收款、訂單、領取")}
      ${menuCard("/kitchen","後台製作","備料、製作、糖鍋")}
      ${menuCard("/reports","營業報表","銷售、成本、利潤")}
      ${menuCard("/settings","系統設定","品牌、商品、優惠、參數")}
      ${menuCard("/qr","QR 立牌","顧客查詢網站列印")}
      ${menuCard("/track","顧客查詢預覽","公開訂單進度")}
    </div></main>`;
  }
  function metric(label,value) { return `<div class="metric"><span>${esc(label)}</span><strong>${esc(value)}</strong></div>`; }
  function menuCard(route,title,desc) {
    return `<div class="card"><h2>${esc(title)}</h2><p>${esc(desc)}</p><button class="btn" onclick="location.hash='${route}'">進入</button></div>`;
  }

  function busyClass(){
    const wait=Number(state.staffLiveStatus?.new_order_wait||0);
    return wait>=20?"wait-red":wait>=10?"wait-yellow":"wait-green";
  }
  function busyLabel(){
    const wait=Number(state.staffLiveStatus?.new_order_wait||0);
    return wait>=20?"非常繁忙":wait>=10?"繁忙":"順暢";
  }
  function waitingProductionOrders(){
    return state.orders.filter(o=>o.lifecycle_status==="active"
      &&o.payment_status!=="unpaid"&&o.production_status!=="completed"
      &&remainingNeeded(o)>0);
  }
  function orderWaitSeconds(order){
    const start=new Date(order.paid_at||order.created_at).getTime();
    return Math.max(0,Math.floor((Date.now()-start)/1000));
  }
  function formatWait(order){
    const seconds=orderWaitSeconds(order);
    return `${String(Math.floor(seconds/60)).padStart(2,"0")}:${String(seconds%60).padStart(2,"0")}`;
  }
  function updateTimeoutAlerts(){
    for(const order of waitingProductionOrders()){
      const minutes=Math.floor(orderWaitSeconds(order)/60);
      for(const threshold of [15,20]){
        if(minutes<threshold)continue;
        const key=`sabai-timeout:${state.business?.id}:${order.id}:${threshold}:${hashRoute()}`;
        if(localStorage.getItem(key))continue;
        localStorage.setItem(key,"1");
        const remaining=remainingNeeded(order);
        const names=(order.order_items||[]).filter(i=>i.quantity-i.produced_quantity-i.ready_stock_quantity
          -i.voided_quantity-i.collected_quantity>0)
          .map(i=>`${i.product_name_snapshot} ${Math.max(0,i.quantity-i.produced_quantity-i.ready_stock_quantity-i.voided_quantity-i.collected_quantity)}串`)
          .join("、");
        const message=`${order.order_number} 訂單已等待 ${minutes} 分鐘，尚有 ${remaining} 串${names?`（${names}）`:""}未完成，請確認是否漏單。`;
        toast(message,null,{level:threshold===20?"error":"warning",persistent:true,
          key:`timeout-${state.business?.id}-${order.id}-${threshold}`});
        playBeep(Number(localStorage.getItem("sabai-sound-volume")||70)/100);
      }
    }
  }
  function renderTimeoutStrip(){
    if(!["/pos","/kitchen"].includes(hashRoute()))return "";
    const overdue=waitingProductionOrders().filter(o=>orderWaitSeconds(o)>=600);
    if(!overdue.length)return "";
    return `<section class="timeout-strip ${overdue.some(o=>orderWaitSeconds(o)>=1200)?"severe":""}"><strong>待處理超時訂單 ${overdue.length} 筆</strong><div class="timeout-list">${overdue.map(o=>`<button class="btn ${orderWaitSeconds(o)>=1200?"danger":"ghost"}" onclick="document.getElementById('order-${o.id}')?.scrollIntoView({behavior:'smooth',block:'center'})">${esc(o.order_number)}｜等待 ${formatWait(o)}｜剩 ${remainingNeeded(o)} 串</button>`).join("")}</div></section>`;
  }
  function sugarProgressCard(){
    const batch=state.batch;
    if(!batch)return "";
    const duration=Math.max(1,Number(batch.cooking_duration||15)*60);
    const remainingSeconds=batch.status==="cooking"&&batch.estimated_ready_at
      ?Math.max(0,Math.ceil((new Date(batch.estimated_ready_at).getTime()-Date.now())/1000)):0;
    const elapsed=batch.status==="cooking"?Math.max(0,duration-remainingSeconds):
      batch.status==="available"||batch.status==="low"?duration:0;
    const pct=Math.min(100,Math.round(elapsed/duration*100));
    const left=`${String(Math.floor(remainingSeconds/60)).padStart(2,"0")}:${String(remainingSeconds%60).padStart(2,"0")}`;
    const status=batch.status==="cooking"?"煮糖中":batch.status==="not_started"?"尚未開始":
      batch.status==="depleted"?"本鍋已用完，請確認並更換": "煮糖完成，可使用";
    const expected=Number(batch.capacity||0);
    const remaining=Math.max(0,Number(batch.remaining_capacity||0));
    return `<section class="sugar-strip"><div class="sugar-strip-heading"><strong>第 ${batch.batch_number} 鍋｜${status}</strong><span>預估產量 ${expected} 串｜預估剩餘 ${remaining} 串</span>${batch.status==="cooking"?`<span>剩餘 ${left}</span>`:""}</div><progress class="sugar-progress ${batch.status}" max="100" value="${pct}" aria-label="煮糖進度 ${pct}%"></progress></section>`;
  }
  function liveSummary(){
    if(!state.business)return "";
    const waiting=waitingProductionOrders();
    const waitingQty=waiting.reduce((sum,o)=>sum+remainingNeeded(o),0);
    const preparedQty=state.orders.filter(o=>o.lifecycle_status==="active"&&o.preparation_status==="completed")
      .reduce((sum,o)=>(o.order_items||[]).reduce((n,i)=>n+Math.max(0,i.prepared_quantity-i.produced_quantity),sum),0);
    const madeToCollect=state.orders.filter(o=>o.lifecycle_status==="active"&&o.production_status==="completed")
      .reduce((sum,o)=>sum+Math.max(0,totalQuantity(o)-collectedCount(o)),0);
    const overdue=waiting.filter(o=>orderWaitSeconds(o)>=600).length;
    return `<section class="live-strip">
      ${metric("場次",state.business.session_name||"營業場次")}
      ${metric("狀態",state.business.status==="open"?"營業中":"已結束")}
      ${metric("待製作",`${waiting.length} 單／${waitingQty} 串`)}
      ${metric("已備料",`${preparedQty} 串`)}
      ${metric("完成待取",`${madeToCollect} 串`)}
      ${metric("超時訂單",overdue)}
      ${metric("目前糖鍋",state.batch?.batch_number??"—")}
      ${metric("糖鍋預估剩餘",Math.max(0,Number(state.batch?.remaining_capacity||0)))}
      ${metric("新單等待",`${Number(state.staffLiveStatus?.new_order_wait||0)} 分鐘`)}
    </section>${sugarProgressCard()}`;
  }
  function orderIsHidden(order,surface){
    if(state.pausedHideOrders.has(order.id))return false;
    const grace=Number(state.hideGrace[`${surface}:${order.id}`]||0);
    if(grace>Date.now())return false;
    if(order.lifecycle_status!=="active")return false;
    const done=surface==="pos"
      ?order.fulfillment_status==="fully_collected"
      :order.production_status==="completed"||order.fulfillment_status==="fully_collected";
    if(!done)return false;
    const timestamp=surface==="pos"?order.fulfilled_at:(order.production_status==="completed"?order.completed_at:order.fulfilled_at);
    return Boolean(timestamp&&Date.now()-new Date(timestamp).getTime()>=10000);
  }
  function orderHideCountdown(order,surface){
    if(state.pausedHideOrders.has(order.id))return null;
    const grace=Number(state.hideGrace[`${surface}:${order.id}`]||0);
    if(grace>Date.now())return Math.max(1,Math.ceil((grace-Date.now())/1000));
    const timestamp=surface==="pos"?order.fulfilled_at:(order.production_status==="completed"?order.completed_at:order.fulfilled_at);
    if(!timestamp)return null;
    return Math.max(0,10-Math.floor((Date.now()-new Date(timestamp).getTime())/1000));
  }

  function paidRevenue() {
    return (state.transactions||[]).reduce((sum,t)=>{
      return sum+(t.transaction_type==="refund"?-Number(t.amount||0):Number(t.amount||0));
    },0);
  }
  function remainingNeeded(o) {
    return (o.order_items || []).reduce((sum,i) => sum+Math.max(0,i.quantity-i.produced_quantity-i.ready_stock_quantity-i.voided_quantity-i.collected_quantity),0);
  }
  function collectedCount(o) {
    return (o.order_items||[]).reduce((sum,i)=>sum+Number(i.collected_quantity||0),0);
  }
  function totalQuantity(o) {
    return (o.order_items||[]).reduce((sum,i)=>sum+Number(i.quantity||0),0);
  }
  function orderCardClass(o) {
    if (["cancelled","voided"].includes(o.lifecycle_status)) return o.lifecycle_status;
    if (o.fulfillment_status==="fully_collected") return "fulfilled";
    if (o.fulfillment_status==="partially_collected") return "partial";
    if (o.payment_status==="unpaid") return "unpaid";
    if (o.production_status==="completed") return "completed";
    if (o.preparation_status==="completed") return "prepared";
    return "waiting";
  }

  function renderPos() {
    if (!state.business) return renderDashboard();
    const acceptingOrders=state.business.status==="open";
    const cartItems = state.products.map(p=>({p,qty:Number(state.cart[p.id]||0)})).filter(x=>x.qty>0);
    const subtotal = cartItems.reduce((s,x)=>s+x.p.price*x.qty,0);
    const qty = cartItems.reduce((s,x)=>s+x.qty,0);
    const discount = calculateClientDiscount(qty);
    const total = Math.max(0,subtotal-discount);
    const unpaid = state.orders.filter(o=>o.payment_status==="unpaid"&&o.lifecycle_status==="active").length;
    const unfinished = state.orders.filter(o=>o.fulfillment_status!=="fully_collected"&&o.lifecycle_status==="active").length;
    const cards = state.products.map(p => {
      const n=Number(state.cart[p.id]||0);
      return `<article class="product-card ${p.is_sold_out?"sold-out":""}" ${p.is_sold_out||!acceptingOrders?"":"onclick=\"Sabai.changeCart('"+p.id+"',1)\""}>
        <div class="product-photo">${p.image_url?`<img src="${esc(p.image_url)}" alt="${esc(p.name)}">`:esc(p.fallback_icon||"🍡")}</div>
        <h3>${esc(p.name)}</h3><strong class="product-price">${money(p.price)}</strong>
        ${p.is_sold_out?'<div class="tag">售完</div>':`<div class="qty-control"><button class="product-add" aria-label="加入${esc(p.name)}" onclick="event.stopPropagation();Sabai.changeCart('${p.id}',1)" ${!acceptingOrders?"disabled":""}>＋</button></div>`}
      </article>`;
    }).join("");
    const orders = filteredOrders().filter(o=>state.showDelivered||!orderIsHidden(o,"pos")).map(o=>posOrderCard(o)).join("");
    const deliveredCount=state.orders.filter(o=>orderIsHidden(o,"pos")).length;
    return `<main class="container">${liveSummary()}<section class="pos-layout" style="margin-top:8px"><div><h2>商品點餐</h2><div class="product-grid">${cards}</div></div>
      <aside class="card cart"><h2>購物車｜${qty} 串</h2><div class="cart-lines">${cartItems.map(x=>`<div class="cart-item"><span class="cart-item-name">${esc(x.p.name)}<small> ${money(x.p.price)}／串</small></span><strong class="cart-item-total">${money(x.p.price*x.qty)}</strong><div class="cart-item-controls"><button class="btn ghost" onclick="Sabai.changeCart('${x.p.id}',-1)" aria-label="減少${esc(x.p.name)}">−</button><strong>${x.qty}</strong><button class="btn ghost" onclick="Sabai.changeCart('${x.p.id}',1)" aria-label="增加${esc(x.p.name)}">＋</button><button class="btn ghost" onclick="Sabai.changeCart('${x.p.id}',-${x.qty})" aria-label="刪除${esc(x.p.name)}">刪除</button></div></div>`).join("")||'<p>尚未選購商品</p>'}</div>
      <div class="cart-checkout"><div class="order-summary"><span>商品小計</span><strong>${money(subtotal)}</strong></div><div class="order-summary discount"><span>優惠折扣</span><strong>−${money(discount)}</strong></div><div class="order-summary total"><span>應收金額</span><strong>${money(total)}</strong></div>
      <textarea id="pos-note" class="field" placeholder="訂單備註" ${!acceptingOrders?"disabled":""}>${esc(state.note)}</textarea>
      <div class="top-actions" style="margin-top:8px"><button class="btn submit-order" onclick="Sabai.createOrder(true)" ${!acceptingOrders||state.submittingOrder?"disabled":""}>確認送出訂單</button><button class="btn secondary" onclick="Sabai.createOrder(false)" ${!acceptingOrders||state.submittingOrder?"disabled":""}>成立未付款訂單</button><button class="btn ghost" onclick="Sabai.clearCart()">清空</button></div>${!acceptingOrders?'<p class="notice">營業已關閉，目前停止建立新訂單。</p>':""}</div></aside></section>
      <section><div class="order-card-header"><h2>目前場次訂單</h2><button class="btn ghost" onclick="Sabai.toggleDelivered()">${state.showDelivered?"隱藏":"查看"}已交付訂單 ${deliveredCount}</button></div><div class="toolbar"><select onchange="Sabai.setOrderFilter(this.value)" class="field" style="width:auto">${["全部","未付款","待製作","製作完成","部分領取","完全送出","已取消","已作廢"].map(v=>`<option ${state.filter===v?"selected":""}>${v}</option>`).join("")}</select><input id="pos-order-search" class="field" style="width:min(240px,100%)" placeholder="搜尋訂單編號" value="${esc(state.search)}" oninput="Sabai.setOrderSearch(this.value)"></div><div class="order-list">${orders||'<div class="card">沒有符合的訂單</div>'}</div></section><div class="mobile-cart-summary"><span>${qty} 串</span><strong>應收 ${money(total)}</strong><button class="btn" onclick="document.querySelector('.cart')?.scrollIntoView({behavior:'smooth',block:'center'})">查看購物車</button></div></main>`;
  }

  function calculateClientDiscount(quantity) {
    const dp = Array(quantity+1).fill(0);
    for (let i=1;i<=quantity;i++) dp[i]=0;
    for (const r of state.rules.filter(r=>r.is_active)) {
      for (let i=r.required_quantity;i<=quantity;i++) dp[i]=Math.max(dp[i],dp[i-r.required_quantity]+r.discount_amount);
    }
    return dp[quantity] || 0;
  }
  function filteredOrders() {
    let list=[...state.orders].sort((a,b)=>Number(a.order_number.slice(1))-Number(b.order_number.slice(1)));
    if(!state.showDelivered)list=list.filter(o=>!orderIsHidden(o,"pos"));
    if (state.search) {
      const raw=state.search.trim().toUpperCase();
      const number=raw.replace(/^A/,"");
      const query=/^\d+$/.test(number)?`A${number.padStart(3,"0")}`:raw;
      list=list.filter(o=>o.order_number.includes(query));
    }
    if (state.filter==="未付款") list=list.filter(o=>o.payment_status==="unpaid");
    if (state.filter==="待製作") list=list.filter(o=>o.payment_status==="paid"&&o.production_status==="pending");
    if (state.filter==="製作完成") list=list.filter(o=>o.production_status==="completed");
    if (state.filter==="部分領取") list=list.filter(o=>o.fulfillment_status==="partially_collected");
    if (state.filter==="完全送出") list=list.filter(o=>o.fulfillment_status==="fully_collected");
    if (state.filter==="已取消") list=list.filter(o=>o.lifecycle_status==="cancelled");
    if (state.filter==="已作廢") list=list.filter(o=>o.lifecycle_status==="voided");
    return list;
  }
  function posOrderCard(o) {
    const items=(o.order_items||[]).map(i=>`${esc(i.product_name_snapshot)}×${i.quantity}`).join("、");
    const status = o.lifecycle_status==="cancelled"?"已取消":o.lifecycle_status==="voided"?"已作廢":
      o.fulfillment_status==="fully_collected"?"完全送出":
      o.fulfillment_status==="partially_collected"?"部分領取":
      o.production_status==="completed"?"製作完成":
      o.preparation_status==="completed"?"已備料":
      o.payment_status==="unpaid"?"未付款":"等待備料";
    const overdue=isOverdueForPickup(o);
    const hideSeconds=orderHideCountdown(o,"pos");
    const canDeliver=o.lifecycle_status==="active"&&o.payment_status!=="unpaid"&&o.fulfillment_status!=="fully_collected";
    const lateClass=o.payment_status!=="unpaid"&&o.production_status!=="completed"
      ?orderWaitSeconds(o)>=1200?"late-20":orderWaitSeconds(o)>=600?"late-10":"":"";
    return `<article id="order-${o.id}" class="card order-card ${orderCardClass(o)} ${lateClass}"><div class="order-card-header"><div><div class="order-number">${esc(o.order_number)}</div><small>${new Date(o.created_at).toLocaleTimeString("zh-TW",{hour:"2-digit",minute:"2-digit",timeZone:"Asia/Taipei"})}${o.payment_status!=="unpaid"&&o.production_status!=="completed"?`｜等待 ${formatWait(o)}`:""}</small></div><div class="tag">${esc(status)}</div></div>${overdue?'<p class="notice">逾時未領取，請確認是否因攤商製作延遲；不可自動作廢。</p>':""}
      ${hideSeconds!==null?`<div class="hidden-countdown">已全部交付，${hideSeconds} 秒後自動隱藏　<button class="btn ghost" onclick="Sabai.editCollection('${o.id}')">修改領取狀態</button><div class="countdown-bar"><span style="width:${hideSeconds*10}%"></span></div></div>`:""}
      <p>${items}</p><div class="grid-info" style="grid-template-columns:repeat(4,minmax(0,1fr))">
        ${metric("原價",money(o.subtotal))}${metric("折扣",money(o.discount_amount))}${metric("應收",money(o.total_amount))}${metric("領取",`${collectedCount(o)}/${totalQuantity(o)}`)}
      </div><div class="top-actions" style="margin-top:8px">
        ${(o.payment_status==="unpaid"||o.payment_status==="balance_due")&&o.lifecycle_status==="active"?`<button class="btn" onclick="Sabai.pay('${o.id}')">${o.payment_status==="unpaid"?"確認收款":"補收差額"}</button>`:""}
        ${o.payment_status==="partially_refunded"&&o.lifecycle_status==="active"?`<button class="btn" onclick="Sabai.adjustPayment('${o.id}')">記錄退款差額</button>`:""}
        ${o.lifecycle_status==="active"?`<button class="btn ghost" onclick="Sabai.editOrder('${o.id}')">修改訂單</button><button class="btn ghost" onclick="Sabai.cancelOrder('${o.id}')">取消訂單</button>`:""}
        ${overdue?`<button class="btn danger" onclick="Sabai.voidOrder('${o.id}')">確認逾時作廢</button>`:""}
        ${canDeliver?`<button class="btn ghost" onclick="Sabai.fulfillmentModal('${o.id}')">部分領取</button><button class="btn" onclick="Sabai.fulfillAll('${o.id}')">全部送出</button><button class="btn danger" onclick="Sabai.directDeliver('${o.id}')">直接交付</button>`:""}
        ${o.lifecycle_status==="active"&&o.payment_status!=="unpaid"&&(o.fulfillment_status==="fully_collected"||o.fulfillment_status==="partially_collected")?`<button class="btn secondary" onclick="Sabai.editCollection('${o.id}')">修改領取狀態</button>`:""}
      </div></article>`;
  }
  function isOverdueForPickup(order) {
    if(!state.business||order.lifecycle_status!=="active"||order.fulfillment_status==="fully_collected")return false;
    const parts=date=>Object.fromEntries(new Intl.DateTimeFormat("en-GB",{
      timeZone:"Asia/Taipei",year:"numeric",month:"2-digit",day:"2-digit",
      hour:"2-digit",minute:"2-digit",hourCycle:"h23"
    }).formatToParts(date).map(p=>[p.type,p.value]));
    const created=parts(new Date(order.created_at));
    const current=parts(new Date());
    const createdDate=`${created.year}-${created.month}-${created.day}`;
    return createdDate===state.business.business_date&&
      Number(created.hour)*60+Number(created.minute)<18*60+30&&
      Number(current.hour)*60+Number(current.minute)>=19*60+30;
  }

  function renderKitchen() {
    if (!state.business) return renderDashboard();
    const paid = state.orders.filter(o=>o.payment_status!=="unpaid"&&o.lifecycle_status==="active"&&o.fulfillment_status!=="fully_collected");
    const waitingPrep = paid.filter(o=>o.preparation_status==="pending");
    const waitingProd = paid.filter(o=>o.production_status==="pending");
    const completed = paid.filter(o=>o.production_status==="completed");
    const pendingQuantity = o => remainingNeeded(o);
    const summary = {};
    state.products.forEach(p=>summary[p.id]={name:p.name,pendingPrep:0,pendingProd:0,completed:0});
    paid.forEach(o=>{
      (o.order_items||[]).forEach(i=>{
        const s=summary[i.product_id] || (summary[i.product_id]={name:i.product_name_snapshot,pendingPrep:0,pendingProd:0,completed:0});
        const remaining=i.quantity-i.produced_quantity-i.ready_stock_quantity-i.voided_quantity;
        if(o.preparation_status==="pending") s.pendingPrep+=remaining;
        if(o.production_status==="pending") s.pendingProd+=remaining;
        if(o.production_status==="completed") s.completed+=i.produced_quantity;
      });
    });
    const tableRows=Object.values(summary).map(s=>`<tr><td>${esc(s.name)}</td><td>${s.pendingPrep}</td><td>${s.pendingProd}</td><td>${s.completed}</td></tr>`).join("");
    const kitchenOrders=[...state.orders].filter(o=>state.showKitchenCompleted||!orderIsHidden(o,"kitchen"))
      .sort((a,b)=>Number(a.order_number.slice(1))-Number(b.order_number.slice(1)));
    const hiddenKitchenCount=state.orders.filter(o=>orderIsHidden(o,"kitchen")).length;
    const cards=kitchenOrders.map(o=>{
      const cls=o.lifecycle_status==="active"?(
        o.payment_status==="unpaid"?"unpaid":
        o.production_status==="completed"||o.fulfillment_status==="fully_collected"?"completed":
        o.preparation_status==="completed"?"prepared":"waiting"
      ): "waiting";
      const items=(o.order_items||[]).map(i=>{
        const need=Math.max(0,i.quantity-i.produced_quantity-i.ready_stock_quantity-i.voided_quantity-i.collected_quantity);
        return `<div class="cart-row"><span>${esc(i.product_name_snapshot)}（原 ${i.quantity}）</span><span>現貨 ${i.ready_stock_quantity}｜需製作 ${need}</span></div>`;
      }).join("");
      const hideSeconds=orderHideCountdown(o,"kitchen");
      const lateClass=o.payment_status!=="unpaid"&&o.lifecycle_status==="active"
        &&o.production_status!=="completed"
        ?orderWaitSeconds(o)>=1200?"late-20":orderWaitSeconds(o)>=600?"late-10":"":"";
      return `<article id="order-${o.id}" class="card kitchen-card ${cls} ${lateClass}"><label><input type="checkbox" onchange="Sabai.toggleKitchen('${o.id}',this.checked)" ${state.selectedKitchen.has(o.id)? "checked":""}> <strong>${esc(o.order_number)}</strong></label>
        <div class="tag">${o.payment_status==="unpaid"?"未付款":o.lifecycle_status==="cancelled"?"已取消":"已付款"}</div>
        ${o.updated_at&&o.version>1?'<div class="tag">訂單可能已修改</div>':""}
        ${hideSeconds!==null?`<div class="hidden-countdown">已全部製作完成，${hideSeconds} 秒後自動隱藏　<button class="btn ghost" onclick="Sabai.modifyProduction('${o.id}')">修改</button><div class="countdown-bar"><span style="width:${hideSeconds*10}%"></span></div></div>`:""}
        ${items}<div class="top-actions" style="margin-top:8px"><button class="btn" onclick="Sabai.markPrepared('${o.id}')" ${o.payment_status==="unpaid"||o.lifecycle_status!=="active"||o.preparation_status==="completed"?"disabled":""}>備料完成</button><button class="btn" onclick="Sabai.markProduced('${o.id}')" ${o.payment_status==="unpaid"||o.lifecycle_status!=="active"||o.preparation_status!=="completed"||o.production_status==="completed"?"disabled":""}>製作完成</button>${o.order_items.some(i=>Number(i.produced_quantity)>0)?`<button class="btn secondary" onclick="Sabai.modifyProduction('${o.id}')">修改製作數量</button>`:""}</div></article>`;
    }).join("");
    return `<main class="container"><h1>後台備料及製作</h1>${liveSummary()}<section class="grid-info">
      ${metric("優先備料",waitingPrep[0]?.order_number||"—")}
      ${metric("優先製作",waitingProd[0]?.order_number||"—")}
      ${metric("待製作串數",waitingProd.reduce((s,o)=>s+pendingQuantity(o),0))}
      ${metric("已完成串數",completed.reduce((s,o)=>s+o.order_items.reduce((q,i)=>q+i.produced_quantity,0),0))}
      ${metric("糖鍋剩餘",state.batch?.remaining_capacity ?? "-")}
      ${metric("煮糖計時",state.batch?.status==="cooking"?"進行中":state.batch?.status||"尚未開始")}
    </section><section class="card" style="margin:14px 0"><h2>商品數量總表</h2><div class="table-wrap"><table><thead><tr><th>商品</th><th>待備料</th><th>待製作</th><th>已完成</th></tr></thead><tbody>${tableRows}</tbody></table></div></section>
      <div class="order-card-header"><h2>製作訂單</h2><button class="btn ghost" onclick="Sabai.toggleKitchenCompleted()">${state.showKitchenCompleted?"隱藏":"查看"}已完成訂單 ${hiddenKitchenCount}</button></div><div class="toolbar"><button class="btn" onclick="Sabai.batchPrepared()">批次備料完成</button><button class="btn" onclick="Sabai.batchProduced()">批次製作完成</button><button class="btn ghost" onclick="Sabai.clearKitchenSelection()">取消選取</button></div><section class="kitchen-layout" style="margin-top:12px">${cards||'<div class="card">目前沒有待製作訂單</div>'}</section></main>`;
  }

  function renderTrack() {
    const p=state.publicTracking;
    if (!p || p.open===false) {
      return `<main class="closed-screen"><div>${logoHtml()}<h1>今日營業已結束</h1><p>${p?.error?"目前無法取得即時營業狀態，請確認網路連線。":"感謝您的支持！訂單查詢服務已關閉，期待下次再見。"}</p></div></main>`;
    }
    const orders=p.orders||[];
    const waitClass=minutes=>Number(minutes)>=Number(p.wait_red_threshold??20)?"wait-red":
      Number(minutes)>=Number(p.wait_yellow_threshold??10)?"wait-yellow":"wait-green";
    const cards=orders.map(o=>{
      const status=o.lifecycle_status==="cancelled"||o.lifecycle_status==="voided"?"已取消或作廢":
        o.fulfillment_status==="fully_collected"?"商品已領取，感謝您的購買！":
        o.production_status==="completed"?"您的糖葫蘆已製作完成，歡迎回到攤位領取！":"等待製作";
      const cls=o.fulfillment_status==="fully_collected"?"fulfilled":o.production_status==="completed"?"completed":"waiting";
      return `<article class="card order-card ${cls}" onclick="Sabai.showPublicOrder('${esc(o.order_number)}')"><div class="order-card-header"><div class="order-number">${esc(o.order_number)}</div><div class="tag">已領取 ${o.collected_quantity}/${o.total_quantity}</div></div><p>${esc(status)}</p>${o.production_status==="completed"?"":`<small class="${waitClass(o.estimated_wait)}">預估等待 ${Number(o.estimated_wait||0)} 分鐘</small>`}</article>`;
    }).join("");
    return `<main class="container">${topbar("/track")}<h1>撒麥 Sabai 即時訂單進度</h1><div class="card"><p>目前新訂單預估等待：<strong class="${waitClass(p.new_order_wait)}">${Number(p.new_order_wait||0)} 分鐘</strong></p><label>我的訂單編號查詢</label><div class="toolbar"><input id="track-search" class="field" placeholder="A001 或 1"><button class="btn" onclick="Sabai.searchTrack()">查詢</button></div></div>
      <div class="card" style="margin:12px 0"><strong>取餐注意事項：</strong><p>凡於晚上6:30前完成點餐的顧客，請於晚上7:30前領取商品，逾時未領取之訂單將作廢處理。</p></div>
      <h2>目前公開訂單進度</h2><div class="order-list">${cards||'<div class="card">目前沒有已付款訂單</div>'}</div><p style="text-align:center">感謝您的支持！</p></main>`;
  }

    function renderReports() {
      if (!state.business) return renderDashboard();
      const revenue=paidRevenue();
      const subtotal=state.orders.reduce((s,o)=>s+Number(o.subtotal||0),0);
      const discount=state.orders.reduce((s,o)=>s+Number(o.discount_amount||0),0);
      const costs=state.expenses.reduce((s,e)=>s+Number(e.amount||0),0);
      const profit=revenue-costs;
      const rate=revenue?profit/revenue*100:null;
      const sold={};
      state.orders.filter(o=>o.lifecycle_status==="active").forEach(o=>(o.order_items||[]).forEach(i=>{sold[i.product_name_snapshot]=(sold[i.product_name_snapshot]||0)+i.quantity;}));
      const ranking=Object.entries(sold).sort((a,b)=>b[1]-a[1]);
      const hourly={};
      (state.transactions||[]).forEach(t=>{
        const hour=Number(new Intl.DateTimeFormat("en-US",{timeZone:"Asia/Taipei",hour:"2-digit",hourCycle:"h23"}).format(new Date(t.created_at)));
        hourly[hour]=(hourly[hour]||0)+(t.transaction_type==="refund"?-Number(t.amount||0):Number(t.amount||0));
      });
      const settlement=state.settlement?.status==="settled"?"已完成結算":state.expenses.length?"結算中":"尚未結算";
      return `<main class="container"><h1>營業報表</h1><div class="toolbar"><button class="btn" onclick="Sabai.exportCsv()">下載 CSV</button><button class="btn" onclick="Sabai.exportExcel()">下載 Excel</button><button class="btn" onclick="Sabai.exportPdf()">下載 PDF</button></div><section class="grid-info" style="margin-top:12px">
        ${metric("實收營業額",money(revenue))}${metric("訂單數",state.orders.length)}${metric("商品原價",money(subtotal))}${metric("優惠折扣",money(discount))}
        ${metric("總成本",state.expenses.length?money(costs):"尚未結算")}
        ${metric("淨利潤",state.expenses.length?money(profit):"尚未結算")}
        ${metric("利潤率",state.expenses.length?(rate===null?"不適用":`${rate.toFixed(1)}%`):"尚未結算")}
        ${metric("結算狀態",settlement)}
      </section><div class="kitchen-layout" style="margin-top:14px"><section class="card"><h2>商品銷量排行</h2><div class="table-wrap"><table><thead><tr><th>商品</th><th>數量</th></tr></thead><tbody>${ranking.map(r=>`<tr><td>${esc(r[0])}</td><td>${r[1]}</td></tr>`).join("")||'<tr><td colspan="2">尚無銷售資料</td></tr>'}</tbody></table></div></section>
        <section class="card"><h2>各時段銷售</h2><div class="table-wrap"><table><thead><tr><th>時段</th><th>營業額</th></tr></thead><tbody>${Array.from({length:24},(_,h)=>[h,hourly[h]||0]).filter(x=>x[1]>0).map(x=>`<tr><td>${x[0]}:00–${x[0]+1}:00</td><td>${money(x[1])}</td></tr>`).join("")||'<tr><td colspan="2">尚無已付款銷售</td></tr>'}</tbody></table></div></section></div>
        <section class="card" style="margin-top:14px"><h2>成本結算</h2><div class="toolbar"><button class="btn" onclick="Sabai.expenseModal()">新增成本</button><button class="btn ghost" onclick="Sabai.saveExpenseDraft()">保存草稿</button><button class="btn" onclick="Sabai.confirmSettlement()">確認完成結算</button></div><div class="table-wrap"><table><thead><tr><th>分類</th><th>項目</th><th>金額</th><th>操作</th></tr></thead><tbody>${state.expenses.map(e=>`<tr><td>${esc(e.category)}</td><td>${esc(e.name)}</td><td>${money(e.amount)}</td><td><button class="btn ghost" onclick="Sabai.deleteExpense('${e.id}')">刪除</button></td></tr>`).join("")||'<tr><td colspan="4">尚未填寫成本</td></tr>'}</tbody></table></div></section>
        <section class="card" style="margin-top:14px"><h2>歷史營業場次</h2><div class="toolbar"><button class="btn ghost" onclick="location.hash='/history'">查看歷史場次報表</button></div></section></main>`;
    }

    function renderSettings() {
      const products=state.products.map(p=>`<tr><td>${esc(p.name)}</td><td>${money(p.price)}</td><td>${p.is_active?"上架":"下架"}｜${p.is_sold_out?"售完":"販售中"}</td><td><button class="btn ghost" onclick="Sabai.productModal('${p.id}')">編輯</button></td></tr>`).join("");
      const rules=state.rules.map(r=>`<tr><td>${r.required_quantity} 串</td><td>${money(r.discount_amount)}</td><td>${r.is_active?"啟用":"停用"}</td><td><button class="btn ghost" onclick="Sabai.discountModal('${r.id}')">編輯</button></td></tr>`).join("");
      const s=state.settings||{};
      return `<main class="container"><h1>系統設定</h1><div class="top-actions"><button class="btn ghost" onclick="location.hash='/qr'">QR 立牌</button></div>
        <section class="card" style="margin-top:12px"><h2>品牌設定</h2><div class="form-grid"><input id="store-name" value="${esc(state.store?.name||"撒麥 Sabai")}" placeholder="攤商名稱"><input id="store-slogan" value="${esc(state.store?.slogan||"")}" placeholder="品牌標語"><input id="store-logo" type="file" accept="image/png,image/jpeg,image/webp"><div class="top-actions"><button class="btn" onclick="Sabai.saveBrand()">保存品牌</button>${state.store?.logo_url?'<button class="btn ghost" onclick="Sabai.removeLogo()">移除 Logo</button>':""}</div></div></section>
        <section class="card" style="margin-top:12px"><h2>商品管理</h2><button class="btn" onclick="Sabai.productModal()">新增商品</button><div class="table-wrap"><table><thead><tr><th>商品</th><th>價格</th><th>狀態</th><th>操作</th></tr></thead><tbody>${products}</tbody></table></div></section>
        <section class="card" style="margin-top:12px"><h2>優惠規則</h2><button class="btn" onclick="Sabai.discountModal()">新增優惠</button><div class="table-wrap"><table><thead><tr><th>所需串數</th><th>折扣</th><th>狀態</th><th>操作</th></tr></thead><tbody>${rules}</tbody></table></div></section>
        <section class="card" style="margin-top:12px"><h2>糖鍋與等待時間</h2><div class="form-grid"><label>每鍋預估產量<input id="set-capacity" type="number" value="${s.sugar_capacity||25}"></label><label>煮糖時間（分鐘）<input id="set-cooking" type="number" value="${s.sugar_cooking_minutes||15}"></label><label>裹糖冷卻時間（分鐘）<input id="set-production" type="number" value="${s.production_minutes||3}"></label><label>糖量不足提醒<input id="set-low" type="number" value="${s.sugar_low_threshold||5}"></label><label>黃色等待門檻<input id="set-yellow" type="number" value="${s.wait_yellow_threshold||10}"></label><label>紅色等待門檻<input id="set-red" type="number" value="${s.wait_red_threshold||20}"></label><label>手動等待時間（分鐘，留白為自動估算）<input id="set-wait-override" type="number" min="0" value="${s.wait_time_override??""}"></label><button class="btn" onclick="Sabai.saveSettings()">保存設定</button></div></section>
        ${isAdmin()?`<section class="card system-reset" style="margin-top:12px"><h2>系統重置</h2><p class="notice">不可復原：清除所有已結束場次、訂單、收退款、製作/領取、糖鍋、成本及營業統計。商品、品牌、圖片、員工權限、優惠、成本分類及系統設定會保留。請先下載備份。</p><div class="top-actions"><button class="btn secondary" onclick="Sabai.downloadAllBusinessBackup()">下載全部營業資料備份</button><button class="btn danger" onclick="Sabai.resetBusinessHistory()">清除所有營業紀錄</button></div></section>`:""}
      </main>`;
    }

    function isAdmin(){
      return state.staffAccess.some(member=>member.role==="admin"&&member.store_id===state.store?.id);
    }
    function renderSessions(){
      const rows=state.businessSessions.map(s=>`<tr><td>${esc(s.session_name||"營業場次")}</td><td>${s.business_date}</td><td>${s.status==="open"?"營業中":"已結束"}</td><td>${new Date(s.opened_at).toLocaleString("zh-TW")}</td><td>${s.closed_at?new Date(s.closed_at).toLocaleString("zh-TW"):"—"}</td><td><button class="btn ghost" onclick="Sabai.viewSession('${s.id}')">查看報表</button><button class="btn secondary" onclick="Sabai.exportSessionBackup('${s.id}')">匯出備份</button>${isAdmin()&&s.status!=="open"?`<button class="btn danger" onclick="Sabai.deleteSession('${s.id}')">刪除此場次</button>`:""}</td></tr>`).join("");
      return `<main class="container"><h1>營業場次管理</h1><p>同一天可建立多個場次；新場次從 A001 開始，舊資料維持獨立並保留。</p><div class="top-actions"><button class="btn" onclick="Sabai.businessModal()">建立新營業場次</button><button class="btn ghost" onclick="location.hash='/history'">歷史場次報表</button></div><div class="table-wrap card" style="margin-top:12px"><table><thead><tr><th>場次名稱</th><th>日期</th><th>狀態</th><th>開始時間</th><th>結束時間</th><th>操作</th></tr></thead><tbody>${rows||'<tr><td colspan="6">目前沒有營業場次</td></tr>'}</tbody></table></div></main>`;
    }
    function renderHistory(){
      return `<main class="container"><h1>歷史營業場次</h1><p>各場次的銷售、收退款、成本及訂單資料分開保存；顧客頁僅顯示目前營業場次。</p><div class="top-actions"><button class="btn ghost" onclick="location.hash='/sessions'">場次管理</button></div><div class="table-wrap card" style="margin-top:12px"><table><thead><tr><th>場次名稱</th><th>日期</th><th>時間</th><th>訂單</th><th>商品銷量</th><th>收入</th><th>折扣</th><th>退款</th><th>成本</th><th>淨利</th><th>資料</th></tr></thead><tbody>${state.sessionSummaries.map(s=>`<tr><td>${esc(s.session_name||"營業場次")}</td><td>${s.business_date}</td><td>${new Date(s.opened_at).toLocaleTimeString("zh-TW",{hour:"2-digit",minute:"2-digit"})}–${s.closed_at?new Date(s.closed_at).toLocaleTimeString("zh-TW",{hour:"2-digit",minute:"2-digit"}):"營業中"}</td><td>${s.order_count}</td><td>${s.product_quantity}</td><td>${money(s.revenue)}</td><td>${money(s.discount)}</td><td>${money(s.refunds)}</td><td>${money(s.costs)}</td><td>${money(s.profit)}</td><td><button class="btn ghost" onclick="Sabai.viewSession('${s.id}')">查看詳細</button><button class="btn secondary" onclick="Sabai.exportSessionReport('${s.id}')">匯出</button></td></tr>`).join("")||'<tr><td colspan="11">目前沒有歷史場次</td></tr>'}</tbody></table></div></main>`;
    }
    async function getSessionData(sessionId){
      const [sessionResult,orders,transactions,expenses,batches,settlement]=await Promise.all([
        supabase.from("business_sessions").select("*").eq("id",sessionId).maybeSingle(),
        supabase.from("orders").select("*,order_items(*)").eq("business_session_id",sessionId).order("created_at"),
        supabase.from("payment_transactions").select("*").eq("business_session_id",sessionId),
        supabase.from("expense_items").select("*").eq("business_session_id",sessionId),
        supabase.from("sugar_batches").select("*").eq("business_session_id",sessionId).order("batch_number"),
        supabase.from("settlements").select("*").eq("business_session_id",sessionId).maybeSingle()
      ]);
      const error=[sessionResult,orders,transactions,expenses,batches,settlement].find(r=>r.error)?.error;
      if(error)throw error;
      return {session:sessionResult.data,orders:orders.data||[],transactions:transactions.data||[],
        expenses:expenses.data||[],batches:batches.data||[],settlement:settlement.data};
    }
    async function viewSession(sessionId){
      try{
        const data=await getSessionData(sessionId);
        const revenue=data.transactions.reduce((sum,t)=>sum+(t.transaction_type==="refund"?-Number(t.amount):Number(t.amount)),0);
        const refunds=data.transactions.filter(t=>t.transaction_type==="refund").reduce((sum,t)=>sum+Number(t.amount),0);
        const discounts=data.orders.reduce((sum,o)=>sum+Number(o.discount_amount),0);
        const quantity=data.orders.reduce((sum,o)=>sum+(o.order_items||[]).reduce((n,i)=>n+Number(i.quantity),0),0);
        const costs=data.expenses.reduce((sum,e)=>sum+Number(e.amount),0);
        const m=modal(`${data.session.session_name||"營業場次"}｜${data.session.business_date}`,
          `<div class="grid-info">${metric("訂單",data.orders.length)}${metric("商品銷量",quantity)}${metric("營業收入",money(revenue))}${metric("折扣",money(discounts))}${metric("退款",money(refunds))}${metric("成本",money(costs))}${metric("淨利",money(revenue-costs))}</div><p>開始 ${new Date(data.session.opened_at).toLocaleString("zh-TW")}｜結束 ${data.session.closed_at?new Date(data.session.closed_at).toLocaleString("zh-TW"):"尚未結束"}</p><div class="table-wrap"><table><thead><tr><th>訂單</th><th>付款</th><th>製作</th><th>領取</th><th>原價</th><th>折扣</th><th>應收</th></tr></thead><tbody>${data.orders.map(o=>`<tr><td>${esc(o.order_number)}</td><td>${esc(o.payment_status)}</td><td>${esc(o.production_status)}</td><td>${esc(o.fulfillment_status)}</td><td>${money(o.subtotal)}</td><td>${money(o.discount_amount)}</td><td>${money(o.total_amount)}</td></tr>`).join("")||'<tr><td colspan="7">沒有訂單</td></tr>'}</tbody></table></div>`,
          `<button class="btn secondary" onclick="Sabai.exportSessionBackup('${sessionId}')">匯出場次資料</button><button class="btn" onclick="Sabai.exportSessionReport('${sessionId}')">匯出報表 CSV</button><button class="btn ghost" data-close>關閉</button>`);
        m.querySelector("[data-close]").onclick=()=>m.remove();
      }catch(error){toast(`歷史場次載入失敗：${error.message}`);}
    }
    async function exportSessionBackup(sessionId,download=true){
      try{
        const data=await getSessionData(sessionId);
        const orderIds=data.orders.map(o=>o.id);
        const batchIds=data.batches.map(b=>b.id);
        const [fulfillments,auditBySession,auditByOrder,sugarByBatch,sugarByOrder]=await Promise.all([
          orderIds.length?supabase.from("fulfillment_logs").select("*").in("order_id",orderIds):Promise.resolve({data:[],error:null}),
          supabase.from("audit_logs").select("*").eq("business_session_id",sessionId),
          orderIds.length?supabase.from("audit_logs").select("*").in("order_id",orderIds):Promise.resolve({data:[],error:null}),
          batchIds.length?supabase.from("sugar_usage_logs").select("*").in("sugar_batch_id",batchIds):Promise.resolve({data:[],error:null}),
          orderIds.length?supabase.from("sugar_usage_logs").select("*").in("order_id",orderIds):Promise.resolve({data:[],error:null})
        ]);
        const error=[fulfillments,auditBySession,auditByOrder,sugarByBatch,sugarByOrder].find(r=>r.error)?.error;
        if(error)throw error;
        const uniqueById=rows=>[...new Map(rows.map(row=>[row.id,row])).values()];
        const units=orderIds.length?await supabase.from("order_item_units").select("*")
          .in("order_item_id",data.orders.flatMap(o=>o.order_items.map(i=>i.id))):{data:[],error:null};
        if(units.error)throw units.error;
        const backup={exported_at:new Date().toISOString(),session:data.session,orders:data.orders,
          transactions:data.transactions,expenses:data.expenses,batches:data.batches,settlement:data.settlement,
          units:units.data||[],fulfillment_logs:fulfillments.data||[],
          audit_logs:uniqueById([...(auditBySession.data||[]),...(auditByOrder.data||[])]),
          sugar_usage_logs:uniqueById([...(sugarByBatch.data||[]),...(sugarByOrder.data||[])])};
        if(download)downloadBlob(JSON.stringify(backup,null,2),`sabai-session-${sessionId}-backup.json`,"application/json");
        return backup;
      }catch(error){toast(`場次備份失敗：${error.message}`);return null;}
    }
    async function exportSessionReport(sessionId){
      const data=await getSessionData(sessionId);
      const rows=data.orders.map(o=>({場次:data.session.session_name,日期:data.session.business_date,訂單:o.order_number,
        時間:o.created_at,原價:o.subtotal,折扣:o.discount_amount,應收:o.total_amount,
        付款:o.payment_status,製作:o.production_status,領取:o.fulfillment_status}));
      if(!rows.length)return toast("此場次沒有訂單");
      const headers=Object.keys(rows[0]);
      const csv="\ufeff"+[headers.join(","),...rows.map(r=>headers.map(h=>`"${String(r[h]??"").replace(/"/g,'""')}"`).join(","))].join("\r\n");
      downloadBlob(csv,`sabai-session-${sessionId}.csv`,"text/csv;charset=utf-8");
    }
    async function deleteSession(sessionId){
      if(!isAdmin())return toast("只有管理員可以刪除營業場次");
      const info=state.businessSessions.find(s=>s.id===sessionId);
      if(!info||info.status==="open")return toast("目前營業中的場次不可刪除");
      let data;
      try{data=await getSessionData(sessionId);}catch(error){return toast(`無法取得刪除影響範圍：${error.message}`);}
      const quantity=data.orders.reduce((sum,o)=>sum+(o.order_items||[]).reduce((n,i)=>n+i.quantity,0),0);
      if(!confirm(`即將永久刪除「${info.session_name}」${info.business_date} 的 ${data.orders.length} 筆訂單、${quantity} 串商品、${data.transactions.length} 筆收退款、${data.expenses.length} 筆成本及糖鍋紀錄。將先下載備份，確定繼續？`))return;
      const backup=await exportSessionBackup(sessionId);
      if(!backup)return;
      const exact=`刪除此場次 ${sessionId}`;
      if(prompt(`請輸入以下文字以再次確認：\n${exact}`)!==exact)return;
      const {error}=await supabase.rpc("delete_business_session",{p_session_id:sessionId,p_confirmation:exact});
      if(error)return toast(`刪除場次失敗：${error.message}`);
      toast("指定營業場次及其營業資料已刪除");await loadAll();render();
    }
    async function downloadAllBusinessBackup(){
      const backups=[];
      for(const row of state.businessSessions){
        const backup=await exportSessionBackup(row.id,false);
        if(!backup)return false;
        backups.push(backup);
      }
      downloadBlob(JSON.stringify({exported_at:new Date().toISOString(),sessions:backups},
        null,2),`sabai-all-business-backup-${new Date().toISOString().slice(0,10)}.json`,"application/json");
      return true;
    }
    async function resetBusinessHistory(){
      if(!isAdmin())return toast("只有管理員可以清除營業紀錄");
      const open=state.businessSessions.filter(s=>s.status==="open").length;
      if(open)return toast("請先結束所有營業場次，再執行系統重置");
      if(!confirm(`不可復原：將清除 ${state.businessSessions.length} 個營業場次及全部相關營業資料，保留商品、品牌、帳號、權限、優惠及系統設定。請先下載備份。確定繼續？`))return;
      if(!await downloadAllBusinessBackup())return;
      const exact="確認清除所有營業紀錄";
      if(prompt(`請輸入「${exact}」以再次確認`)!==exact)return;
      const {error}=await supabase.rpc("reset_business_history",{p_store_id:state.store.id,p_confirmation:exact});
      if(error)return toast(`清除營業紀錄失敗：${error.message}`);
      toast("營業紀錄已清除，系統設定與商品資料已保留");
      state.business=null;state.businessSessions=[];state.orders=[];state.units=[];state.batch=null;
      await loadAll();render();
    }

    function renderQr() {
      const url=cfg.publicSiteUrl?.includes("YOUR_DEPLOYED")?"尚未設定正式顧客網址":cfg.publicSiteUrl;
      return `<main class="container"><button class="btn ghost" onclick="location.hash='/dashboard'">← 返回主選單</button><h1>顧客 QR Code 立牌</h1><div class="kitchen-layout"><div class="card"><h2>立牌預覽</h2><div id="qr-preview" style="min-height:220px;background:white;text-align:center;padding:16px;border:1px solid #d7c29f"><strong style="font-size:28px">${esc(brandName())}</strong><div id="qr-canvas" style="margin:12px"></div><p>掃描 QR Code 查看訂單進度</p><p>請記住您的訂單編號</p><small>凡於晚上6:30前點餐，請於晚上7:30前領取。</small></div></div><div class="card"><h2>列印設定</h2><p>顧客固定網址：<code>${esc(url)}</code></p><select id="qr-size" class="field"><option value="A4">A4</option><option value="A5">A5</option></select><div class="top-actions" style="margin-top:12px"><button class="btn" onclick="Sabai.generateQr()">產生 QR Code</button><button class="btn" onclick="Sabai.downloadQrPdf()">下載可列印 PDF</button></div></div></div></main>`;
    }

    async function requireOnline() {
      if (!navigator.onLine) { toast("目前離線，操作尚未送出"); return false; }
      return true;
    }
    function operationKey(name,id="") {
      const key=`${name}:${id}`;
      state.operationKeys[key] ||= crypto.randomUUID();
      return state.operationKeys[key];
    }
    function finishOperation(name,id="") { delete state.operationKeys[`${name}:${id}`]; }
    async function logout(){
      const {error}=await supabase.auth.signOut();
      if(error)return toast(`登出失敗：${error.message}`);
      session=null;state.staffAccess=[];state.authError="";state.business=null;state.orders=[];
      if(liveChannel){await supabase.removeChannel(liveChannel);liveChannel=null;}
      render();
    }

    async function changeCart(id,delta) {
      state.cart[id]=Math.max(0,Number(state.cart[id]||0)+delta);
      localStorage.setItem("sabai-cart-draft",JSON.stringify({cart:state.cart,note:document.getElementById("pos-note")?.value||state.note}));
      render();
    }
    function clearCart() {
      state.cart={}; state.note=""; localStorage.removeItem("sabai-cart-draft"); render();
    }
    async function createOrder(payNow) {
      if (!await requireOnline()) return;
      const items=state.products.filter(p=>Number(state.cart[p.id]||0)>0).map(p=>({product_id:p.id,quantity:Number(state.cart[p.id])}));
      if (!items.length) { toast("購物車不可為空"); return; }
      const note=document.getElementById("pos-note")?.value||state.note||"";
      const fingerprint=JSON.stringify({session:state.business.id,items,note,payNow});
      if(state.pendingOrderFingerprint!==fingerprint){
        state.pendingOrderFingerprint=fingerprint;
        state.pendingOrderKey=crypto.randomUUID();
      }
      const key=state.pendingOrderKey;
      try {
        const {data,error}=await supabase.rpc("create_order",{
          p_session_id:state.business.id,p_items:items,p_note:note,p_pay_now:payNow,p_idempotency_key:key
        });
        if(error) throw error;
        state.pendingOrderKey=null;
        state.pendingOrderFingerprint=null;
        toast(payNow?"訂單已成立並確認收款":"訂單已成立，尚未付款",()=>undoCreateOrder(data));
        clearCart();
        await loadAll(); render();
      } catch(e) { toast(`建立訂單失敗：${e.message}`); }
    }
    async function undoCreateOrder(orderId) {
      const order=state.orders.find(o=>o.id===orderId);
      if(!order)return toast("訂單已不存在，無法復原");
      const refund=order.payment_status==="paid"?Number(order.total_amount):0;
      const {error}=await supabase.rpc("cancel_order",{p_order_id:orderId,p_reason:"操作復原：撤銷新訂單",p_refund_amount:refund,p_idempotency_key:crypto.randomUUID()});
      if(error)return toast(`復原失敗：${error.message}`);
      await loadAll(); render();
    }
    async function pay(orderId) {
      if(!await requireOnline())return;
      const key=operationKey("pay",orderId);
      const {error}=await supabase.rpc("pay_order",{p_order_id:orderId,p_idempotency_key:key});
      if(error)return toast(`確認收款失敗：${error.message}`);
      finishOperation("pay",orderId);
      toast("付款已確認",()=>undoPayment(orderId));
      await loadAll();render();
    }
    async function adjustPayment(orderId){
      const order=state.orders.find(o=>o.id===orderId);
      if(!order)return;
      const netPaid=(state.transactions||[]).filter(t=>t.order_id===orderId).reduce((sum,t)=>sum+(t.transaction_type==="refund"?-Number(t.amount):Number(t.amount)),0);
      const amount=order.payment_status==="balance_due"?order.total_amount-netPaid:netPaid-order.total_amount;
      if(amount<=0)return toast("此訂單目前沒有應補收或應退款金額");
      const type=order.payment_status==="balance_due"?"additional_payment":"refund";
      if(!confirm(`確認已${type==="refund"?"退回":"收取"} ${money(amount)}？`))return;
      const key=operationKey(`cash-${type}`,orderId);
      const {error}=await supabase.rpc("record_cash_adjustment",{
        p_order_id:orderId,p_transaction_type:type,p_amount:amount,
        p_reason:type==="refund"?"訂單差額退款":"訂單差額補款",p_idempotency_key:key
      });
      if(error)return toast(`金額調整失敗：${error.message}`);
      finishOperation(`cash-${type}`,orderId);
      toast(type==="refund"?"退款已記錄":"補款已記錄");await loadAll();render();
    }
    async function undoPayment(orderId) {
      if(!confirm("確定撤銷付款？請確認現金實際已退還。"))return;
      const order=state.orders.find(o=>o.id===orderId);
      if(!order)return;
      const {error}=await supabase.rpc("record_cash_adjustment",{p_order_id:orderId,p_transaction_type:"refund",p_amount:order.total_amount,p_reason:"撤銷付款",p_idempotency_key:crypto.randomUUID()});
      if(error)return toast(`退款失敗：${error.message}`);
      await loadAll();render();
    }
    async function cancelOrder(orderId) {
      const order=state.orders.find(o=>o.id===orderId);
      if(!order)return;
      if(!confirm(order.payment_status==="paid"?"取消已付款訂單需確認並可能需要退款，是否繼續？":"確定取消此訂單？"))return;
      let reason=prompt("取消原因","顧客取消")||"顧客取消";
      const netPaid=(state.transactions||[]).filter(t=>t.order_id===orderId).reduce((sum,t)=>sum+(t.transaction_type==="refund"?-Number(t.amount):Number(t.amount)),0);
      const refundInput=prompt("實際退款金額",String(Math.max(0,netPaid)));
      if(refundInput===null)return;
      const refund=Number(refundInput);
      if(!Number.isInteger(refund)||refund<0||refund>netPaid)return toast("退款金額無效或超過實際已收淨額");
      const {error}=await supabase.rpc("cancel_order",{p_order_id:orderId,p_reason:reason,p_refund_amount:refund,p_idempotency_key:crypto.randomUUID()});
      if(error)return toast(`取消失敗：${error.message}`);
      toast("訂單已取消並完成退款紀錄");
      await loadAll();render();
    }
    async function voidOrder(orderId){
      const order=state.orders.find(o=>o.id===orderId);
      if(!order||!isOverdueForPickup(order))return toast("此訂單尚未符合逾時作廢條件");
      if(!confirm(`確認將 ${order.order_number} 作廢？若因攤商製作延遲，請取消並保留訂單。`))return;
      const reason=prompt("作廢原因","逾時未領取")||"逾時未領取";
      const netPaid=(state.transactions||[]).filter(t=>t.order_id===orderId).reduce((sum,t)=>sum+(t.transaction_type==="refund"?-Number(t.amount):Number(t.amount)),0);
      const refundInput=prompt("實際退款金額",String(Math.max(0,netPaid)));
      if(refundInput===null)return;
      const refund=Number(refundInput);
      if(!Number.isInteger(refund)||refund<0||refund>netPaid)return toast("退款金額無效或超過實際已收淨額");
      const {error}=await supabase.rpc("void_order",{p_order_id:orderId,p_reason:reason,p_refund_amount:refund,p_idempotency_key:crypto.randomUUID()});
      if(error)return toast(`作廢失敗：${error.message}`);
      toast("訂單已作廢並保存退款紀錄");await loadAll();render();
    }
    async function editOrder(orderId) {
      const order=state.orders.find(o=>o.id===orderId);
      if(!order)return;
      const lines=(order.order_items||[]).map(i=>`<div class="form-grid"><label>${esc(i.product_name_snapshot)}<input class="edit-qty" data-item="${i.id}" data-collected="${i.collected_quantity}" type="number" min="${i.collected_quantity}" value="${i.quantity}"></label></div>`).join("");
      const m=modal("修改訂單",`<div class="form-grid">${lines}<textarea id="edit-note" class="field" placeholder="備註">${esc(order.note||"")}</textarea></div>`,
        `<button class="btn" id="save-edit">保存修改</button><button class="btn ghost" data-close-edit>取消</button>`);
      m.querySelector("[data-close-edit]").onclick=()=>m.remove();
      m.querySelector("#save-edit").onclick=async()=>{
        if(!await requireOnline())return;
        const inputs=[...m.querySelectorAll(".edit-qty")];
        const items=[];
        for(const input of inputs){
          const item=(order.order_items||[]).find(i=>i.id===input.dataset.item);
          const qty=Number(input.value);
          if(!Number.isInteger(qty)||qty<Number(input.dataset.collected)){toast("數量必須是整數，且不可低於已領取數量");return;}
          items.push({order_item_id:item.id,product_id:item.product_id,quantity:qty});
        }
        const key=operationKey("edit",orderId);
        const {data,error}=await supabase.rpc("update_order",{
          p_order_id:orderId,p_expected_version:order.version,p_items:items,
          p_note:m.querySelector("#edit-note").value,p_idempotency_key:key
        });
        if(error)return toast(`修改失敗：${error.message}`);
        finishOperation("edit",orderId);
        const adjustment=Number(data?.adjustment||0);
        if(adjustment!==0&&confirm(`${adjustment>0?"需補收":"需退款"} ${money(Math.abs(adjustment))}，是否已完成現金${adjustment>0?"收款":"退款"}並記錄？`)){
          const transactionType=adjustment>0?"additional_payment":"refund";
          const cashKey=operationKey(`edit-${transactionType}`,orderId);
          const result=await supabase.rpc("record_cash_adjustment",{
            p_order_id:orderId,p_transaction_type:transactionType,p_amount:Math.abs(adjustment),
            p_reason:"訂單修改差額",p_idempotency_key:cashKey
          });
          if(result.error){
            m.remove();await loadAll();render();
            return toast(`訂單已修改，但差額記錄失敗：${result.error.message}`);
          }
          finishOperation(`edit-${transactionType}`,orderId);
        }
        m.remove();toast("訂單已修改，後台與顧客網站已同步");await loadAll();render();
      };
    }

    function pauseAutoHide(orderId,dialog,surface){
      state.pausedHideOrders.add(orderId);
      const observer=new MutationObserver(()=>{
        if(dialog.isConnected)return;
        observer.disconnect();
        state.pausedHideOrders.delete(orderId);
        const order=state.orders.find(o=>o.id===orderId);
        if(order&&orderIsCompleteForSurface(order,surface))
          state.hideGrace[`${surface}:${orderId}`]=Date.now()+10000;
        renderPreservingFocus();
      });
      observer.observe(app,{childList:true,subtree:true});
    }
    function orderIsCompleteForSurface(order,surface){
      return surface==="pos"?order.fulfillment_status==="fully_collected":
        order.production_status==="completed"||order.fulfillment_status==="fully_collected";
    }
    function unitSelectionModal(orderId,editing=false){
      const order=state.orders.find(o=>o.id===orderId);
      if(!order)return;
      if(order.payment_status==="unpaid"||order.lifecycle_status!=="active")
        return toast("未付款或已取消的訂單不可交付");
      const units=state.units.filter(u=>{
        const item=order.order_items.find(i=>i.id===u.order_item_id);
        return item&&u.unit_number<=item.quantity-item.voided_quantity;
      })
        .sort((a,b)=>{
          const ia=order.order_items.findIndex(i=>i.id===a.order_item_id);
          const ib=order.order_items.findIndex(i=>i.id===b.order_item_id);
          return ia-ib||a.unit_number-b.unit_number;
        });
      if(!units.length)return toast("此訂單尚未載入逐串商品資料，請重新整理後再試");
      const selected=new Set(editing?units.filter(u=>Boolean(u.collected_at)).map(u=>u.id):[]);
      const body=`<div class="unit-counts" id="unit-counts"></div><div class="unit-list">${units.map(u=>{
        const item=order.order_items.find(i=>i.id===u.order_item_id);
        const collected=Boolean(u.collected_at);
        return `<button type="button" class="unit-card ${collected?"collected":""} ${collected?"selected":""}" data-unit="${u.id}" data-collected="${collected}">
          <strong>${esc(item?.product_name_snapshot||"商品")} 第 ${u.unit_number} 串</strong>
          <span>${collected?"✓ 已領取":editing?"□ 尚未領取":"□ 尚未領取"}</span>
        </button>`;
      }).join("")}</div><p class="notice">${editing?"修改領取狀態會覆蓋此訂單目前的逐串勾選結果，並保留完整操作紀錄。":"可直接交付現場已有成品的商品，不必等待後台製作完成。"}</p>`;
      const dialog=modal(`${editing?"修改領取狀態":"部分領取"}｜${order.order_number}`,body,
        `<button class="btn" id="confirm-units">${editing?"保存領取狀態":"確認本次領取"}</button><button class="btn ghost" data-close-units>取消</button>`);
      pauseAutoHide(orderId,dialog,"pos");
      const update=()=>{
        const total=units.length;
        const already=editing?0:units.filter(u=>u.collected_at).length;
        const selectedCount=[...selected].length;
        const remaining=editing?total-selectedCount:total-already-selectedCount;
        dialog.querySelector("#unit-counts").innerHTML=`
          ${metric("訂單總串數",total)}
          ${metric("先前已領取",editing?units.filter(u=>u.collected_at).length:already)}
          ${metric(editing?"設定為已領取":"本次選取",editing?selectedCount:selectedCount)}
          ${metric("確認後未領",Math.max(0,remaining))}`;
        dialog.querySelector("#confirm-units").disabled=editing?false:selectedCount===0;
        dialog.querySelectorAll(".unit-card").forEach(card=>{
          const unit=units.find(u=>u.id===card.dataset.unit);
          const isSelected=selected.has(unit.id);
          card.classList.toggle("selected",isSelected);
          card.classList.toggle("collected",editing&&Boolean(unit.collected_at));
          card.querySelector("span").textContent=editing
            ?(isSelected?"✓ 設為已領取":"□ 設為未領取")
            :(unit.collected_at?"✓ 已領取":isSelected?"✓ 本次領取":"□ 尚未領取");
        });
      };
      dialog.querySelectorAll(".unit-card").forEach(card=>card.onclick=()=>{
        const unit=units.find(u=>u.id===card.dataset.unit);
        if(!editing&&unit.collected_at)return;
        if(selected.has(unit.id))selected.delete(unit.id);else selected.add(unit.id);
        update();
      });
      dialog.querySelector("[data-close-units]").onclick=()=>dialog.remove();
      dialog.querySelector("#confirm-units").onclick=async()=>{
        if(!await requireOnline())return;
        const key=crypto.randomUUID();
        const {error}=editing
          ?await supabase.rpc("set_order_collected_units",{p_order_id:orderId,p_unit_ids:[...selected],
            p_expected_version:order.version,p_idempotency_key:key})
          :await supabase.rpc("collect_order_units",{p_order_id:orderId,p_unit_ids:[...selected],
            p_source:"direct",p_idempotency_key:key});
        if(error)return toast(`${editing?"修改領取狀態":"領取"}失敗：${error.message}`);
        delete state.hideGrace[`pos:${orderId}`];
        dialog.remove();
        toast(editing?"領取狀態已更新":"本次領取已記錄");
        await loadAll();render();
      };
      update();
    }
    function fulfillmentModal(orderId){unitSelectionModal(orderId,false);}
    function editCollection(orderId){unitSelectionModal(orderId,true);}
    async function useReadyStock(itemId,value) {
      const qty=Number(value||0);
      if(qty<=0)return toast("請輸入現貨數量");
      const key=operationKey("ready-stock",itemId);
      const {error}=await supabase.rpc("use_ready_stock",{p_order_item_id:itemId,p_quantity:qty,p_note:"前台現貨供應",p_idempotency_key:key});
      if(error)return toast(`現貨供應失敗：${error.message}`);
      finishOperation("ready-stock",itemId);
      toast("現貨已供應，後台不再重複製作",()=>undoReadyStock(key));
      await loadAll();render();
    }
    async function undoReadyStock(operationKey){
      const {error}=await supabase.rpc("undo_ready_stock",{p_operation_key:operationKey,p_idempotency_key:crypto.randomUUID()});
      if(error)return toast(`現貨復原失敗：${error.message}`);
      await loadAll();render();
    }
    async function collectItem(itemId,value,source="direct") {
      const qty=Number(value||0);
      if(qty<=0)return toast("請輸入領取數量");
      const units=state.units.filter(u=>u.order_item_id===itemId&&!u.collected_at).slice(0,qty).map(u=>u.id);
      if(units.length!==qty)return toast("尚未領取的商品數量不足");
      const orderId=state.orders.find(o=>o.order_items.some(i=>i.id===itemId))?.id;
      if(!orderId)return;
      const key=crypto.randomUUID();
      const {error}=await supabase.rpc("collect_order_units",{p_order_id:orderId,p_unit_ids:units,
        p_source:source==="kitchen"||source==="ready_stock"?source:"direct",p_idempotency_key:key});
      if(error)return toast(`領取失敗：${error.message}`);
      toast("領取已記錄");await loadAll();render();
    }
    async function undoCollect(operationKey) {
      const {error}=await supabase.rpc("undo_fulfillment",{p_operation_key:operationKey,p_idempotency_key:crypto.randomUUID()});
      if(error)return toast(`領取復原失敗：${error.message}`);
      await loadAll();render();
    }
    async function fulfillAll(orderId) {
      const order=state.orders.find(o=>o.id===orderId);
      if(!order)return;
      const units=[];
      for(const item of order.order_items||[]){
        let ready=Math.max(0,item.produced_quantity+item.ready_stock_quantity-item.waste_quantity-item.collected_quantity);
        for(const unit of state.units.filter(u=>u.order_item_id===item.id&&!u.collected_at)
          .sort((a,b)=>a.unit_number-b.unit_number)){
          if(ready<=0)break;
          units.push(unit.id);ready--;
        }
      }
      if(!units.length)return toast("目前沒有已備妥且尚未領取的商品；可改用直接交付");
      if(!confirm(`確定將 ${order.order_number} 已備妥的 ${units.length} 串送出？`))return;
      const key=operationKey("fulfill-all",orderId);
      const {error}=await supabase.rpc("collect_order_units",{p_order_id:orderId,p_unit_ids:units,
        p_source:"direct",p_idempotency_key:key});
      if(error)return toast(`送出失敗：${error.message}`);
      finishOperation("fulfill-all",orderId);
      toast("訂單已全部送出",()=>undoFulfillAll(key));
      await loadAll();render();
    }
    async function directDeliver(orderId){
      const order=state.orders.find(o=>o.id===orderId);
      if(!order||order.payment_status==="unpaid"||order.lifecycle_status!=="active")
        return toast("只有已付款且有效的訂單可以直接交付");
      const remaining=totalQuantity(order)-collectedCount(order);
      if(!remaining)return toast("此訂單商品已全部領取");
      if(!confirm(`確認直接交付 ${order.order_number} 尚未領取的 ${remaining} 串？此操作不會扣除糖鍋數量。`))return;
      const key=operationKey("direct-deliver",orderId);
      const {error}=await supabase.rpc("collect_order_fulfillment",{p_order_id:orderId,p_idempotency_key:key});
      if(error)return toast(`直接交付失敗：${error.message}`);
      finishOperation("direct-deliver",orderId);
      toast("直接交付完成，已記錄操作人員及時間",()=>undoFulfillAll(key));
      await loadAll();render();
    }
    async function undoFulfillAll(operationKey) {
      const {error}=await supabase.rpc("undo_fulfillment",{p_operation_key:operationKey,p_idempotency_key:crypto.randomUUID()});
      if(error)return toast(`全部送出復原失敗：${error.message}`);
      await loadAll();render();
    }

    function toggleKitchen(id,checked) {
      if(checked)state.selectedKitchen.add(id);else state.selectedKitchen.delete(id);
    }
    function clearKitchenSelection(){state.selectedKitchen.clear();render();}
    async function markPrepared(orderId) {
      if(!await requireOnline())return;
      const key=operationKey("prepare",orderId);
      const {error}=await supabase.rpc("mark_prepared",{p_order_id:orderId,p_idempotency_key:key});
      if(error)return toast(`備料失敗：${error.message}`);
      finishOperation("prepare",orderId);
      await loadAll();
      const version=state.orders.find(o=>o.id===orderId)?.version;
      toast("備料已完成",()=>undoPrepared(orderId,version));
      render();
    }
    async function undoPrepared(orderId,version){
      const {error}=await supabase.rpc("undo_prepared",{p_order_id:orderId,p_expected_version:version,p_idempotency_key:crypto.randomUUID()});
      if(error)return toast(`備料復原失敗：${error.message}`);
      await loadAll();render();
    }
    async function markProduced(orderId) {
      if(!await requireOnline())return;
      const key=operationKey("produce",orderId);
      const {data,error}=await supabase.rpc("mark_produced",{p_order_id:orderId,p_idempotency_key:key});
      if(error)return toast(`製作完成失敗：${error.message}`);
      finishOperation("produce",orderId);
      await loadAll();
      const version=state.orders.find(o=>o.id===orderId)?.version;
      const undo=Number(data?.produced||0)>0?()=>undoProduced(orderId,key,version):null;
      toast(Number(data?.capacity_shortfall||0)>0
        ?`製作已完成；超出糖鍋預估 ${data.capacity_shortfall} 串，僅供現場參考`
        :"製作已完成並記錄糖鍋使用量",undo);
      render();
    }
    async function undoProduced(orderId,operationKey,version){
      if(!confirm("確認撤銷最近一次製作？若糖鍋或領取紀錄已有後續操作，系統會拒絕復原。"))return;
      const {error}=await supabase.rpc("undo_production",{p_order_id:orderId,p_operation_key:operationKey,p_expected_version:version,p_idempotency_key:crypto.randomUUID()});
      if(error)return toast(`製作復原失敗：${error.message}`);
      await loadAll();render();
    }
    function modifyProduction(orderId){
      const order=state.orders.find(o=>o.id===orderId);
      if(!order||order.lifecycle_status!=="active")return toast("此訂單目前不可修改製作狀態");
      const items=order.order_items||[];
      if(!items.some(item=>Number(item.produced_quantity)>0))return toast("此訂單沒有可修改的製作紀錄");
      const body=`<p>已領取商品不可改回待製作。降低製作數量不會增加糖鍋剩餘量，新增製作數量則會記錄額外糖量。</p><div class="table-wrap"><table><thead><tr><th>商品</th><th>已備料</th><th>已領取</th><th>實際製作完成</th></tr></thead><tbody>${items.map(item=>`<tr><td>${esc(item.product_name_snapshot)}</td><td>${item.prepared_quantity}</td><td>${item.collected_quantity}</td><td><input class="production-qty field" data-item="${item.id}" type="number" min="${Math.max(0,Number(item.collected_quantity)-Number(item.ready_stock_quantity))}" max="${Math.max(Number(item.prepared_quantity),Number(item.produced_quantity))}" value="${item.produced_quantity}"></td></tr>`).join("")}</tbody></table></div>`;
      const dialog=modal(`修改製作數量｜${order.order_number}`,body,
        `<button class="btn" id="save-production">保存製作數量</button><button class="btn ghost" data-close-production>取消</button>`);
      pauseAutoHide(orderId,dialog,"kitchen");
      dialog.querySelector("[data-close-production]").onclick=()=>dialog.remove();
      dialog.querySelector("#save-production").onclick=async()=>{
        const quantities=[...dialog.querySelectorAll(".production-qty")].map(input=>({
          order_item_id:input.dataset.item,produced_quantity:Number(input.value)
        }));
        if(quantities.some(item=>!Number.isInteger(item.produced_quantity)||item.produced_quantity<0))
          return toast("製作數量必須是非負整數");
        const {data,error}=await supabase.rpc("set_order_produced_quantities",{
          p_order_id:orderId,p_quantities:quantities,p_expected_version:order.version,
          p_idempotency_key:crypto.randomUUID()
        });
        if(error)return toast(`修改製作數量失敗：${error.message}`);
        dialog.remove();
        await loadAll();
        toast(Number(data?.sugar_shortfall||0)>0
          ?`製作數量已更新；糖鍋預估不足 ${data.sugar_shortfall} 串，未阻擋現場操作`
          :"製作數量已更新，糖鍋剩餘量未因撤銷而回補");
        render();
      };
    }
    async function batchPrepared(){
      if(!state.selectedKitchen.size)return toast("請先勾選訂單");
      const ids=[...state.selectedKitchen].filter(id=>{
        const order=state.orders.find(o=>o.id===id);
        return order&&order.payment_status!=="unpaid"&&order.lifecycle_status==="active"&&order.preparation_status!=="completed";
      });
      if(!ids.length)return toast("所選訂單沒有可備料項目");
      const key=crypto.randomUUID();
      const {error}=await supabase.rpc("mark_orders_prepared",{p_order_ids:ids,p_idempotency_key:key});
      if(error)return toast(`批次備料失敗：${error.message}`);
      await loadAll();
      const versions=ids.map(id=>[id,state.orders.find(o=>o.id===id)?.version]);
      toast(`批次備料完成：${ids.length} 筆`,async()=>{
        for(const [id,version] of versions){
          const result=await supabase.rpc("undo_prepared",{p_order_id:id,p_expected_version:version,p_idempotency_key:crypto.randomUUID()});
          if(result.error)return toast(`備料復原失敗：${result.error.message}`);
        }
        await loadAll();render();
      });
      state.selectedKitchen.clear();render();
    }
    async function batchProduced(){
      if(!state.selectedKitchen.size)return toast("請先勾選訂單");
      const ids=[...state.selectedKitchen].filter(id=>{
        const order=state.orders.find(o=>o.id===id);
        return order&&order.payment_status!=="unpaid"&&order.lifecycle_status==="active"&&order.preparation_status==="completed"&&order.production_status!=="completed"&&remainingNeeded(order)>0;
      });
      if(!ids.length)return toast("請先完成備料，再選取可製作訂單");
      const key=crypto.randomUUID();
      const {data,error}=await supabase.rpc("mark_orders_produced",{p_order_ids:ids,p_idempotency_key:key});
      if(error)return toast(`批次製作失敗：${error.message}`);
      await loadAll();
      const versions=ids.map(id=>[id,state.orders.find(o=>o.id===id)?.version]);
      const undo=Number(data?.produced||0)>0?async()=>{
        for(const [id,version] of versions){
          const result=await supabase.rpc("undo_production",{p_order_id:id,p_operation_key:key,p_expected_version:version,p_idempotency_key:crypto.randomUUID()});
          if(result.error)return toast(`製作復原失敗：${result.error.message}`);
        }
        await loadAll();render();
      }:null;
      toast(Number(data?.capacity_shortfall||0)>0
        ?`批次製作完成 ${Number(data?.produced||0)} 串，超出糖鍋預估 ${data.capacity_shortfall} 串`
        :`批次製作完成：${Number(data?.produced||0)} 串`,undo);
      state.selectedKitchen.clear();render();
    }

    async function openBusiness(){
      const name=document.getElementById("new-session-name")?.value.trim();
      if(!name)return toast("請輸入營業場次名稱");
      const unsettled=state.orders.filter(o=>o.lifecycle_status==="active"
        &&(o.payment_status==="unpaid"||o.payment_status==="balance_due"
          ||o.fulfillment_status!=="fully_collected"||o.production_status!=="completed")).length;
      const promptText=unsettled
        ?`目前場次「${state.business?.session_name||"營業場次"}」仍有 ${unsettled} 筆未付款、未製作或未取餐訂單。建立新場次只會結束舊場次，不會取消或退款。確定繼續？`
        :`建立「${name}」新場次？訂單編號會重新從 A001 開始，舊場次資料保留。`;
      if(unsettled&&!isAdmin())return toast("目前仍有未完成訂單，只有管理員可以確認切換場次");
      if(!confirm(promptText))return;
      if(state.pendingSessionCreateName!==name){
        state.pendingSessionCreateName=name;
        state.pendingSessionCreate=crypto.randomUUID();
      }
      const {data,error}=await supabase.rpc("create_business_session",{
        p_session_name:name,p_confirm_unresolved:unsettled>0,p_store_id:state.store?.id,
        p_expected_session_id:state.business?.status==="open"?state.business.id:null,
        p_idempotency_key:state.pendingSessionCreate
      });
      if(error)return toast(`建立營業場次失敗：${error.message}`);
      state.pendingSessionCreate=null;state.pendingSessionCreateName="";
      await loadAll();toast(`已建立營業場次「${name}」`);
      location.hash="/dashboard";render();
    }
    async function ensureBatch(){
      if(state.business){
        const {error}=await supabase.rpc("ensure_sugar_batch",{p_session_id:state.business.id});
        if(error)return toast(`糖鍋建立失敗：${error.message}`);
        await loadAll();
      }
    }
    async function closeBusiness(){
      if(!state.business)return;
      const unsettled=state.orders.filter(o=>o.lifecycle_status==="active"&&(o.payment_status==="unpaid"||o.payment_status==="balance_due"||o.fulfillment_status!=="fully_collected"||o.production_status!=="completed")).length;
      if(unsettled&&!isAdmin())return toast("仍有未完成訂單，只有管理員可以確認結束營業");
      if(!confirm(`確認結束「${state.business.session_name||"營業場次"}」？${unsettled?`仍有 ${unsettled} 筆未付款或未完全送出的訂單。系統不會自動取消或退款。`:""}`))return;
      const {error}=await supabase.rpc("close_business_session",{p_session_id:state.business.id,p_confirm_unresolved:unsettled>0});
      if(error)return toast(`關閉失敗：${error.message}`);
      toast("營業已關閉，公開查詢已停用",()=>reopenBusiness());
      await loadAll();render();
    }
    async function reopenBusiness(){
      if(!state.business)return;
      const {error}=await supabase.rpc("reopen_business_session",{p_session_id:state.business.id});
      if(error)return toast(`重新開啟失敗：${error.message}`);
      toast("營業已重新開啟");
      await loadAll();render();
    }
    function businessModal(){
      const open=state.business?.status==="open";
      modal("營業場次管理",`${state.business?`<p>目前場次：<strong>${esc(state.business.session_name||"營業場次")}</strong>｜${state.business.business_date}｜${open?"營業中":"已結束"}</p>`:"<p>目前沒有營業場次。</p>"}
        <label>新場次名稱<input id="new-session-name" class="field" maxlength="80" placeholder="例如：聖誕市集上午場"></label>
        <p>新場次訂單編號從 A001 開始，舊場次資料將完整保留。</p>`,
        `<button class="btn" onclick="Sabai.openBusiness()">建立新營業場次</button>${open?'<button class="btn danger" onclick="Sabai.closeBusiness()">結束目前場次</button>':`<button class="btn ghost" onclick="Sabai.reopenBusiness()">重新開啟同一場次</button>`}<button class="btn ghost" onclick="location.hash='/sessions'">查看所有場次</button>`);
    }
    async function recalculate(){
      if(!state.business)return toast("目前沒有營業場次");
      const {data,error}=await supabase.rpc("get_staff_live_status",{
        p_session_id:state.business.id,p_extra_quantity:0
      });
      if(error)return toast(`重新計算失敗：${error.message}`);
      state.staffLiveStatus=data;
      const {data:batches,batchError}=await supabase.from("sugar_batches").select("*")
        .eq("business_session_id",state.business.id).order("batch_number",{ascending:false}).limit(1);
      if(batchError)return toast(`糖鍋狀態載入失敗：${batchError.message}`);
      state.batch=batches?.[0]||null;
      toast("糖鍋、等待時間及繁忙程度已重新計算");
      render();
    }

    let wakeLock=null;
    async function toggleWakeLock(){
      try{
        if(wakeLock){await wakeLock.release();wakeLock=null;toast("已取消防止螢幕休眠");return;}
        if(!("wakeLock" in navigator))return toast("此瀏覽器不支援 Screen Wake Lock");
        wakeLock=await navigator.wakeLock.request("screen");toast("已啟用防止螢幕休眠");
      }catch(e){toast(`無法啟用防休眠：${e.message}`);}
    }
    async function toggleFullscreen(){
      try{
        if(!document.fullscreenElement)await document.documentElement.requestFullscreen();
        else await document.exitFullscreen();
      }catch(e){toast(`全螢幕失敗：${e.message}`);}
    }
    function soundModal(){
      const enabled=localStorage.getItem("sabai-sound-enabled")!=="false";
      const volume=Number(localStorage.getItem("sabai-sound-volume")||70);
      const m=modal("提示音設定",`<div class="form-grid"><label><input id="sound-enabled" type="checkbox" ${enabled?"checked":""}> 開啟提示音</label><label>音量<input id="sound-volume" type="range" min="0" max="100" value="${volume}"></label></div>`,
        `<button class="btn" id="test-sound">測試提示音</button><button class="btn" id="save-sound">保存</button><button class="btn ghost" data-close-sound>取消</button>`);
      m.querySelector("[data-close-sound]").onclick=()=>m.remove();
      m.querySelector("#test-sound").onclick=()=>playBeep(Number(m.querySelector("#sound-volume").value)/100);
      m.querySelector("#save-sound").onclick=()=>{
        localStorage.setItem("sabai-sound-enabled",m.querySelector("#sound-enabled").checked?"true":"false");
        localStorage.setItem("sabai-sound-volume",m.querySelector("#sound-volume").value);m.remove();toast("提示音設定已保存");
      };
    }
    function playBeep(volume){
      if(localStorage.getItem("sabai-sound-enabled")==="false")return;
      const reportBlocked=()=>{
        if(localStorage.getItem("sabai-audio-blocked"))return;
        localStorage.setItem("sabai-audio-blocked","1");
        toast("瀏覽器未啟用提示音，請開啟「提示音設定」並按「測試提示音」。",null,
          {level:"warning",persistent:true,key:"audio-blocked"});
      };
      try{
        const AudioContextClass=window.AudioContext||window.webkitAudioContext;
        if(!AudioContextClass)return reportBlocked();
        const ctx=new AudioContextClass();
        const play=()=>{
          const osc=ctx.createOscillator(),gain=ctx.createGain();
          osc.frequency.value=880;gain.gain.value=volume*.15;
          osc.connect(gain);gain.connect(ctx.destination);osc.start();
          setTimeout(()=>{osc.stop();ctx.close();},180);
        };
        if(ctx.state==="suspended")ctx.resume().then(play).catch(()=>{ctx.close();reportBlocked();});
        else play();
      }catch{reportBlocked();}
    }

    async function sugarModal(){
      if(!state.business)return toast("請先開始營業，再管理糖鍋");
      const batch=state.batch;
      if(!batch){await ensureBatch();return sugarModal();}
      const remaining=await sugarCountdownText(batch);
      const body=`<div class="form-grid"><div class="metric"><strong>${Math.max(0,batch.remaining_capacity)}/${batch.capacity}</strong><span>預估剩餘／產量</span></div><p>實際使用 ${batch.used_capacity} 串｜狀態：${esc(batch.status)}｜${remaining}</p>
        <label>手動修正剩餘容量<input id="sugar-remaining" type="number" min="0" max="${batch.capacity}" value="${batch.remaining_capacity}"></label>
        <input id="sugar-reason" class="field" placeholder="修正原因">
        <label>提前製作現貨串數（選填）<input id="sugar-ready" type="number" min="0" value="0"></label></div>`;
      const m=modal("糖鍋重新計算",body,
        `<button class="btn recalculate" id="adjust-sugar" ${["cooking","not_started"].includes(batch.status)?"disabled":""}>重新計算並保存修正</button><button class="btn" id="start-sugar" ${["cooking","available","low"].includes(batch.status)?"disabled":""}>開始煮糖（預設15分鐘）</button><button class="btn secondary" id="confirm-sugar" ${batch.status!=="cooking"?"disabled":""}>提前完成煮糖</button><button class="btn danger" id="end-sugar" ${batch.status==="depleted"?"disabled":""}>結束本鍋</button>${batch.status==="cooking"?'<button class="btn ghost" id="cancel-cooking">取消本鍋煮糖</button>':""}<button class="btn ghost" data-close-sugar>關閉</button>`);
      m.querySelector("[data-close-sugar]").onclick=()=>m.remove();
      m.querySelector("#adjust-sugar").onclick=async()=>{
        const remaining=Number(m.querySelector("#sugar-remaining").value);
        const reason=m.querySelector("#sugar-reason").value.trim()||"手動修正";
        const ready=Number(m.querySelector("#sugar-ready").value||0);
        const key=operationKey("sugar-adjust",batch.id);
        const {error}=await supabase.rpc("adjust_sugar_capacity",{p_batch_id:batch.id,p_remaining:remaining,p_reason:reason,p_ready_stock_quantity:ready,p_idempotency_key:key});
        if(error)return toast(`修正失敗：${error.message}`);finishOperation("sugar-adjust",batch.id);m.remove();toast("糖鍋容量已修正並保存紀錄");await loadAll();render();
      };
      m.querySelector("#end-sugar").onclick=async()=>{
        if(!confirm("確認結束本鍋？這與提前完成煮糖不同，結束後可開始下一鍋。"))return;
        const {error}=await supabase.rpc("end_sugar_batch",{p_batch_id:batch.id,p_reason:"工作人員提前結束本鍋"});
        if(error)return toast(`結束糖鍋失敗：${error.message}`);
        m.remove();toast("本鍋已結束，糖量統計已重新計算");await loadAll();render();
      };
      m.querySelector("#start-sugar").onclick=async()=>{
        const {error}=await supabase.rpc("start_sugar_cooking",{p_session_id:state.business.id,p_idempotency_key:crypto.randomUUID()});
        if(error)return toast(`開始煮糖失敗：${error.message}`);m.remove();toast("煮糖計時已開始");await loadAll();render();
      };
      m.querySelector("#confirm-sugar").onclick=async()=>{
        const {error}=await supabase.rpc("confirm_sugar_ready",{p_batch_id:batch.id});
        if(error)return toast(`提前完成煮糖失敗：${error.message}`);m.remove();toast("煮糖已提前完成，糖鍋立即可使用");await loadAll();render();
      };
      m.querySelector("#cancel-cooking")?.addEventListener("click",async()=>{
        const reason=prompt("請輸入取消煮糖原因","煮糖失敗")||"煮糖失敗";
        const {error}=await supabase.rpc("cancel_sugar_cooking",{p_batch_id:batch.id,p_reason:reason});
        if(error)return toast(`取消煮糖失敗：${error.message}`);
        m.remove();toast("煮糖已作廢記錄，可重新開始");await loadAll();render();
      });
    }
    async function sugarCountdownText(batch){
      if(batch.status!=="cooking"||!batch.estimated_ready_at)return "";
      const ms=new Date(batch.estimated_ready_at)-new Date();
      if(ms<=0)return "煮糖時間已到，等待人工確認";
      return `剩餘 ${Math.ceil(ms/60000)} 分鐘`;
    }

    async function saveBrand(){
      if(!state.store)return toast("尚未載入品牌資料");
      const name=document.getElementById("store-name").value.trim();
      if(!name)return toast("攤商名稱不可為空");
      let logoUrl=state.store.logo_url;
      const file=document.getElementById("store-logo").files[0];
      if(file){
        if(file.size>3*1024*1024)return toast("Logo 檔案大小請限制在 3MB 以內");
        const ext=file.name.split(".").pop()?.toLowerCase()||"png";
        const path=`${state.store.id}/brand/logo-${Date.now()}.${ext}`;
        const {error:uploadError}=await supabase.storage.from("brand").upload(path,file,{upsert:true});
        if(uploadError)return toast(`Logo 上傳失敗：${uploadError.message}`);
        logoUrl=supabase.storage.from("brand").getPublicUrl(path).data.publicUrl;
      }
      const {error}=await supabase.from("stores").update({name,slogan:document.getElementById("store-slogan").value,logo_url:logoUrl}).eq("id",state.store.id);
      if(error)return toast(`品牌保存失敗：${error.message}`);
      toast("品牌資料已保存");await loadAll();render();
    }
    async function removeLogo(){
      if(!confirm("確定移除 Logo？"))return;
      const {error}=await supabase.from("stores").update({logo_url:null}).eq("id",state.store.id);
      if(error)return toast(`移除 Logo 失敗：${error.message}`);
      toast("Logo 已移除");await loadAll();render();
    }
    function productModal(id){
      const p=id?state.products.find(x=>x.id===id):null;
      const m=modal(p?"編輯商品":"新增商品",`<div class="form-grid">
        <input id="product-name" value="${esc(p?.name||"")}" placeholder="商品名稱">
        <input id="product-price" type="number" min="0" value="${p?.price||50}" placeholder="單價">
        <input id="product-order" type="number" min="0" value="${p?.display_order??state.products.length+1}" placeholder="顯示順序">
        <input id="product-icon" value="${esc(p?.fallback_icon||"🍡")}" placeholder="水果圖示">
        <input id="product-photo" type="file" accept="image/png,image/jpeg,image/webp">
        ${p?.image_url?'<label><input id="product-remove-photo" type="checkbox"> 移除目前商品照片</label>':""}
        <label><input id="product-active" type="checkbox" ${p?.is_active!==false?"checked":""}> 上架</label>
        <label><input id="product-soldout" type="checkbox" ${p?.is_sold_out?"checked":""}> 手動售完</label>
      </div>`,`<button class="btn" id="save-product">保存商品</button><button class="btn ghost" data-close-product>取消</button>`);
      m.querySelector("[data-close-product]").onclick=()=>m.remove();
      m.querySelector("#save-product").onclick=async()=>{
        const name=m.querySelector("#product-name").value.trim();
        const price=Number(m.querySelector("#product-price").value);
        if(!name||!Number.isInteger(price)||price<0)return toast("請輸入有效商品名稱及整數價格");
        let imageUrl=m.querySelector("#product-remove-photo")?.checked?null:(p?.image_url||null);
        const file=m.querySelector("#product-photo").files[0];
        if(file){
          if(file.size>3*1024*1024)return toast("商品照片請限制在 3MB 以內");
          const ext=file.name.split(".").pop()?.toLowerCase()||"jpg";
          const path=`${state.store.id}/products/${crypto.randomUUID()}.${ext}`;
          const {error}=await supabase.storage.from("products").upload(path,file,{upsert:false});
          if(error)return toast(`照片上傳失敗：${error.message}`);
          imageUrl=supabase.storage.from("products").getPublicUrl(path).data.publicUrl;
        }
        const payload={name,price,image_url:imageUrl,fallback_icon:m.querySelector("#product-icon").value||"🍡",
          is_active:m.querySelector("#product-active").checked,is_sold_out:m.querySelector("#product-soldout").checked,
          display_order:Number(m.querySelector("#product-order").value),store_id:state.store.id};
        if(!Number.isInteger(payload.display_order)||payload.display_order<0)return toast("顯示順序必須是非負整數");
        const result=p?await supabase.from("products").update(payload).eq("id",p.id):await supabase.from("products").insert(payload);
        if(result.error)return toast(`商品保存失敗：${result.error.message}`);
        if(p?.image_url&&!imageUrl){
          const marker=`/storage/v1/object/public/products/`;
          const objectPath=p.image_url.split(marker)[1];
          if(objectPath){
            const {error:deleteError}=await supabase.storage.from("products").remove([decodeURIComponent(objectPath)]);
            if(deleteError)toast(`商品資料已保存，但舊照片未能刪除：${deleteError.message}`);
          }
        }
        m.remove();toast("商品已保存");await loadAll();render();
      };
    }
    function discountModal(id){
      const r=id?state.rules.find(x=>x.id===id):null;
      const m=modal(r?"編輯優惠":"新增優惠",`<div class="form-grid"><input id="discount-qty" type="number" min="1" value="${r?.required_quantity||2}" placeholder="所需串數"><input id="discount-amount" type="number" min="0" value="${r?.discount_amount||5}" placeholder="折扣金額"><label><input id="discount-active" type="checkbox" ${r?.is_active!==false?"checked":""}> 啟用</label></div>`,
        `<button class="btn" id="save-discount">保存優惠</button>${r?'<button class="btn danger" id="delete-discount">移除</button>':""}<button class="btn ghost" data-close-discount>取消</button>`);
      m.querySelector("[data-close-discount]").onclick=()=>m.remove();
      m.querySelector("#save-discount").onclick=async()=>{
        const payload={store_id:state.store.id,required_quantity:Number(m.querySelector("#discount-qty").value),discount_amount:Number(m.querySelector("#discount-amount").value),is_active:m.querySelector("#discount-active").checked};
        if(!Number.isInteger(payload.required_quantity)||payload.required_quantity<=0||
           !Number.isInteger(payload.discount_amount)||payload.discount_amount<0)return toast("優惠參數無效");
        const result=r?await supabase.from("discount_rules").update(payload).eq("id",r.id):await supabase.from("discount_rules").insert(payload);
        if(result.error)return toast(`優惠保存失敗：${result.error.message}`);m.remove();toast("優惠已保存");await loadAll();render();
      };
      if(r)m.querySelector("#delete-discount").onclick=async()=>{if(!confirm("確定移除優惠規則？"))return;const {error}=await supabase.from("discount_rules").delete().eq("id",r.id);if(error)return toast(`移除優惠失敗：${error.message}`);m.remove();await loadAll();render();};
    }
    async function saveSettings(){
      const s=state.settings;
      const payload={
        sugar_capacity:Number(document.getElementById("set-capacity").value),
        sugar_cooking_minutes:Number(document.getElementById("set-cooking").value),
        production_minutes:Number(document.getElementById("set-production").value),
        sugar_low_threshold:Number(document.getElementById("set-low").value),
        wait_yellow_threshold:Number(document.getElementById("set-yellow").value),
        wait_red_threshold:Number(document.getElementById("set-red").value),
        wait_time_override:document.getElementById("set-wait-override").value===""?null:Number(document.getElementById("set-wait-override").value)
      };
      if(Object.entries(payload).some(([key,value])=>key!=="wait_time_override"&&(!Number.isInteger(value)||value<0))||
         payload.sugar_capacity<1||payload.sugar_cooking_minutes<1||
         (payload.wait_time_override!==null&&(!Number.isInteger(payload.wait_time_override)||payload.wait_time_override<0)))return toast("設定數值無效");
      const {error}=await supabase.from("settings").update(payload).eq("store_id",state.store.id);
      if(error)return toast(`設定保存失敗：${error.message}`);toast("系統設定已保存");await loadAll();render();
    }

    function expenseModal(){
      const m=modal("新增成本",`<div class="form-grid"><select id="expense-category" class="field">${["水果及蜜餞","砂糖","竹籤及包裝","攤位租金","其他支出"].map(x=>`<option>${x}</option>`).join("")}</select><input id="expense-name" placeholder="成本項目名稱"><input id="expense-amount" type="number" min="0" placeholder="金額"><input id="expense-note" placeholder="備註"></div>`,
        `<button class="btn" id="save-expense">保存成本</button><button class="btn ghost" data-close-expense>取消</button>`);
      m.querySelector("[data-close-expense]").onclick=()=>m.remove();
      m.querySelector("#save-expense").onclick=async()=>{
        const payload={business_session_id:state.business.id,category:m.querySelector("#expense-category").value,name:m.querySelector("#expense-name").value.trim(),amount:Number(m.querySelector("#expense-amount").value||0),note:m.querySelector("#expense-note").value};
        if(!payload.name||!Number.isInteger(payload.amount)||payload.amount<0)return toast("請輸入有效成本金額");
        const {error}=await supabase.from("expense_items").insert(payload);
        if(error)return toast(`成本保存失敗：${error.message}`);m.remove();toast("成本已保存");await loadAll();render();
      };
    }
    async function deleteExpense(id){
      if(!confirm("確定刪除這筆成本項目？"))return;
      const {error}=await supabase.from("expense_items").delete().eq("id",id);
      if(error)return toast(`刪除成本失敗：${error.message}`);
      await loadAll();render();
    }
    async function saveExpenseDraft(){
      const {error}=await supabase.from("settlements").upsert({business_session_id:state.business.id,status:"draft",updated_at:new Date().toISOString()},{onConflict:"business_session_id"});
      if(error)return toast(`保存結算草稿失敗：${error.message}`);
      toast("成本草稿已保存");await loadAll();render();
    }
    async function confirmSettlement(){
      if(!state.expenses.length)return toast("尚未填寫成本，無法確認結算");
      if(!confirm("確認完成結算？"))return;
      const {error}=await supabase.from("settlements").upsert({business_session_id:state.business.id,status:"settled",confirmed_at:new Date().toISOString(),updated_at:new Date().toISOString()},{onConflict:"business_session_id"});
      if(error)return toast(`結算失敗：${error.message}`);
      toast("結算已完成");await loadAll();render();
    }
    async function historyModal(){
      const {data,error}=await supabase.from("business_sessions").select("*").order("business_date",{ascending:false});
      if(error)return toast(`歷史資料讀取失敗：${error.message}`);
      const options=(data||[]).map(s=>`<option value="${s.id}">${s.business_date}｜${s.status==="open"?"營業中":"已關閉"}</option>`).join("");
      const m=modal("歷史營業日",`<select id="history-session" class="field">${options}</select>`,`<button class="btn" id="load-history">查看歷史</button><button class="btn ghost" data-close-history>取消</button>`);
      m.querySelector("[data-close-history]").onclick=()=>m.remove();
      m.querySelector("#load-history").onclick=async()=>{
        const id=m.querySelector("#history-session").value;
        const [orders,expenses,transactions]=await Promise.all([supabase.from("orders").select("*,order_items(*)").eq("business_session_id",id),supabase.from("expense_items").select("*").eq("business_session_id",id),supabase.from("payment_transactions").select("*").eq("business_session_id",id)]);
        const error=[orders,expenses,transactions].find(result=>result.error)?.error;
        if(error)return toast(`歷史報表載入失敗：${error.message}`);
        const revenue=(transactions.data||[]).reduce((sum,t)=>sum+(t.transaction_type==="refund"?-Number(t.amount):Number(t.amount)),0);
        const cost=(expenses.data||[]).reduce((s,e)=>s+e.amount,0);
        m.querySelector(".modal").innerHTML=`<div class="order-card-header"><h2>歷史報表</h2><button class="btn ghost" id="close-history">關閉</button></div><div class="grid-info"><div class="metric"><span>營業額</span><strong>${money(revenue)}</strong></div><div class="metric"><span>成本</span><strong>${money(cost)}</strong></div><div class="metric"><span>淨利</span><strong>${money(revenue-cost)}</strong></div><div class="metric"><span>訂單數</span><strong>${(orders.data||[]).length}</strong></div></div>`;
        m.querySelector("#close-history").onclick=()=>m.remove();
      };
    }

    function searchTrack(){
      const input=document.getElementById("track-search");
      let value=(input?.value||"").trim().toUpperCase();
      if(/^\d+$/.test(value))value=`A${value.padStart(3,"0")}`;
      if(!/^A\d{3,}$/.test(value)){toast("請輸入 A001 或 1");return;}
      const order=(state.publicTracking?.orders||[]).find(o=>o.order_number===value);
      if(!order)return toast("找不到此訂單或尚未付款");
      showPublicOrder(value);
    }
    function showPublicOrder(number){
      const o=(state.publicTracking?.orders||[]).find(x=>x.order_number===number);
      if(!o)return;
      const status=o.lifecycle_status==="cancelled"||o.lifecycle_status==="voided"?"已取消或作廢":
        o.fulfillment_status==="fully_collected"?"商品已領取，感謝您的購買！":
        o.production_status==="completed"?"您的糖葫蘆已製作完成，歡迎回到攤位領取！":"等待製作";
      modal(`訂單 ${o.order_number}`,`<div class="metric"><strong>${esc(status)}</strong><div class="progress"><span style="width:${o.total_quantity?o.collected_quantity/o.total_quantity*100:0}%"></span></div><p>已領取 ${o.collected_quantity}/${o.total_quantity} 串</p>${o.production_status==="completed"?"":`<p>預估等待 ${Number(o.estimated_wait||0)} 分鐘</p>`}</div>`,
        `<button class="btn ghost" onclick="location.hash='/track'">返回訂單進度首頁</button>`);
    }

    function reportRows(){
      return state.orders.map(o=>({
        訂單編號:o.order_number,成立時間:o.created_at,原價:o.subtotal,折扣:o.discount_amount,應收:o.total_amount,
        付款狀態:o.payment_status,製作狀態:o.production_status,領取狀態:o.fulfillment_status,生命週期:o.lifecycle_status,
        備註:o.note||""
      }));
    }
    function exportCsv(){
      const rows=reportRows();
      if(!rows.length)return toast("目前沒有報表資料");
      const headers=Object.keys(rows[0]);
      const csv="\ufeff"+[headers.join(","),...rows.map(r=>headers.map(h=>`"${String(r[h]??"").replace(/"/g,'""')}"`).join(","))].join("\r\n");
      downloadBlob(csv,`sabai-${state.business?.business_date||"report"}.csv`,"text/csv;charset=utf-8");
    }
    function downloadBlob(content,filename,type){
      const blob=content instanceof Blob?content:new Blob([content],{type});
      const url=URL.createObjectURL(blob);const a=document.createElement("a");a.href=url;a.download=filename;a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);
    }
    function exportExcel(){
      if(!window.XLSX)return toast("Excel 匯出套件尚未載入");
      const wb=XLSX.utils.book_new();
      XLSX.utils.book_append_sheet(wb,XLSX.utils.json_to_sheet([{
        營業額:paidRevenue(),訂單數:state.orders.length,商品原價:state.orders.reduce((s,o)=>s+o.subtotal,0),優惠折扣:state.orders.reduce((s,o)=>s+o.discount_amount,0),
        總成本:state.expenses.reduce((s,e)=>s+e.amount,0)
      }]),"營業總覽");
      XLSX.utils.book_append_sheet(wb,XLSX.utils.json_to_sheet(reportRows()),"訂單明細");
      const costs=state.expenses.map(e=>({分類:e.category,項目:e.name,金額:e.amount,備註:e.note||""}));
      XLSX.utils.book_append_sheet(wb,XLSX.utils.json_to_sheet(costs),"成本及利潤");
      XLSX.writeFile(wb,`sabai-${state.business?.business_date||"report"}.xlsx`);
    }
    function exportPdf(){
      const w=window.open("","_blank");
      if(!w)return toast("瀏覽器阻擋 PDF 列印視窗");
      const rows=reportRows();
      w.document.write(`<!doctype html><html lang="zh-Hant"><head><meta charset="utf-8"><title>${esc(brandName())}營業報表</title><style>body{font-family:"Microsoft JhengHei",sans-serif;padding:24px}table{border-collapse:collapse;width:100%}th,td{border:1px solid #999;padding:6px;font-size:12px}@media print{button{display:none}}</style></head><body><h1>${esc(brandName())}</h1><p>營業日期：${esc(state.business?.business_date||"")}</p><p>營業額：${money(paidRevenue())}｜訂單數：${state.orders.length}</p><table><thead><tr><th>訂單編號</th><th>成立時間</th><th>原價</th><th>折扣</th><th>應收</th><th>付款</th><th>製作</th><th>領取</th></tr></thead><tbody>${rows.map(r=>`<tr><td>${esc(r.訂單編號)}</td><td>${esc(r.成立時間)}</td><td>${r.原價}</td><td>${r.折扣}</td><td>${r.應收}</td><td>${esc(r.付款狀態)}</td><td>${esc(r.製作狀態)}</td><td>${esc(r.領取狀態)}</td></tr>`).join("")}</tbody></table><button onclick="print()">列印或儲存為 PDF</button></body></html>`);
      w.document.close();
    }

    function generateQr(){
      const target=document.getElementById("qr-canvas");
      const url=cfg.publicSiteUrl;
      if(!url||url.includes("YOUR_DEPLOYED"))return toast("請先在 config.js 設定正式顧客網址");
      if(!target||!window.QRCode)return toast("QR Code 套件尚未載入");
      target.innerHTML="";
      QRCode.toCanvas(url,{width:180},(err,canvas)=>{
        if(err)return toast(`QR Code 產生失敗：${err.message}`);
        target.appendChild(canvas);
      });
    }
    async function downloadQrPdf(){
      const url=cfg.publicSiteUrl;
      if(!url||url.includes("YOUR_DEPLOYED"))return toast("請先在 config.js 設定正式顧客網址");
      if(!window.QRCode)return toast("QR Code 套件尚未載入");
      const w=window.open("","_blank");
      if(!w)return toast("瀏覽器阻擋列印視窗");
      let qrImage;
      try{qrImage=await QRCode.toDataURL(url,{width:480,margin:2});}
      catch(error){w.close();return toast(`QR Code 產生失敗：${error.message}`);}
      const size=document.getElementById("qr-size")?.value||"A4";
      w.document.write(`<!doctype html><html lang="zh-Hant"><head><meta charset="utf-8"><title>${esc(brandName())} QR 立牌</title><style>@page{size:${size}}body{font-family:"Microsoft JhengHei";text-align:center;padding:30mm}h1{font-size:34px}.notice{margin-top:20px}img{width:220px;height:220px}@media print{button{display:none}}</style></head><body><h1>${esc(brandName())}</h1><img src="${qrImage}" alt="顧客訂單查詢 QR Code"><h2>掃描 QR Code 查看訂單進度</h2><p>請記住您的訂單編號</p><p class="notice">凡於晚上6:30前完成點餐，請於晚上7:30前領取商品，逾時未領取之訂單將作廢處理。</p><button onclick="print()">列印或儲存為 PDF</button></body></html>`);
      w.document.close();
    }

    window.Sabai = {
      toggleDelivered:()=>{state.showDelivered=!state.showDelivered;render();},
      toggleKitchenCompleted:()=>{state.showKitchenCompleted=!state.showKitchenCompleted;render();},
      setOrderFilter:value=>{state.filter=value;render();},
      setOrderSearch:value=>{state.search=value;renderPreservingFocus();},
      changeCart,clearCart,createOrder,pay,adjustPayment,cancelOrder,voidOrder,editOrder,fulfillmentModal,useReadyStock,collectItem,fulfillAll,
      toggleKitchen,clearKitchenSelection,markPrepared,markProduced,batchPrepared,batchProduced,
      openBusiness,closeBusiness,reopenBusiness,businessModal,toggleWakeLock,toggleFullscreen,soundModal,sugarModal,logout,recalculate,
      saveBrand,removeLogo,productModal,discountModal,saveSettings,expenseModal,deleteExpense,saveExpenseDraft,confirmSettlement,
      historyModal,viewSession,exportSessionReport,exportSessionBackup,deleteSession,downloadAllBusinessBackup,
      resetBusinessHistory,editCollection,directDeliver,modifyProduction,
      searchTrack,showPublicOrder,exportCsv,exportExcel,exportPdf,generateQr,downloadQrPdf
    };

    const draft=JSON.parse(localStorage.getItem("sabai-cart-draft")||"null");
    if(draft){state.cart=draft.cart||{};state.note=draft.note||"";}
    init();
})();
