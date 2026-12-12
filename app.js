(() => {
  "strict";

  const cfg = window.SABAI_CONFIG || {};
  const app = document.getElementById("app");
  const toastRegion = document.getElementById("toast-region");
  let supabase = null;
  let session = null;
  let state = {
    store:null, business:null, settings:null, products:[], rules:[], orders:[],
    items:[], batch:null, expenses:[], settlement:null, cart:{}, note:"",
    filter:"全部", search:"", selectedKitchen:new Set(), route:"dashboard",
    connection:"online", deviceId:localStorage.getItem("sabai-device-id") || crypto.randomUUID()
  };
  localStorage.setItem("sabai-device-id", state.deviceId);

  const hashRoute = () => (location.hash.replace(/^#/, "") || "/dashboard").replace(/\/$/, "");
  const money = n => `NT$${Number(n || 0).toLocaleString("zh-TW")}`;
  const esc = value => String(value ?? "").replace(/[&<>"']/g, c => ({
    "&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#039;"
  })[c]);
  const routeLabel = route => ({
    "/dashboard":"主選單","/pos":"前台 POS","/kitchen":"後台製作",
    "/reports":"營業報表","/settings":"系統設定","/qr":"QR 立牌","/track":"顧客查詢"
  }[route] || "撒麥 Sabai");

  function toast(message, undo) {
    const el = document.createElement("div");
    el.className = "toast";
    el.innerHTML = `<span>${esc(message)}</span>`;
    if (undo) {
      const btn = document.createElement("button");
      btn.className = "btn secondary";
      btn.textContent = "復原";
      btn.onclick = async () => { await undo(); el.remove(); };
      el.appendChild(btn);
    }
    toastRegion.appendChild(el);
    setTimeout(() => el.remove(), undo ? 9000 : 4500);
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
      if (hashRoute() !== "/track") render();
    });
    window.addEventListener("hashchange", render);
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
    if (!session) return;
    const [store, sessions, settings, products, rules] = await Promise.all([
      supabase.from("stores").select("*").limit(1).maybeSingle(),
      supabase.from("business_sessions").select("*").order("opened_at",{ascending:false}).limit(20),
      supabase.from("settings").select("*").limit(1).maybeSingle(),
      supabase.from("products").select("*").order("display_order"),
      supabase.from("discount_rules").select("*").order("required_quantity")
    ]);
    state.store = store.data;
    state.settings = settings.data;
    state.products = products.data || [];
    state.rules = rules.data || [];
    state.business = (sessions.data || []).find(s => s.status === "open") || (sessions.data || [])[0] || null;
    if (state.business) await loadBusinessData();
  }

  async function loadBusinessData() {
    const [orders, batches, expenses, settlement, transactions] = await Promise.all([
      supabase.from("orders").select("*,order_items(*)").eq("business_session_id",state.business.id).order("created_at",{ascending:true}),
      supabase.from("sugar_batches").select("*").eq("business_session_id",state.business.id).order("batch_number",{ascending:false}),
      supabase.from("expense_items").select("*").eq("business_session_id",state.business.id),
      supabase.from("settlements").select("*").eq("business_session_id",state.business.id).maybeSingle(),
      supabase.from("payment_transactions").select("*").eq("business_session_id",state.business.id)
    ]);
    state.orders = orders.data || [];
    state.items = (orders.data || []).flatMap(o => o.order_items || []);
    state.batch = (batches.data || [])[0] || null;
    state.expenses = expenses.data || [];
    state.settlement = settlement.data;
    state.transactions = transactions.data || [];
  }

  async function loadPublicTracking() {
    if (!supabase) return;
    const { data, error } = await supabase.rpc("get_public_tracking");
    state.publicTracking = error ? {open:false,orders:[],error:error.message} : data;
  }

  function setupRealtime() {
    if (!supabase) return;
    const channel = supabase.channel("sabai-live");
    ["orders","order_items","payment_transactions","sugar_batches","sugar_usage_logs","fulfillment_logs","business_sessions","products"].forEach(table => {
      channel.on("postgres_changes",{event:"*",schema:"public",table},async () => {
        await loadAll();
        render();
      });
    });
    channel.subscribe(status => {
      if (status === "SUBSCRIBED") state.connection="online";
    });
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
      <div class="top-actions">
        <button class="btn ghost" onclick="location.hash='/dashboard'">主選單</button>
        <button class="btn ghost" onclick="Sabai.toggleFullscreen()">全螢幕</button>
        <button class="btn ghost" onclick="Sabai.toggleWakeLock()">防休眠</button>
        <button class="btn ghost" onclick="Sabai.soundModal()">提示音</button>
        <button class="btn ghost" onclick="Sabai.sugarModal()">糖鍋重新計算</button>
        <button class="btn ghost" onclick="Sabai.businessModal()">營業</button>
        <button class="btn ghost" onclick="location.hash='/settings'">設定</button>
      </div>` : ""}</header>`;
  }

  function render() {
    if (!supabase) return;
    const route = hashRoute();
    if (route !== "/track" && !session) {
      renderLogin();
      return;
    }
    if (route === "/track") {
      renderTrack();
      return;
    }
    let body = "";
    if (route === "/pos") body = renderPos();
    else if (route === "/kitchen") body = renderKitchen();
    else if (route === "/reports") body = renderReports();
    else if (route === "/settings") body = renderSettings();
    else if (route === "/qr") body = renderQr();
    else body = renderDashboard();
    app.innerHTML = `<div class="app-shell">${state.connection==="offline" ? '<div class="offline-banner">連線中斷：資料尚未送出，請勿在無網路時確認付款或領取。</div>' : ""}${topbar(route)}${body}</div>`;
  }

  function renderLogin() {
    app.innerHTML = `<div class="login-wrap"><div class="login-card">${logoHtml()}<h1>${esc(brandName())}</h1><p>工作人員登入</p><div class="form-grid">
      <input id="login-email" type="email" autocomplete="username" placeholder="Email">
      <input id="login-password" type="password" autocomplete="current-password" placeholder="密碼">
      <button class="btn" id="login-button">登入</button>
      <small>前台與後台共用帳號，所有裝置可同時登入。</small>
    </div></div></div>`;
    document.getElementById("login-button").onclick = async () => {
      const email = document.getElementById("login-email").value.trim();
      const password = document.getElementById("login-password").value;
      const { error } = await supabase.auth.signInWithPassword({email,password});
      if (error) toast(`登入失敗：${error.message}`);
      else { await loadAll(); location.hash="/dashboard"; }
    };
  }

  function renderDashboard() {
    if (!state.business) {
      return `<main class="container"><div class="card"><h1>尚未開始營業日</h1><p>請先建立今日營業紀錄。</p><button class="btn" onclick="Sabai.openBusiness()">開始營業</button></div></main>`;
    }
    return `<main class="container"><h1>營業主選單</h1><div class="grid-info">
      ${metric("營業狀態",state.business.status==="open"?"營業中":"已關閉")}
      ${metric("今日訂單",state.orders.length)}
      ${metric("糖鍋剩餘",state.batch?.remaining_capacity ?? "-")}
      ${metric("公開查詢",state.business.public_tracking_enabled?"開放":"關閉")}
    </div><div class="kitchen-layout" style="margin-top:14px">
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

  function paidRevenue() {
    return (state.transactions||[]).reduce((sum,t)=>{
      return sum+(t.transaction_type==="refund"?-Number(t.amount||0):Number(t.amount||0));
    },0);
  }
  function remainingNeeded(o) {
    return (o.order_items || []).reduce((sum,i) => sum+Math.max(0,i.quantity-i.produced_quantity-i.ready_stock_quantity-i.voided_quantity),0);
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
    const cartItems = state.products.map(p=>({p,qty:Number(state.cart[p.id]||0)})).filter(x=>x.qty>0);
    const subtotal = cartItems.reduce((s,x)=>s+x.p.price*x.qty,0);
    const qty = cartItems.reduce((s,x)=>s+x.qty,0);
    const discount = calculateClientDiscount(qty);
    const total = Math.max(0,subtotal-discount);
    const unpaid = state.orders.filter(o=>o.payment_status==="unpaid"&&o.lifecycle_status==="active").length;
    const unfinished = state.orders.filter(o=>o.fulfillment_status!=="fully_collected"&&o.lifecycle_status==="active").length;
    const cards = state.products.map(p => {
      const n=Number(state.cart[p.id]||0);
      return `<article class="product-card ${p.is_sold_out?"sold-out":""}">
        <div class="product-photo">${p.image_url?`<img src="${esc(p.image_url)}" alt="${esc(p.name)}">`:esc(p.fallback_icon||"🍡")}</div>
        <h3>${esc(p.name)}</h3><strong>${money(p.price)}</strong>
        ${p.is_sold_out?'<div class="tag">售完</div>':`<div class="qty-control"><button onclick="Sabai.changeCart('${p.id}',-1)" ${n<=0?"disabled":""}>−</button><strong>${n}</strong><button onclick="Sabai.changeCart('${p.id}',1)">＋</button></div>`}
      </article>`;
    }).join("");
    const orders = filteredOrders().map(o=>posOrderCard(o)).join("");
    return `<main class="container"><section class="grid-info">
      ${metric("今日實收",money(paidRevenue()))}${metric("今日訂單",state.orders.length)}
      ${metric("尚未送出",unfinished)}${metric("糖鍋剩餘",state.batch?`${state.batch.remaining_capacity}/${state.batch.capacity}`:"-")}
    </section><section class="pos-layout" style="margin-top:14px"><div><h2>商品點餐</h2><div class="product-grid">${cards}</div></div>
      <aside class="card cart"><h2>購物車</h2><div>${cartItems.map(x=>`<div class="cart-row"><span>${esc(x.p.name)} × ${x.qty}</span><strong>${money(x.p.price*x.qty)}</strong></div>`).join("")||'<p>尚未選購商品</p>'}</div>
      <div class="order-summary"><span>總串數</span><strong>${qty}</strong></div><div class="order-summary"><span>原價</span><strong>${money(subtotal)}</strong></div><div class="order-summary"><span>優惠</span><strong>−${money(discount)}</strong></div><div class="order-summary"><span>應收</span><strong>${money(total)}</strong></div>
      <textarea id="pos-note" class="field" placeholder="訂單備註">${esc(state.note)}</textarea>
      <div class="top-actions" style="margin-top:8px"><button class="btn" onclick="Sabai.createOrder(false)">成立訂單（未付款）</button><button class="btn" onclick="Sabai.createOrder(true)">確認收款並送出</button><button class="btn ghost" onclick="Sabai.clearCart()">清空</button></div></aside></section>
      <section><h2>今日訂單清單</h2><div class="toolbar"><select onchange="state.filter=this.value;render()" class="field" style="width:auto">${["全部","未付款","待製作","製作完成","部分領取","完全送出","已取消","已作廢"].map(v=>`<option ${state.filter===v?"selected":""}>${v}</option>`).join("")}</select><input class="field" style="width:min(240px,100%)" placeholder="搜尋訂單編號" value="${esc(state.search)}" oninput="state.search=this.value;render()"></div><div class="order-list">${orders||'<div class="card">沒有符合的訂單</div>'}</div></section></main>`;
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
    let list=[...state.orders].sort((a,b)=>a.order_number.localeCompare(b.order_number));
    if (state.search) list=list.filter(o=>o.order_number.toLowerCase().includes(state.search.toLowerCase().replace(/^a?0*/,"A") ));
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
    return `<article class="card order-card ${orderCardClass(o)}"><div class="order-card-header"><div><div class="order-number">${esc(o.order_number)}</div><small>${new Date(o.created_at).toLocaleTimeString("zh-TW",{hour:"2-digit",minute:"2-digit"})}</small></div><div class="tag">${esc(status)}</div></div>
      <p>${items}</p><div class="grid-info" style="grid-template-columns:repeat(4,minmax(0,1fr))">
        ${metric("原價",money(o.subtotal))}${metric("折扣",money(o.discount_amount))}${metric("應收",money(o.total_amount))}${metric("領取",`${collectedCount(o)}/${totalQuantity(o)}`)}
      </div><div class="top-actions" style="margin-top:8px">
        ${o.payment_status==="unpaid"&&o.lifecycle_status==="active"?`<button class="btn" onclick="Sabai.pay('${o.id}')">確認收款</button>`:""}
        <button class="btn ghost" onclick="Sabai.editOrder('${o.id}')">修改訂單</button>
        <button class="btn ghost" onclick="Sabai.cancelOrder('${o.id}')">取消訂單</button>
        ${o.lifecycle_status==="active"&&o.payment_status!=="unpaid"?`<button class="btn ghost" onclick="Sabai.fulfillmentModal('${o.id}')">部分領取</button><button class="btn" onclick="Sabai.fulfillAll('${o.id}')">全部送出</button>`:""}
      </div></article>`;
  }

  function renderKitchen() {
    if (!state.business) return renderDashboard();
    const paid = state.orders.filter(o=>o.payment_status!=="unpaid"&&o.lifecycle_status==="active");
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
    const cards=[...state.orders].sort((a,b)=>a.order_number.localeCompare(b.order_number)).map(o=>{
      const cls=o.lifecycle_status==="active"?(
        o.payment_status==="unpaid"?"unpaid":
        o.production_status==="completed"?"completed":
        o.preparation_status==="completed"?"prepared":"waiting"
      ): "waiting";
      const items=(o.order_items||[]).map(i=>{
        const need=Math.max(0,i.quantity-i.produced_quantity-i.ready_stock_quantity-i.voided_quantity);
        return `<div class="cart-row"><span>${esc(i.product_name_snapshot)}（原 ${i.quantity}）</span><span>現貨 ${i.ready_stock_quantity}｜需製作 ${need}</span></div>`;
      }).join("");
      return `<article class="card kitchen-card ${cls}"><label><input type="checkbox" onchange="Sabai.toggleKitchen('${o.id}',this.checked)" ${state.selectedKitchen.has(o.id)? "checked":""}> <strong>${esc(o.order_number)}</strong></label>
        <div class="tag">${o.payment_status==="unpaid"?"未付款":o.lifecycle_status==="cancelled"?"已取消":"已付款"}</div>
        ${o.updated_at&&o.version>1?'<div class="tag">訂單可能已修改</div>':""}
        ${items}<div class="top-actions" style="margin-top:8px"><button class="btn" onclick="Sabai.markPrepared('${o.id}')" ${o.payment_status==="unpaid"||o.lifecycle_status!=="active"||o.preparation_status==="completed"?"disabled":""}>備料完成</button><button class="btn" onclick="Sabai.markProduced('${o.id}')" ${o.payment_status==="unpaid"||o.lifecycle_status!=="active"||o.production_status==="completed"?"disabled":""}>製作完成</button></div></article>`;
    }).join("");
    return `<main class="container"><h1>後台備料及製作</h1><section class="grid-info">
      ${metric("優先備料",waitingPrep[0]?.order_number||"—")}
      ${metric("優先製作",waitingProd[0]?.order_number||"—")}
      ${metric("待製作串數",waitingProd.reduce((s,o)=>s+pendingQuantity(o),0))}
      ${metric("已完成串數",completed.reduce((s,o)=>s+o.order_items.reduce((q,i)=>q+i.produced_quantity,0),0))}
      ${metric("糖鍋剩餘",state.batch?.remaining_capacity ?? "-")}
      ${metric("煮糖計時",state.batch?.status==="cooking"?"進行中":state.batch?.status||"尚未開始")}
    </section><section class="card" style="margin:14px 0"><h2>商品數量總表</h2><div class="table-wrap"><table><thead><tr><th>商品</th><th>待備料</th><th>待製作</th><th>已完成</th></tr></thead><tbody>${tableRows}</tbody></table></div></section>
      <div class="toolbar"><button class="btn" onclick="Sabai.batchPrepared()">批次備料完成</button><button class="btn" onclick="Sabai.batchProduced()">批次製作完成</button><button class="btn ghost" onclick="Sabai.clearKitchenSelection()">取消選取</button></div><section class="kitchen-layout" style="margin-top:12px">${cards||'<div class="card">目前沒有訂單</div>'}</section></main>`;
  }

  function renderTrack() {
    const p=state.publicTracking;
    if (!p || p.open===false) {
      return `<main class="closed-screen"><div>${logoHtml()}<h1>今日營業已結束</h1><p>感謝您的支持！訂單查詢服務已關閉，期待下次再見。</p></div></main>`;
    }
    const orders=p.orders||[];
    const cards=orders.map(o=>{
      const status=o.lifecycle_status==="cancelled"||o.lifecycle_status==="voided"?"已取消或作廢":
        o.fulfillment_status==="fully_collected"?"商品已領取，感謝您的購買！":
        o.production_status==="completed"?"您的糖葫蘆已製作完成，歡迎回到攤位領取！":"等待製作";
      const cls=o.fulfillment_status==="fully_collected"?"fulfilled":o.production_status==="completed"?"completed":"waiting";
      return `<article class="card order-card ${cls}" onclick="Sabai.showPublicOrder('${esc(o.order_number)}')"><div class="order-card-header"><div class="order-number">${esc(o.order_number)}</div><div class="tag">已領取 ${o.collected_quantity}/${o.total_quantity}</div></div><p>${esc(status)}</p></article>`;
    }).join("");
    return `<main class="container">${topbar("/track")}<h1>撒麥 Sabai 即時訂單進度</h1><div class="card"><label>我的訂單編號查詢</label><div class="toolbar"><input id="track-search" class="field" placeholder="A001 或 1"><button class="btn" onclick="Sabai.searchTrack()">查詢</button></div></div>
      <div class="card" style="margin:12px 0"><strong>取餐注意事項：</strong><p>凡於晚上6:30前完成點餐的顧客，請於晚上7:30前領取商品，逾時未領取之訂單將作廢處理。</p></div>
      <h2>目前公開訂單進度</h2><div class="order-list">${cards||'<div class="card">目前沒有已付款訂單</div>'}</div><p style="text-align:center">感謝您的支持！</p></main>`;
  }

    function renderReports() {
      if (!state.business) return renderDashboard();
      const paidTransactions = state.orders.filter(o=>o.payment_status==="paid"||o.payment_status==="partially_refunded");
      const revenue=paidTransactions.reduce((s,o)=>s+Number(o.total_amount||0),0);
      const subtotal=state.orders.reduce((s,o)=>s+Number(o.subtotal||0),0);
      const discount=state.orders.reduce((s,o)=>s+Number(o.discount_amount||0),0);
      const costs=state.expenses.reduce((s,e)=>s+Number(e.amount||0),0);
      const profit=revenue-costs;
      const rate=revenue?profit/revenue*100:null;
      const sold={};
      state.orders.filter(o=>o.lifecycle_status==="active").forEach(o=>(o.order_items||[]).forEach(i=>{sold[i.product_name_snapshot]=(sold[i.product_name_snapshot]||0)+i.quantity;}));
      const ranking=Object.entries(sold).sort((a,b)=>b[1]-a[1]);
      const hourly={};
      state.orders.forEach(o=>{const h=new Date(o.created_at).getHours();hourly[h]=(hourly[h]||0)+(o.payment_status==="unpaid"?0:Number(o.total_amount||0));});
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
        <section class="card" style="margin-top:14px"><h2>歷史營業日</h2><div class="toolbar"><button class="btn ghost" onclick="Sabai.historyModal()">依日期查詢歷史報表</button></div></section></main>`;
    }

    function renderSettings() {
      const products=state.products.map(p=>`<tr><td>${esc(p.name)}</td><td>${money(p.price)}</td><td>${p.is_active?"上架":"下架"}｜${p.is_sold_out?"售完":"販售中"}</td><td><button class="btn ghost" onclick="Sabai.productModal('${p.id}')">編輯</button></td></tr>`).join("");
      const rules=state.rules.map(r=>`<tr><td>${r.required_quantity} 串</td><td>${money(r.discount_amount)}</td><td>${r.is_active?"啟用":"停用"}</td><td><button class="btn ghost" onclick="Sabai.discountModal('${r.id}')">編輯</button></td></tr>`).join("");
      const s=state.settings||{};
      return `<main class="container"><h1>系統設定</h1><div class="top-actions"><button class="btn ghost" onclick="location.hash='/qr'">QR 立牌</button></div>
        <section class="card" style="margin-top:12px"><h2>品牌設定</h2><div class="form-grid"><input id="store-name" value="${esc(state.store?.name||"撒麥 Sabai")}" placeholder="攤商名稱"><input id="store-slogan" value="${esc(state.store?.slogan||"")}" placeholder="品牌標語"><input id="store-logo" type="file" accept="image/png,image/jpeg,image/webp"><div class="top-actions"><button class="btn" onclick="Sabai.saveBrand()">保存品牌</button>${state.store?.logo_url?'<button class="btn ghost" onclick="Sabai.removeLogo()">移除 Logo</button>':""}</div></div></section>
        <section class="card" style="margin-top:12px"><h2>商品管理</h2><button class="btn" onclick="Sabai.productModal()">新增商品</button><div class="table-wrap"><table><thead><tr><th>商品</th><th>價格</th><th>狀態</th><th>操作</th></tr></thead><tbody>${products}</tbody></table></div></section>
        <section class="card" style="margin-top:12px"><h2>優惠規則</h2><button class="btn" onclick="Sabai.discountModal()">新增優惠</button><div class="table-wrap"><table><thead><tr><th>所需串數</th><th>折扣</th><th>狀態</th><th>操作</th></tr></thead><tbody>${rules}</tbody></table></div></section>
        <section class="card" style="margin-top:12px"><h2>糖鍋與等待時間</h2><div class="form-grid"><label>每鍋容量<input id="set-capacity" type="number" value="${s.sugar_capacity||25}"></label><label>煮糖時間（分鐘）<input id="set-cooking" type="number" value="${s.sugar_cooking_minutes||15}"></label><label>裹糖冷卻時間（分鐘）<input id="set-production" type="number" value="${s.production_minutes||3}"></label><label>糖量不足提醒<input id="set-low" type="number" value="${s.sugar_low_threshold||5}"></label><label>黃色等待門檻<input id="set-yellow" type="number" value="${s.wait_yellow_threshold||10}"></label><label>紅色等待門槛<input id="set-red" type="number" value="${s.wait_red_threshold||20}"></label><button class="btn" onclick="Sabai.saveSettings()">保存設定</button></div></section>
      </main>`;
    }

    function renderQr() {
      const url=cfg.publicSiteUrl?.includes("YOUR_DEPLOYED")?"尚未設定正式顧客網址":cfg.publicSiteUrl;
      return `<main class="container"><button class="btn ghost" onclick="location.hash='/dashboard'">← 返回主選單</button><h1>顧客 QR Code 立牌</h1><div class="kitchen-layout"><div class="card"><h2>立牌預覽</h2><div id="qr-preview" style="min-height:220px;background:white;text-align:center;padding:16px;border:1px solid #d7c29f"><strong style="font-size:28px">${esc(brandName())}</strong><div id="qr-canvas" style="margin:12px"></div><p>掃描 QR Code 查看訂單進度</p><p>請記住您的訂單編號</p><small>凡於晚上6:30前點餐，請於晚上7:30前領取。</small></div></div><div class="card"><h2>列印設定</h2><p>顧客固定網址：<code>${esc(url)}</code></p><select id="qr-size" class="field"><option value="A4">A4</option><option value="A5">A5</option></select><div class="top-actions" style="margin-top:12px"><button class="btn" onclick="Sabai.generateQr()">產生 QR Code</button><button class="btn" onclick="Sabai.downloadQrPdf()">下載可列印 PDF</button></div></div></div></main>`;
    }

    async function requireOnline() {
      if (!navigator.onLine) { toast("目前離線，操作尚未送出"); return false; }
      return true;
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
      const key=crypto.randomUUID();
      try {
        const {data,error}=await supabase.rpc("create_order",{
          p_session_id:state.business.id,p_items:items,p_note:note,p_pay_now:payNow,p_idempotency_key:key
        });
        if(error) throw error;
        toast(payNow?"訂單已成立並確認收款":"訂單已成立，尚未付款",()=>undoCreateOrder(data));
        clearCart();
        await loadAll(); render();
      } catch(e) { toast(`建立訂單失敗：${e.message}`); }
    }
    async function undoCreateOrder(orderId) {
      await supabase.from("orders").update({lifecycle_status:"cancelled",cancelled_at:new Date().toISOString(),note:"操作復原：撤銷新訂單"}).eq("id",orderId);
      await loadAll(); render();
    }
    async function pay(orderId) {
      if(!await requireOnline())return;
      const key=crypto.randomUUID();
      const {error}=await supabase.rpc("pay_order",{p_order_id:orderId,p_idempotency_key:key});
      if(error)return toast(`確認收款失敗：${error.message}`);
      toast("付款已確認",()=>undoPayment(orderId));
      await loadAll();render();
    }
    async function undoPayment(orderId) {
      if(!confirm("確定撤銷付款？請確認現金實際已退還。"))return;
      const order=state.orders.find(o=>o.id===orderId);
      if(!order)return;
      await supabase.from("payment_transactions").insert({order_id:orderId,business_session_id:order.business_session_id,transaction_type:"refund",amount:order.total_amount,reason:"撤銷付款"});
      await supabase.from("orders").update({payment_status:"unpaid",paid_at:null,version:order.version+1}).eq("id",orderId).eq("version",order.version);
      await loadAll();render();
    }
    async function cancelOrder(orderId) {
      const order=state.orders.find(o=>o.id===orderId);
      if(!order)return;
      if(!confirm(order.payment_status==="paid"?"取消已付款訂單需確認並可能需要退款，是否繼續？":"確定取消此訂單？"))return;
      let reason=prompt("取消原因","顧客取消")||"顧客取消";
      const {error}=await supabase.rpc("cancel_order",{p_order_id:orderId,p_reason:reason});
      if(error)return toast(`取消失敗：${error.message}`);
      if(order.payment_status==="paid"||order.payment_status==="balance_due") {
        const refund=Number(prompt("實際退款金額",String(order.total_amount))??0);
        if(refund>0) await supabase.from("payment_transactions").insert({order_id:orderId,business_session_id:order.business_session_id,transaction_type:"refund",amount:refund,reason});
      }
      toast("訂單已取消",()=>undoLifecycle(orderId,"active"));
      await loadAll();render();
    }
    async function undoLifecycle(orderId,status) {
      await supabase.from("orders").update({lifecycle_status:status,cancelled_at:null,voided_at:null,updated_at:new Date().toISOString()}).eq("id",orderId);
      await loadAll();render();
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
        let subtotal=0,quantity=0,valid=true;
        for(const input of inputs){
          const item=(order.order_items||[]).find(i=>i.id===input.dataset.item);
          const qty=Math.max(0,Number(input.value||0));
          if(qty<Number(input.dataset.collected)){toast("不能修改為低於已領取數量");valid=false;break;}
          if(qty!==item.quantity){
            await supabase.from("audit_logs").insert({business_session_id:order.business_session_id,order_id:order.id,action:"edit_order",old_value:{quantity:item.quantity},new_value:{quantity:qty}});
          }
          const {error}=await supabase.from("order_items").update({quantity:qty,updated_at:new Date().toISOString()}).eq("id",item.id);
          if(error){toast(`修改失敗：${error.message}`);valid=false;break;}
          subtotal+=qty*item.unit_price_snapshot; quantity+=qty;
        }
        if(!valid)return;
        const discount=calculateClientDiscount(quantity);
        const total=Math.max(0,subtotal-discount);
        const diff=total-order.total_amount;
        const oldStatus=order.payment_status;
        const {error}=await supabase.from("orders").update({
          subtotal,discount_amount:discount,total_amount:total,note:m.querySelector("#edit-note").value,
          payment_status:diff>0&&order.payment_status==="paid"?"balance_due":diff<0&&order.payment_status==="paid"?"partially_refunded":oldStatus,
          version:order.version+1
        }).eq("id",orderId).eq("version",order.version);
        if(error)return toast(`修改失敗：${error.message}`);
        if(diff!==0&&order.payment_status==="paid"){
          const m2=modal("金額差額",`<p>${diff>0?"需補收":"需退款"}：<strong>${money(Math.abs(diff))}</strong></p><p>請確認現金實際結果並保存紀錄。</p>`,
            `<button class="btn" id="confirm-diff">確認已${diff>0?"補收":"退款"}</button><button class="btn ghost" data-close-diff>稍後處理</button>`);
          m2.querySelector("[data-close-diff]").onclick=()=>m2.remove();
          m2.querySelector("#confirm-diff").onclick=async()=>{
            await supabase.from("payment_transactions").insert({order_id:orderId,business_session_id:order.business_session_id,transaction_type:diff>0?"additional_payment":"refund",amount:Math.abs(diff),reason:"訂單修改"});
            if(diff<0) await supabase.from("orders").update({payment_status:"partially_refunded"}).eq("id",orderId);
            m2.remove();await loadAll();render();
          };
        }
        m.remove();toast("訂單已修改，後台與顧客網站已同步");await loadAll();render();
      };
    }

    function fulfillmentModal(orderId) {
      const order=state.orders.find(o=>o.id===orderId);
      if(!order)return;
      const body=(order.order_items||[]).map(i=>{
        const remaining=Math.max(0,i.quantity-i.collected_quantity-i.voided_quantity);
        const ready=i.produced_quantity+i.ready_stock_quantity-i.collected_quantity;
        return `<div class="card"><strong>${esc(i.product_name_snapshot)}</strong><p>訂購 ${i.quantity}｜已備妥 ${i.produced_quantity+i.ready_stock_quantity}｜已領取 ${i.collected_quantity}｜尚未領取 ${remaining}</p>
          <div class="top-actions"><input class="field" id="ready-${i.id}" type="number" min="0" max="${remaining}" value="0" style="width:120px"><button class="btn ghost" onclick="Sabai.useReadyStock('${i.id}',document.getElementById('ready-${i.id}').value)">補選現貨供應</button></div>
          <div class="top-actions"><input class="field" id="collect-${i.id}" type="number" min="0" max="${ready}" value="0" style="width:120px"><button class="btn" onclick="Sabai.collectItem('${i.id}',document.getElementById('collect-${i.id}').value)">確認領取</button></div></div>`;
      }).join("");
      modal(`部分領取｜${order.order_number}`,body);
    }
    async function useReadyStock(itemId,value) {
      const qty=Number(value||0);
      if(qty<=0)return toast("請輸入現貨數量");
      const {error}=await supabase.rpc("use_ready_stock",{p_order_item_id:itemId,p_quantity:qty,p_note:"前台現貨供應"});
      if(error)return toast(`現貨供應失敗：${error.message}`);
      toast("現貨已供應，後台不再重複製作",()=>undoReadyStock(itemId,qty));
      await loadAll();render();
    }
    async function undoReadyStock(itemId,qty){
      await supabase.from("order_items").update({ready_stock_quantity:Math.max(0,(state.items.find(i=>i.id===itemId)?.ready_stock_quantity||qty)-qty)}).eq("id",itemId);
      await loadAll();render();
    }
    async function collectItem(itemId,value,source="kitchen") {
      const qty=Number(value||0);
      if(qty<=0)return toast("請輸入領取數量");
      const {error}=await supabase.rpc("collect_order_item",{p_order_item_id:itemId,p_quantity:qty,p_source:source});
      if(error)return toast(`領取失敗：${error.message}`);
      toast("領取已記錄",()=>undoCollect(itemId,qty));
      await loadAll();render();
    }
    async function undoCollect(itemId,qty) {
      const item=state.items.find(i=>i.id===itemId);
      if(!item)return;
      await supabase.from("order_items").update({collected_quantity:Math.max(0,item.collected_quantity-qty)}).eq("id",itemId);
      await loadAll();render();
    }
    async function fulfillAll(orderId) {
      const order=state.orders.find(o=>o.id===orderId);
      if(!order)return;
      if(!confirm(`確定將 ${order.order_number} 剩餘商品全部送出？`))return;
      for(const i of order.order_items||[]){
        const ready=i.produced_quantity+i.ready_stock_quantity-i.collected_quantity;
        if(ready>0){
          const {error}=await supabase.rpc("collect_order_item",{p_order_item_id:i.id,p_quantity:ready,p_source:i.ready_stock_quantity>i.collected_quantity?"ready_stock":"kitchen"});
          if(error)return toast(`送出失敗：${error.message}`);
        }
      }
      toast("訂單已全部送出",()=>undoFulfillAll(orderId));
      await loadAll();render();
    }
    async function undoFulfillAll(orderId) {
      const order=state.orders.find(o=>o.id===orderId);
      if(!order)return;
      await supabase.from("orders").update({fulfillment_status:"partially_collected",fulfilled_at:null}).eq("id",orderId);
      await loadAll();render();
    }

    function toggleKitchen(id,checked) {
      if(checked)state.selectedKitchen.add(id);else state.selectedKitchen.delete(id);
    }
    function clearKitchenSelection(){state.selectedKitchen.clear();render();}
    async function markPrepared(orderId) {
      if(!await requireOnline())return;
      const {error}=await supabase.rpc("mark_prepared",{p_order_id:orderId,p_idempotency_key:crypto.randomUUID()});
      if(error)return toast(`備料失敗：${error.message}`);
      toast("備料已完成",()=>undoPrepared(orderId));
      await loadAll();render();
    }
    async function undoPrepared(orderId){
      await supabase.from("orders").update({preparation_status:"pending",prepared_at:null,updated_at:new Date().toISOString()}).eq("id",orderId);
      await supabase.from("order_items").update({prepared_quantity:0}).eq("order_id",orderId);
      await loadAll();render();
    }
    async function markProduced(orderId) {
      if(!await requireOnline())return;
      const {error}=await supabase.rpc("mark_produced",{p_order_id:orderId,p_idempotency_key:crypto.randomUUID()});
      if(error)return toast(`製作完成失敗：${error.message}`);
      toast("製作已完成並扣除糖量",()=>undoProduced(orderId));
      await loadAll();render();
    }
    async function undoProduced(orderId){
      if(!confirm("撤銷製作完成需確認糖量是否實際使用，是否繼續人工核對？"))return;
      await supabase.from("orders").update({production_status:"pending",completed_at:null,updated_at:new Date().toISOString()}).eq("id",orderId);
      await loadAll();render();
    }
    async function batchPrepared(){
      if(!state.selectedKitchen.size)return toast("請先勾選訂單");
      const ids=[...state.selectedKitchen];
      for(const id of ids){await markPrepared(id);}
      toast(`批次備料完成：${ids.length} 筆`);
    }
    async function batchProduced(){
      if(!state.selectedKitchen.size)return toast("請先勾選訂單");
      const ids=[...state.selectedKitchen];
      for(const id of ids){await markProduced(id);}
      clearKitchenSelection();
    }

    async function openBusiness(){
      const ok=confirm("開始新營業日？訂單編號將從 A001 開始。");
      if(!ok)return;
      const {data,error}=await supabase.rpc("open_business_session");
      if(error)return toast(`開始營業失敗：${error.message}`);
      await loadAll(); await ensureBatch(); toast("新營業日已開始");
      location.hash="/dashboard";render();
    }
    async function ensureBatch(){
      if(state.business){
        await supabase.rpc("ensure_sugar_batch",{p_session_id:state.business.id});
        await loadAll();
      }
    }
    async function closeBusiness(){
      if(!state.business)return;
      const unsettled=state.orders.filter(o=>o.lifecycle_status==="active"&&(o.payment_status==="unpaid"||o.fulfillment_status!=="fully_collected")).length;
      if(!confirm(`確認關閉營業？仍有 ${unsettled} 筆未付款或未完全送出的訂單。`))return;
      const {error}=await supabase.rpc("close_business_session",{p_session_id:state.business.id});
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
      if(!state.business)return;
      const open=state.business.status==="open";
      modal("營業開關",`<p>目前營業日：<strong>${state.business.business_date}</strong></p><p>狀態：${open?"營業中":"已關閉"}</p>`,
        open?`<button class="btn danger" onclick="Sabai.closeBusiness()">關閉營業</button>`:`<button class="btn" onclick="Sabai.reopenBusiness()">重新開啟營業</button>`);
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
      const ctx=new (window.AudioContext||window.webkitAudioContext)();const osc=ctx.createOscillator();const gain=ctx.createGain();
      osc.frequency.value=880;gain.gain.value=volume*.15;osc.connect(gain);gain.connect(ctx.destination);osc.start();setTimeout(()=>{osc.stop();ctx.close();},180);
    }

    async function sugarModal(){
      if(!state.business)return;
      const batch=state.batch;
      if(!batch){await ensureBatch();return sugarModal();}
      const remaining=await sugarCountdownText(batch);
      const body=`<div class="form-grid"><div class="metric"><strong>${batch.remaining_capacity}/${batch.capacity}</strong><span>目前剩餘容量</span></div><p>狀態：${esc(batch.status)}｜${remaining}</p>
        <label>手動修正剩餘容量<input id="sugar-remaining" type="number" min="0" max="${batch.capacity}" value="${batch.remaining_capacity}"></label>
        <input id="sugar-reason" class="field" placeholder="修正原因">
        <label>提前製作現貨串數（選填）<input id="sugar-ready" type="number" min="0" value="0"></label></div>`;
      const m=modal("糖鍋重新計算",body,
        `<button class="btn" id="adjust-sugar">保存修正</button><button class="btn danger" id="deplete-sugar">本鍋提前用完</button><button class="btn" id="start-sugar">開始煮糖</button><button class="btn" id="confirm-sugar">確認煮糖完成</button><button class="btn ghost" data-close-sugar>取消</button>`);
      m.querySelector("[data-close-sugar]").onclick=()=>m.remove();
      m.querySelector("#adjust-sugar").onclick=async()=>{
        const remaining=Number(m.querySelector("#sugar-remaining").value);
        const reason=m.querySelector("#sugar-reason").value.trim()||"手動修正";
        const ready=Number(m.querySelector("#sugar-ready").value||0);
        const {error}=await supabase.rpc("adjust_sugar_capacity",{p_batch_id:batch.id,p_remaining:remaining,p_reason:reason,p_ready_stock_quantity:ready});
        if(error)return toast(`修正失敗：${error.message}`);m.remove();toast("糖鍋容量已修正並保存紀錄");await loadAll();render();
      };
      m.querySelector("#deplete-sugar").onclick=async()=>{
        if(!confirm("確認本鍋已提前用完？將容量歸零。"))return;
        const {error}=await supabase.rpc("adjust_sugar_capacity",{p_batch_id:batch.id,p_remaining:0,p_reason:"本鍋提前用完",p_ready_stock_quantity:0});
        if(error)return toast(`歸零失敗：${error.message}`);m.remove();toast("本鍋已歸零，請開始煮下一鍋");await loadAll();render();
      };
      m.querySelector("#start-sugar").onclick=async()=>{
        const {error}=await supabase.rpc("start_sugar_cooking",{p_session_id:state.business.id,p_idempotency_key:crypto.randomUUID()});
        if(error)return toast(`開始煮糖失敗：${error.message}`);m.remove();toast("煮糖計時已開始");await loadAll();render();
      };
      m.querySelector("#confirm-sugar").onclick=async()=>{
        const {error}=await supabase.rpc("confirm_sugar_ready",{p_batch_id:batch.id});
        if(error)return toast(`確認失敗：${error.message}`);m.remove();toast("煮糖已確認完成，新鍋容量已恢復");await loadAll();render();
      };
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
        const ext=file.name.split(".").pop()?.toLower||"png";
        const path=`brand/logo-${Date.now()}.${ext}`;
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
      await supabase.from("stores").update({logo_url:null}).eq("id",state.store.id);
      toast("Logo 已移除");await loadAll();render();
    }
    function productModal(id){
      const p=id?state.products.find(x=>x.id===id):null;
      const m=modal(p?"編輯商品":"新增商品",`<div class="form-grid">
        <input id="product-name" value="${esc(p?.name||"")}" placeholder="商品名稱">
        <input id="product-price" type="number" min="0" value="${p?.price||50}" placeholder="單價">
        <input id="product-icon" value="${esc(p?.fallback_icon||"🍡")}" placeholder="水果圖示">
        <input id="product-photo" type="file" accept="image/png,image/jpeg,image/webp">
        <label><input id="product-active" type="checkbox" ${p?.is_active!==false?"checked":""}> 上架</label>
        <label><input id="product-soldout" type="checkbox" ${p?.is_sold_out?"checked":""}> 手動售完</label>
      </div>`,`<button class="btn" id="save-product">保存商品</button><button class="btn ghost" data-close-product>取消</button>`);
      m.querySelector("[data-close-product]").onclick=()=>m.remove();
      m.querySelector("#save-product").onclick=async()=>{
        const name=m.querySelector("#product-name").value.trim();
        const price=Number(m.querySelector("#product-price").value);
        if(!name||price<0)return toast("請輸入有效商品名稱及價格");
        let imageUrl=p?.image_url||null;
        const file=m.querySelector("#product-photo").files[0];
        if(file){
          if(file.size>3*1024*1024)return toast("商品照片請限制在 3MB 以內");
          const ext=file.name.split(".").pop()?.toLower||"jpg";
          const path=`products/${crypto.randomUUID()}.${ext}`;
          const {error}=await supabase.storage.from("products").upload(path,file,{upsert:false});
          if(error)return toast(`照片上傳失敗：${error.message}`);
          imageUrl=supabase.storage.from("products").getPublicUrl(path).data.publicUrl;
        }
        const payload={name,price,image_url:imageUrl,fallback_icon:m.querySelector("#product-icon").value||"🍡",
          is_active:m.querySelector("#product-active").checked,is_sold_out:m.querySelector("#product-soldout").checked,
          display_order:p?.display_order||state.products.length+1,store_id:state.store.id};
        const result=p?await supabase.from("products").update(payload).eq("id",p.id):await supabase.from("products").insert(payload);
        if(result.error)return toast(`商品保存失敗：${result.error.message}`);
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
        if(payload.required_quantity<=0||payload.discount_amount<0)return toast("優惠參數無效");
        const result=r?await supabase.from("discount_rules").update(payload).eq("id",r.id):await supabase.from("discount_rules").insert(payload);
        if(result.error)return toast(`優惠保存失敗：${result.error.message}`);m.remove();toast("優惠已保存");await loadAll();render();
      };
      if(r)m.querySelector("#delete-discount").onclick=async()=>{if(!confirm("確定移除優惠規則？"))return;await supabase.from("discount_rules").delete().eq("id",r.id);m.remove();await loadAll();render();};
    }
    async function saveSettings(){
      const s=state.settings;
      const payload={
        sugar_capacity:Number(document.getElementById("set-capacity").value),
        sugar_cooking_minutes:Number(document.getElementById("set-cooking").value),
        production_minutes:Number(document.getElementById("set-production").value),
        sugar_low_threshold:Number(document.getElementById("set-low").value),
        wait_yellow_threshold:Number(document.getElementById("set-yellow").value),
        wait_red_threshold:Number(document.getElementById("set-red").value)
      };
      if(Object.values(payload).some(v=>!Number.isFinite(v)||v<0))return toast("設定數值無效");
      const {error}=await supabase.from("settings").update(payload).eq("store_id",state.store.id);
      if(error)return toast(`設定保存失敗：${error.message}`);toast("系統設定已保存");await loadAll();render();
    }

    function expenseModal(){
      const m=modal("新增成本",`<div class="form-grid"><select id="expense-category" class="field">${["水果及蜜餞","砂糖","竹籤及包裝","攤位租金","其他支出"].map(x=>`<option>${x}</option>`).join("")}</select><input id="expense-name" placeholder="成本項目名稱"><input id="expense-amount" type="number" min="0" placeholder="金額"><input id="expense-note" placeholder="備註"></div>`,
        `<button class="btn" id="save-expense">保存成本</button><button class="btn ghost" data-close-expense>取消</button>`);
      m.querySelector("[data-close-expense]").onclick=()=>m.remove();
      m.querySelector("#save-expense").onclick=async()=>{
        const payload={business_session_id:state.business.id,category:m.querySelector("#expense-category").value,name:m.querySelector("#expense-name").value.trim(),amount:Number(m.querySelector("#expense-amount").value||0),note:m.querySelector("#expense-note").value};
        if(!payload.name||payload.amount<0)return toast("請輸入有效成本");
        const {error}=await supabase.from("expense_items").insert(payload);
        if(error)return toast(`成本保存失敗：${error.message}`);m.remove();toast("成本已保存");await loadAll();render();
      };
    }
    async function deleteExpense(id){
      if(!confirm("確定刪除這筆成本項目？"))return;
      await supabase.from("expense_items").delete().eq("id",id);await loadAll();render();
    }
    async function saveExpenseDraft(){
      await supabase.from("settlements").upsert({business_session_id:state.business.id,status:"draft",updated_at:new Date().toISOString()},{onConflict:"business_session_id"});
      toast("成本草稿已保存");await loadAll();render();
    }
    async function confirmSettlement(){
      if(!state.expenses.length)return toast("尚未填寫成本，無法確認結算");
      if(!confirm("確認完成結算？"))return;
      await supabase.from("settlements").upsert({business_session_id:state.business.id,status:"settled",confirmed_at:new Date().toISOString(),updated_at:new Date().toISOString()},{onConflict:"business_session_id"});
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
        const [orders,expenses]=await Promise.all([supabase.from("orders").select("*,order_items(*)").eq("business_session_id",id),supabase.from("expense_items").select("*").eq("business_session_id",id)]);
        const revenue=(orders.data||[]).reduce((s,o)=>s+(o.payment_status==="unpaid"?0:o.total_amount),0);
        const cost=(expenses.data||[]).reduce((s,e)=>s+e.amount,0);
        m.querySelector(".modal").innerHTML=`<div class="order-card-header"><h2>歷史報表</h2><button class="btn ghost" id="close-history">關閉</button></div><div class="grid-info"><div class="metric"><span>營業額</span><strong>${money(revenue)}</strong></div><div class="metric"><span>成本</span><strong>${money(cost)}</strong></div><div class="metric"><span>淨利</span><strong>${money(revenue-cost)}</strong></div><div class="metric"><span>訂單數</span><strong>${(orders.data||[]).length}</strong></div></div>`;
        m.querySelector("#close-history").onclick=()=>m.remove();
      };
    }

    function searchTrack(){
      const input=document.getElementById("track-search");
      let value=(input?.value||"").trim().toUpperCase();
      if(/^\\d+$/.test(value))value=`A${value.padStart(3,"0")}`;
      if(!/^A\\d{3,}$/.test(value)){toast("請輸入 A001 或 1");return;}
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
      modal(`訂單 ${o.order_number}`,`<div class="metric"><strong>${esc(status)}</strong><div class="progress"><span style="width:${o.total_quantity?o.collected_quantity/o.total_quantity*100:0}%"></span></div><p>已領取 ${o.collected_quantity}/${o.total_quantity} 串</p></div>`,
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
      if(!target||!window.QRCode)return;
      target.innerHTML="";
      const url=cfg.publicSiteUrl?.includes("YOUR_DEPLOYED")?"https://example.invalid/track":cfg.publicSiteUrl;
      QRCode.toCanvas(url,{width:180},(err,canvas)=>{
        if(err)return toast(`QR Code 產生失敗：${err.message}`);
        target.appendChild(canvas);
      });
    }
    function downloadQrPdf(){
      generateQr();
      const size=document.getElementById("qr-size")?.value||"A4";
      const w=window.open("","_blank");
      if(!w)return toast("瀏覽器阻擋列印視窗");
      w.document.write(`<!doctype html><html lang="zh-Hant"><head><meta charset="utf-8"><title>${esc(brandName())} QR 立牌</title><style>@page{size:${size}}body{font-family:"Microsoft JhengHei";text-align:center;padding:30mm}h1{font-size:34px}.notice{margin-top:20px}canvas{width:220px;height:220px}@media print{button{display:none}}</style></head><body><h1>${esc(brandName())}</h1><div id="place"></div><h2>掃描 QR Code 查看訂單進度</h2><p>請記住您的訂單編號</p><p class="notice">凡於晚上6:30前完成點餐，請於晚上7:30前領取商品，逾時未領取之訂單將作廢處理。</p><button onclick="print()">列印或儲存為 PDF</button></body></html>`);
      w.document.close();
    }

    window.Sabai = {
      changeCart,clearCart,createOrder,pay,cancelOrder,editOrder,fulfillmentModal,useReadyStock,collectItem,fulfillAll,
      toggleKitchen,clearKitchenSelection,markPrepared,markProduced,batchPrepared,batchProduced,
      openBusiness,closeBusiness,reopenBusiness,businessModal,toggleWakeLock,toggleFullscreen,soundModal,sugarModal,
      saveBrand,removeLogo,productModal,discountModal,saveSettings,expenseModal,deleteExpense,saveExpenseDraft,confirmSettlement,
      historyModal,searchTrack,showPublicOrder,exportCsv,exportExcel,exportPdf,generateQr,downloadQrPdf
    };

    const draft=JSON.parse(localStorage.getItem("sabai-cart-draft")||"null");
    if(draft){state.cart=draft.cart||{};state.note=draft.note||"";}
    init();
})();
