-- Sabai database migration
-- Run once in the Supabase SQL Editor.

create extension if not exists pgcrypto;

create table if not exists public.stores (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  slogan text not null default '',
  logo_url text,
  theme jsonb not null default '{}'::jsonb,
  timezone text not null default 'Asia/Taipei',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.business_sessions (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  business_date date not null,
  status text not null default 'open' check (status in ('open','closed')),
  public_tracking_enabled boolean not null default true,
  next_order_number integer not null default 1,
  opened_at timestamptz not null default now(),
  closed_at timestamptz,
  updated_at timestamptz not null default now(),
  unique(store_id, business_date)
);
create unique index if not exists one_open_session_per_store
  on public.business_sessions(store_id) where status = 'open';

create table if not exists public.products (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  name text not null,
  price integer not null check (price >= 0),
  image_url text,
  fallback_icon text not null default '🍡',
  display_order integer not null default 0,
  is_active boolean not null default true,
  is_sold_out boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.discount_rules (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id),
  required_quantity integer not null check (required_quantity > 0),
  discount_amount integer not null check (discount_amount >= 0),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  business_session_id uuid not null references public.business_sessions(id),
  order_number text not null,
  subtotal integer not null check (subtotal >= 0),
  discount_amount integer not null default 0 check (discount_amount >= 0),
  total_amount integer not null check (total_amount >= 0),
  discount_snapshot jsonb not null default '[]'::jsonb,
  payment_status text not null default 'unpaid'
    check (payment_status in ('unpaid','paid','balance_due','partially_refunded','refunded')),
  preparation_status text not null default 'pending'
    check (preparation_status in ('pending','completed')),
  production_status text not null default 'pending'
    check (production_status in ('pending','completed')),
  fulfillment_status text not null default 'not_collected'
    check (fulfillment_status in ('not_collected','partially_collected','fully_collected')),
  lifecycle_status text not null default 'active'
    check (lifecycle_status in ('active','cancelled','voided')),
  note text not null default '',
  version integer not null default 1,
  created_at timestamptz not null default now(),
  paid_at timestamptz,
  prepared_at timestamptz,
  completed_at timestamptz,
  fulfilled_at timestamptz,
  cancelled_at timestamptz,
  voided_at timestamptz,
  updated_at timestamptz not null default now(),
  unique(business_session_id, order_number)
);

create table if not exists public.order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  product_id uuid references public.products(id),
  product_name_snapshot text not null,
  unit_price_snapshot integer not null check (unit_price_snapshot >= 0),
  quantity integer not null check (quantity >= 0),
  prepared_quantity integer not null default 0 check (prepared_quantity >= 0),
  produced_quantity integer not null default 0 check (produced_quantity >= 0),
  ready_stock_quantity integer not null default 0 check (ready_stock_quantity >= 0),
  collected_quantity integer not null default 0 check (collected_quantity >= 0),
  voided_quantity integer not null default 0 check (voided_quantity >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint quantities_not_exceeded check (
    produced_quantity + ready_stock_quantity + voided_quantity <= quantity
    and collected_quantity + voided_quantity <= quantity
  )
);

create table if not exists public.payment_transactions (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id),
  business_session_id uuid not null references public.business_sessions(id),
  transaction_type text not null check (transaction_type in ('payment','additional_payment','refund')),
  amount integer not null check (amount >= 0),
  reason text not null default '',
  idempotency_key text,
  created_at timestamptz not null default now(),
  unique(order_id, idempotency_key)
);

create table if not exists public.sugar_batches (
  id uuid primary key default gen_random_uuid(),
  business_session_id uuid not null references public.business_sessions(id),
  batch_number integer not null,
  capacity integer not null check (capacity >= 0),
  used_capacity integer not null default 0 check (used_capacity >= 0),
  remaining_capacity integer not null check (remaining_capacity >= 0),
  cooking_duration integer not null,
  cooking_started_at timestamptz,
  estimated_ready_at timestamptz,
  confirmed_ready_at timestamptz,
  status text not null default 'not_started'
    check (status in ('not_started','cooking','available','low','depleted')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(business_session_id, batch_number),
  constraint batch_capacity check (used_capacity + remaining_capacity = capacity)
);

create table if not exists public.sugar_usage_logs (
  id uuid primary key default gen_random_uuid(),
  sugar_batch_id uuid not null references public.sugar_batches(id),
  order_id uuid references public.orders(id),
  order_item_id uuid references public.order_items(id),
  operation_type text not null
    check (operation_type in ('production','ready_stock','manual_adjust','depleted','waste')),
  quantity integer not null,
  remaining_before integer not null,
  remaining_after integer not null,
  reason text not null default '',
  idempotency_key text,
  created_at timestamptz not null default now(),
  unique(sugar_batch_id, idempotency_key)
);

create table if not exists public.fulfillment_logs (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id),
  order_item_id uuid not null references public.order_items(id),
  quantity integer not null check (quantity > 0),
  source text not null check (source in ('kitchen','ready_stock')),
  operation_type text not null check (operation_type in ('collect','correction')),
  created_at timestamptz not null default now()
);

create table if not exists public.expense_items (
  id uuid primary key default gen_random_uuid(),
  business_session_id uuid not null references public.business_sessions(id),
  category text not null,
  name text not null,
  amount integer not null check (amount >= 0),
  note text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.settlements (
  id uuid primary key default gen_random_uuid(),
  business_session_id uuid not null references public.business_sessions(id) unique,
  status text not null default 'unsettled' check (status in ('unsettled','draft','settled')),
  confirmed_at timestamptz,
  updated_at timestamptz not null default now()
);

create table if not exists public.settings (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) unique,
  sugar_capacity integer not null default 25,
  sugar_cooking_minutes integer not null default 15,
  production_minutes integer not null default 3,
  sugar_low_threshold integer not null default 5,
  wait_yellow_threshold integer not null default 10,
  wait_red_threshold integer not null default 20,
  pickup_order_cutoff text not null default '18:30',
  pickup_deadline text not null default '19:30',
  wait_time_override integer,
  updated_at timestamptz not null default now()
);

create table if not exists public.audit_logs (
  id uuid primary key default gen_random_uuid(),
  business_session_id uuid references public.business_sessions(id),
  order_id uuid references public.orders(id),
  action text not null,
  old_value jsonb,
  new_value jsonb,
  device_id text,
  created_at timestamptz not null default now()
);

create or replace function public.set_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

do $$ begin
  if not exists (select 1 from pg_trigger where tgname = 'set_updated_at_stores') then
    create trigger set_updated_at_stores before update on public.stores for each row execute function public.set_updated_at();
  end if;
  if not exists (select 1 from pg_trigger where tgname = 'set_updated_at_orders') then
    create trigger set_updated_at_orders before update on public.orders for each row execute function public.set_updated_at();
  end if;
end $$;

-- Initial data
do $$
declare v_store uuid;
begin
  select id into v_store from public.stores order by created_at limit 1;
  if v_store is null then
    insert into public.stores (name, slogan)
    values ('撒麥 Sabai', '')
    returning id into v_store;
  end if;

  insert into public.settings (store_id)
  values (v_store)
  on conflict (store_id) do nothing;

  if not exists (select 1 from public.products where store_id = v_store) then
    insert into public.products (store_id, name, price, fallback_icon, display_order) values
      (v_store, '番茄', 50, '🍅', 1),
      (v_store, '番茄＋蜜餞', 55, '🍅', 2),
      (v_store, '葡萄', 70, '🍇', 3),
      (v_store, '蘋果', 80, '🍎', 4),
      (v_store, '草莓', 90, '🍓', 5);
  end if;

  if not exists (select 1 from public.discount_rules where store_id = v_store) then
    insert into public.discount_rules (store_id, required_quantity, discount_amount) values
      (v_store, 2, 5),
      (v_store, 3, 15);
  end if;
end $$;

-- Row Level Security
alter table public.stores enable row level security;
alter table public.business_sessions enable row level security;
alter table public.products enable row level security;
alter table public.discount_rules enable row level security;
alter table public.orders enable row level security;
alter table public.order_items enable row level security;
alter table public.payment_transactions enable row level security;
alter table public.sugar_batches enable row level security;
alter table public.sugar_usage_logs enable row level security;
alter table public.fulfillment_logs enable row level security;
alter table public.expense_items enable row level security;
alter table public.settlements enable row level security;
alter table public.settings enable row level security;
alter table public.audit_logs enable row level security;

do $$
declare t text;
begin
  foreach t in array array[
    'stores','business_sessions','products','discount_rules','orders','order_items',
    'payment_transactions','sugar_batches','sugar_usage_logs','fulfillment_logs',
    'expense_items','settlements','settings','audit_logs'
  ] loop
    execute format('drop policy if exists %I_authenticated_all on public.%I', 'sabai_' || t, t);
    execute format(
      'create policy %I_authenticated_all on public.%I for all to authenticated using (true) with check (true)',
      'sabai_' || t, t
    );
  end loop;
end $$;

create or replace function public.get_public_store()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'name', coalesce(name, '撒麥 Sabai'),
    'slogan', coalesce(slogan, ''),
    'logo_url', logo_url,
    'theme', theme
  ) from public.stores order by created_at limit 1;
$$;
grant execute on function public.get_public_store() to anon, authenticated;

create or replace function public.get_public_tracking()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_session public.business_sessions;
begin
  select * into v_session
  from public.business_sessions
  where status = 'open' and public_tracking_enabled
  order by opened_at desc limit 1;

  if v_session.id is null then
    return jsonb_build_object('open', false, 'orders', '[]'::jsonb);
  end if;

  return jsonb_build_object(
    'open', true,
    'session_id', v_session.id,
    'store', public.get_public_store(),
    'orders', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'order_number', o.order_number,
          'production_status', o.production_status,
          'fulfillment_status', o.fulfillment_status,
          'lifecycle_status', o.lifecycle_status,
          'estimated_wait', 0,
          'collected_quantity', coalesce((select sum(collected_quantity) from public.order_items oi where oi.order_id = o.id), 0),
          'total_quantity', coalesce((select sum(quantity) from public.order_items oi where oi.order_id = o.id), 0)
        ) order by o.order_number
      )
      from public.orders o
      where o.business_session_id = v_session.id
        and o.payment_status <> 'unpaid'
        and o.lifecycle_status = 'active'
    ), '[]'::jsonb)
  );
end $$;
grant execute on function public.get_public_tracking() to anon, authenticated;

create or replace function public.open_business_session(p_store_id uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_store uuid; v_session uuid;
begin
  select id into v_store from public.stores
  where p_store_id is null or id = p_store_id order by created_at limit 1;
  if v_store is null then raise exception 'Store not found'; end if;

  update public.business_sessions set status = 'closed', public_tracking_enabled = false,
    closed_at = now(), updated_at = now()
  where store_id = v_store and status = 'open';

  insert into public.business_sessions (store_id, business_date)
  values (v_store, (now() at time zone 'Asia/Taipei')::date)
  on conflict (store_id, business_date) do update
    set status = 'open', public_tracking_enabled = true, closed_at = null, updated_at = now()
  returning id into v_session;

  insert into public.settlements (business_session_id)
  values (v_session) on conflict (business_session_id) do nothing;
  return v_session;
end $$;
grant execute on function public.open_business_session(uuid) to authenticated;

create or replace function public.close_business_session(p_session_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.business_sessions
  set status = 'closed', public_tracking_enabled = false, closed_at = now(), updated_at = now()
  where id = p_session_id;
  insert into public.audit_logs (business_session_id, action, new_value)
  values (p_session_id, 'close_business', jsonb_build_object('closed_at', now()));
end $$;
grant execute on function public.close_business_session(uuid) to authenticated;

create or replace function public.reopen_business_session(p_session_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.business_sessions where id <> p_session_id and status = 'open') then
    raise exception '另一個營業日仍在營業中';
  end if;
  update public.business_sessions
  set status = 'open', public_tracking_enabled = true, closed_at = null, updated_at = now()
  where id = p_session_id;
  insert into public.audit_logs (business_session_id, action, new_value)
  values (p_session_id, 'reopen_business', jsonb_build_object('opened_at', now()));
end $$;
grant execute on function public.reopen_business_session(uuid) to authenticated;

create or replace function public.calculate_discount(p_quantity integer)
returns integer language plpgsql stable security definer set search_path = public as $$
declare
  v_store uuid;
  v_best integer := 0;
  v_rule record;
  v_dp integer[] := '{}';
  i integer;
begin
  select id into v_store from public.stores order by created_at limit 1;
  if p_quantity <= 0 then return 0; end if;
  v_dp := array_fill(0,ARRAY[1+p_quantity]);
  for v_rule in
    select required_quantity, discount_amount
    from public.discount_rules
    where store_id = v_store and is_active and required_quantity > 0
  loop
    for i in v_rule.required_quantity..p_quantity loop
      v_best := v_dp[i-v_rule.required_quantity+1]+v_rule.discount_amount;
      if v_best > v_dp[i+1] then v_dp[i+1] := v_best; end if;
    end loop;
  end loop;
  return v_dp[p_quantity+1];
end $$;
grant execute on function public.calculate_discount(integer) to anon, authenticated;

create or replace function public.create_order(
  p_session_id uuid,
  p_items jsonb,
  p_note text default '',
  p_pay_now boolean default false,
  p_idempotency_key text default null
)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_session public.business_sessions;
  v_order uuid;
  v_next integer;
  v_subtotal integer := 0;
  v_quantity integer := 0;
  v_discount integer;
  v_item jsonb;
  v_product public.products;
  v_item_id uuid;
  v_qty integer;
begin
  if p_idempotency_key is not null then
    select id into v_order from public.orders
    where id = coalesce((select (new_value->>'order_id')::uuid
      from public.audit_logs where action='create_order' and new_value->>'idempotency_key'=p_idempotency_key limit 1), '00000000-0000-0000-0000-000000000000');
    if v_order is not null then return v_order; end if;
  end if;

  select * into v_session from public.business_sessions where id=p_session_id for update;
  if not found or v_session.status <> 'open' then raise exception '營業日未開放或不存在'; end if;
  v_next := v_session.next_order_number;

  for v_item in select * from jsonb_array_elements(p_items) loop
    v_qty := greatest(0, (v_item->>'quantity')::integer);
    if v_qty > 0 then
      select * into v_product from public.products
      where id=(v_item->>'product_id')::uuid and is_active=true and is_sold_out=false;
      if not found then raise exception '商品不存在、已下架或售完'; end if;
      v_subtotal := v_subtotal + v_product.price * v_qty;
      v_quantity := v_quantity + v_qty;
    end if;
  end loop;
  if v_quantity = 0 then raise exception '購物車不可為空'; end if;
  v_discount := public.calculate_discount(v_quantity);
  if v_discount > v_subtotal then v_discount := v_subtotal; end if;

  insert into public.orders (
    business_session_id, order_number, subtotal, discount_amount, total_amount,
    discount_snapshot, note, payment_status, paid_at
  ) values (
    p_session_id, 'A'||lpad(v_next::text,3,'0'), v_subtotal, v_discount, v_subtotal-v_discount,
    jsonb_build_object('rules', (select jsonb_agg(jsonb_build_object('required_quantity',required_quantity,'discount_amount',discount_amount))
      from public.discount_rules where store_id=v_session.store_id and is_active)),
    p_note, case when p_pay_now then 'paid' else 'unpaid' end,
    case when p_pay_now then now() else null end
  ) returning id into v_order;

  for v_item in select * from jsonb_array_elements(p_items) loop
    v_qty := greatest(0,(v_item->>'quantity')::integer);
    if v_qty > 0 then
      select * into v_product from public.products where id=(v_item->>'product_id')::uuid;
      insert into public.order_items (
        order_id, product_id, product_name_snapshot, unit_price_snapshot, quantity
      ) values (v_order,v_product.id,v_product.name,v_product.price,v_qty);
    end if;
  end loop;

  if p_pay_now then
    insert into public.payment_transactions (
      order_id,business_session_id,transaction_type,amount,reason,idempotency_key
    ) values (v_order,p_session_id,'payment',v_subtotal-v_discount,'確認收款',p_idempotency_key);
  end if;

  update public.business_sessions
  set next_order_number=v_next+1, updated_at=now()
  where id=p_session_id;

  insert into public.audit_logs (
    business_session_id, order_id, action, new_value
  ) values (
    p_session_id,v_order,'create_order',
    jsonb_build_object('idempotency_key',p_idempotency_key,'order_number','A'||lpad(v_next::text,3,'0'))
  );
  return v_order;
end $$;
grant execute on function public.create_order(uuid,jsonb,text,boolean,text) to authenticated;

create or replace function public.pay_order(p_order_id uuid,p_idempotency_key text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_order public.orders;
begin
  select * into v_order from public.orders where id=p_order_id for update;
  if not found then raise exception '訂單不存在'; end if;
  if v_order.lifecycle_status <> 'active' then raise exception '訂單已取消或作廟'; end if;
  if v_order.payment_status='paid' then return; end if;
  update public.orders set payment_status='paid',paid_at=now(),updated_at=now(),version=version+1
  where id=p_order_id;
  insert into public.payment_transactions (
    order_id,business_session_id,transaction_type,amount,reason,idempotency_key
  ) values (p_order_id,v_order.business_session_id,'payment',v_order.total_amount,'確認收款',p_idempotency_key)
  on conflict (order_id,idempotency_key) do nothing;
  insert into public.audit_logs (business_session_id,order_id,action,old_value,new_value)
  values (v_order.business_session_id,p_order_id,'pay_order',
    jsonb_build_object('payment_status','unpaid'),jsonb_build_object('payment_status','paid'));
end $$;
grant execute on function public.pay_order(uuid,text) to authenticated;

create or replace function public.cancel_order(p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path = public as $$
declare v_order public.orders;
begin
  select * into v_order from public.orders where id=p_order_id for update;
  if not found then raise exception '訂單不存在'; end if;
  if v_order.lifecycle_status <> 'active' then raise exception '訂單已不是進行中'; end if;
  update public.orders
  set lifecycle_status='cancelled',cancelled_at=now(),updated_at=now(),version=version+1
  where id=p_order_id;
  insert into public.audit_logs (business_session_id,order_id,action,old_value,new_value)
  values (v_order.business_session_id,p_order_id,'cancel_order',
    jsonb_build_object('lifecycle_status','active'),
    jsonb_build_object('lifecycle_status','cancelled','reason',p_reason));
end $$;
grant execute on function public.cancel_order(uuid,text) to authenticated;

create or replace function public.mark_prepared(p_order_id uuid,p_idempotency_key text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_order public.orders;
begin
  select * into v_order from public.orders where id=p_order_id for update;
  if not found then raise exception '訂單不存在'; end if;
  if v_order.lifecycle_status<> 'active' or v_order.payment_status='unpaid'
    then raise exception '訂單未付款或已取消'; end if;
  if v_order.preparation_status='completed' then return; end if;
  update public.orders set preparation_status='completed',prepared_at=now(),updated_at=now(),version=version+1
  where id=p_order_id;
  update public.order_items set prepared_quantity=quantity-ready_stock_quantity-voided_quantity
  where order_id=p_order_id;
  insert into public.audit_logs (business_session_id,order_id,action,new_value)
  values (v_order.business_session_id,p_order_id,'mark_prepared',
    jsonb_build_object('preparation_status','completed','idempotency_key',p_idempotency_key));
end $$;
grant execute on function public.mark_prepared(uuid,text) to authenticated;

create or replace function public.mark_produced(p_order_id uuid,p_idempotency_key text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_order public.orders; v_item public.order_items; v_batch public.sugar_batches;
  v_needed integer; v_before integer; v_used integer;
begin
  select * into v_order from public.orders where id=p_order_id for update;
  if not found then raise exception '訂單不存在'; end if;
  if v_order.lifecycle_status<> 'active' or v_order.payment_status='unpaid'
    then raise exception '訂單未付款或已取消'; end if;
  if v_order.production_status='completed' then return; end if;

  select * into v_batch from public.sugar_batches
  where business_session_id=v_order.business_session_id
  order by batch_number desc limit 1 for update;
  if not found then raise exception '沒有可用糖鍋'; end if;

  select coalesce(sum(quantity-produced_quantity-ready_stock_quantity-voided_quantity),0)
  into v_needed from public.order_items where order_id=p_order_id;
  if v_needed<=0 then
    update public.orders set production_status='completed',completed_at=now(),updated_at=now(),version=version+1 where id=p_order_id;
    return;
  end if;
  if v_batch.remaining_capacity < v_needed then raise exception '糖鍋剩餘容量不足'; end if;

  v_before := v_batch.remaining_capacity;
  for v_item in
    select * from public.order_items
    where order_id=p_order_id
      and quantity-produced_quantity-ready_stock_quantity-voided_quantity>0
  loop
    v_needed := v_item.quantity-v_item.produced_quantity-v_item.ready_stock_quantity-v_item.voided_quantity;
    update public.order_items set produced_quantity=produced_quantity+v_needed,updated_at=now()
    where id=v_item.id;
    insert into public.sugar_usage_logs (
      sugar_batch_id,order_id,order_item_id,operation_type,quantity,
      remaining_before,remaining_after,reason,idempotency_key
    ) values (
      v_batch.id,p_order_id,v_item.id,'production',v_needed,
      v_before,v_before-v_needed,'訂單製作完成',p_idempotency_key||':'||v_item.id
    ) on conflict (sugar_batch_id,idempotency_key) do nothing;
    v_before := v_before-v_needed;
  end loop;

  update public.sugar_batches set used_capacity=used_capacity+(v_before-v_batch.remaining_capacity)*-1,
    remaining_capacity=v_before,updated_at=now(),
    status=case when v_before=0 then 'depleted' when v_before<=5 then 'low' else 'available' end
  where id=v_batch.id;

  update public.orders set production_status='completed',completed_at=now(),updated_at=now(),version=version+1
  where id=p_order_id;
  insert into public.audit_logs (business_session_id,order_id,action,new_value)
  values (v_order.business_session_id,p_order_id,'mark_produced',
    jsonb_build_object('production_status','completed','idempotency_key',p_idempotency_key));
end $$;
grant execute on function public.mark_produced(uuid,text) to authenticated;

create or replace function public.ensure_sugar_batch(p_session_id uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_session public.business_sessions; v_settings public.settings; v_batch uuid; v_num integer;
begin
  select * into v_session from public.business_sessions where id=p_session_id;
  select * into v_settings from public.settings where store_id=v_session.store_id;
  select id into v_batch from public.sugar_batches
  where business_session_id=p_session_id order by batch_number desc limit 1;
  if v_batch is not null then return v_batch; end if;
  select coalesce(max(batch_number),0)+1 into v_num from public.sugar_batches where business_session_id=p_session_id;
  insert into public.sugar_batches (
    business_session_id,batch_number,capacity,used_capacity,remaining_capacity,cooking_duration,status
  ) values (
    p_session_id,v_num,v_settings.sugar_capacity,0,v_settings.sugar_capacity,v_settings.sugar_cooking_minutes,'not_started'
  ) returning id into v_batch;
  return v_batch;
end $$;
grant execute on function public.ensure_sugar_batch(uuid) to authenticated;

create or replace function public.use_ready_stock(
  p_order_item_id uuid,p_quantity integer,p_note text default ''
) returns void language plpgsql security definer set search_path = public as $$
declare v_item public.order_items; v_order public.orders;
begin
  select * into v_item from public.order_items where id=p_order_item_id for update;
  select * into v_order from public.orders where id=v_item.order_id for update;
  if v_order.lifecycle_status<> 'active' or v_order.payment_status='unpaid'
    then raise exception '訂單未付款或已取消'; end if;
  if p_quantity<=0 or v_item.ready_stock_quantity+p_quantity>v_item.quantity
    then raise exception '現貨數量超出訂購數量'; end if;
  update public.order_items
  set ready_stock_quantity=ready_stock_quantity+p_quantity,updated_at=now()
  where id=p_order_item_id;
  update public.orders set version=version+1,updated_at=now() where id=v_order.id;
  insert into public.audit_logs (business_session_id,order_id,action,new_value)
  values (v_order.business_session_id,v_order.id,'use_ready_stock',
    jsonb_build_object('order_item_id',p_order_item_id,'quantity',p_quantity,'note',p_note));
end $$;
grant execute on function public.use_ready_stock(uuid,integer,text) to authenticated;

create or replace function public.collect_order_item(
  p_order_item_id uuid,p_quantity integer,p_source text default 'kitchen'
) returns void language plpgsql security definer set search_path = public as $$
declare v_item public.order_items; v_order public.orders; v_ready integer;
begin
  select * into v_item from public.order_items where id=p_order_item_id for update;
  select * into v_order from public.orders where id=v_item.order_id for update;
  if v_order.lifecycle_status<> 'active' or v_order.payment_status='unpaid'
    then raise exception '訂單未付款或已取消'; end if;
  if p_quantity<=0 or v_item.collected_quantity+p_quantity+v_item.voided_quantity>v_item.quantity
    then raise exception '領取數量超出訂購數量'; end if;
  v_ready := v_item.produced_quantity + v_item.ready_stock_quantity;
  if v_item.collected_quantity+p_quantity>v_ready
    then raise exception '尚未備妥足夠商品'; end if;
  update public.order_items set collected_quantity=collected_quantity+p_quantity,updated_at=now()
  where id=p_order_item_id;
  insert into public.fulfillment_logs (
    order_id,order_item_id,quantity,source,operation_type
  ) values (v_order.id,p_order_item_id,p_quantity,p_source,'collect');

  if (select sum(quantity-collected_quantity-voided_quantity) from public.order_items where order_id=v_order.id)=0 then
    update public.orders set fulfillment_status='fully_collected',fulfilled_at=now(),updated_at=now(),version=version+1
    where id=v_order.id;
  else
    update public.orders set fulfillment_status='partially_collected',updated_at=now(),version=version+1
    where id=v_order.id;
  end if;
  insert into public.audit_logs (business_session_id,order_id,action,new_value)
  values (v_order.business_session_id,v_order.id,'collect_order_item',
    jsonb_build_object('order_item_id',p_order_item_id,'quantity',p_quantity,'source',p_source));
end $$;
grant execute on function public.collect_order_item(uuid,integer,text) to authenticated;

create or replace function public.void_order(p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path = public as $$
declare v_order public.orders;
begin
  select * into v_order from public.orders where id=p_order_id for update;
  if not found then raise exception '訂單不存在'; end if;
  update public.orders set lifecycle_status='voided',voided_at=now(),updated_at=now(),version=version+1
  where id=p_order_id;
  insert into public.audit_logs (business_session_id,order_id,action,new_value)
  values (v_order.business_session_id,p_order_id,'void_order',
    jsonb_build_object('reason',p_reason));
end $$;
grant execute on function public.void_order(uuid,text) to authenticated;

create or replace function public.start_sugar_cooking(p_session_id uuid,p_idempotency_key text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_batch uuid; v_settings public.settings; v_session public.business_sessions;
  v_start timestamptz; v_ready timestamptz;
begin
  select * into v_session from public.business_sessions where id=p_session_id;
  select * into v_settings from public.settings where store_id=v_session.store_id;
  select id into v_batch from public.sugar_batches
  where business_session_id=p_session_id order by batch_number desc limit 1 for update;
  if v_batch is null then v_batch:=public.ensure_sugar_batch(p_session_id); end if;
  select id into v_batch from public.sugar_batches
  where business_session_id=p_session_id order by batch_number desc limit 1 for update;
  if exists (
    select 1 from public.sugar_batches
    where id=v_batch and status='cooking'
  ) then return v_batch; end if;
  if exists (
    select 1 from public.sugar_batches
    where id=v_batch and remaining_capacity>0 and status<> 'depleted'
  ) then raise exception '本鍋仍有糖量，不可開始下一鍋'; end if;

  v_start:=now();
  v_ready:=v_start+(v_settings.sugar_cooking_minutes||' minutes')::interval;
  insert into public.sugar_batches (
    business_session_id,batch_number,capacity,used_capacity,remaining_capacity,
    cooking_duration,cooking_started_at,estimated_ready_at,status
  )
  select p_session_id,coalesce(max(batch_number),0)+1,v_settings.sugar_capacity,0,
    0,v_settings.sugar_cooking_minutes,v_start,v_ready,'cooking'
  from public.sugar_batches where business_session_id=p_session_id
  returning id into v_batch;

  insert into public.audit_logs (business_session_id,action,new_value)
  values (p_session_id,'start_sugar_cooking',
    jsonb_build_object('idempotency_key',p_idempotency_key,'batch_id',v_batch));
  return v_batch;
end $$;
grant execute on function public.start_sugar_cooking(uuid,text) to authenticated;

create or replace function public.confirm_sugar_ready(p_batch_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_batch public.sugar_batches;
begin
  select * into v_batch from public.sugar_batches where id=p_batch_id for update;
  if not found then raise exception '糖鍋不存在'; end if;
  if v_batch.status='available' or v_batch.confirmed_ready_at is not null then return; end if;
  update public.sugar_batches
  set remaining_capacity=capacity,used_capacity=0,confirmed_ready_at=now(),
    status=case when capacity<=5 then 'low' else 'available' end,updated_at=now()
  where id=p_batch_id;
  insert into public.audit_logs (business_session_id,action,new_value)
  values (v_batch.business_session_id,'confirm_sugar_ready',
    jsonb_build_object('batch_id',p_batch_id,'capacity',v_batch.capacity));
end $$;
grant execute on function public.confirm_sugar_ready(uuid) to authenticated;

create or replace function public.adjust_sugar_capacity(
  p_batch_id uuid,p_remaining integer,p_reason text,p_ready_stock_quantity integer default 0
) returns void language plpgsql security definer set search_path = public as $$
declare v_batch public.sugar_batches; v_before integer; v_needed integer;
begin
  select * into v_batch from public.sugar_batches where id=p_batch_id for update;
  if not found then raise exception '糖鍋不存在'; end if;
  v_before:=v_batch.remaining_capacity;
  v_needed:=greatest(0,v_before-p_remaining);
  if p_remaining<0 or p_remaining>v_batch.capacity then raise exception '容量修正超出範圍'; end if;
  update public.sugar_batches
  set remaining_capacity=p_remaining,
    used_capacity=greatest(0,used_capacity+v_needed),
    status=case when p_remaining=0 then 'depleted' when p_remaining<=5 then 'low' else 'available' end,
    updated_at=now()
  where id=p_batch_id;
  insert into public.sugar_usage_logs (
    sugar_batch_id,operation_type,quantity,remaining_before,remaining_after,reason
  ) values (
    p_batch_id,
    case when p_ready_stock_quantity>0 then 'ready_stock' else 'manual_adjust' end,
    p_ready_stock_quantity+v_needed,v_before,p_remaining,p_reason
  );
  insert into public.audit_logs (business_session_id,action,old_value,new_value)
  values (v_batch.business_session_id,'adjust_sugar_capacity',
    jsonb_build_object('remaining',v_before),
    jsonb_build_object('remaining',p_remaining,'reason',p_reason,'ready_stock_quantity',p_ready_stock_quantity));
end $$;
grant execute on function public.adjust_sugar_capacity(uuid,integer,text,integer) to authenticated;
