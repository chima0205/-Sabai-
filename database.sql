-- Sabai database migration
-- Run once in the Supabase SQL Editor.

create extension if not exists pgcrypto;

alter default privileges in schema public revoke execute on functions from public;
revoke execute on all functions in schema public from public,anon,authenticated;

drop function if exists public.pay_order(uuid,text);
drop function if exists public.mark_prepared(uuid,text);
drop function if exists public.mark_produced(uuid,text);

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

create table if not exists public.staff_members (
  store_id uuid not null references public.stores(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null default 'staff' check (role in ('admin','staff')),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  primary key (store_id,user_id)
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
  idempotency_key text unique,
  cancel_reason text not null default '',
  void_reason text not null default '',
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
  waste_quantity integer not null default 0 check (waste_quantity >= 0),
  collected_quantity integer not null default 0 check (collected_quantity >= 0),
  voided_quantity integer not null default 0 check (voided_quantity >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint quantities_not_exceeded check (
    produced_quantity + ready_stock_quantity + voided_quantity <= quantity + waste_quantity
    and collected_quantity + voided_quantity <= quantity
    and collected_quantity <= greatest(0, produced_quantity + ready_stock_quantity - waste_quantity)
    and prepared_quantity <= quantity + waste_quantity
  )
);

create table if not exists public.payment_transactions (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id),
  business_session_id uuid not null references public.business_sessions(id),
  transaction_type text not null check (transaction_type in ('payment','additional_payment','refund')),
  amount integer not null check (amount >= 0),
  reason text not null default '',
  idempotency_key text unique,
  created_at timestamptz not null default now()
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
  constraint batch_capacity check (
    (status in ('cooking','not_started') and used_capacity = 0 and remaining_capacity = 0)
    or (status not in ('cooking','not_started') and used_capacity + remaining_capacity = capacity)
  )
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
  unique(idempotency_key)
);

create table if not exists public.fulfillment_logs (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id),
  order_item_id uuid not null references public.order_items(id),
  quantity integer not null check (quantity > 0),
  source text not null check (source in ('kitchen','ready_stock')),
  operation_type text not null check (operation_type in ('collect','correction')),
  idempotency_key text unique,
  reverses_log_id uuid unique references public.fulfillment_logs(id),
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
  sugar_capacity integer not null default 25 check (sugar_capacity > 0),
  sugar_cooking_minutes integer not null default 15 check (sugar_cooking_minutes > 0),
  production_minutes integer not null default 3 check (production_minutes >= 0),
  sugar_low_threshold integer not null default 5 check (sugar_low_threshold >= 0),
  wait_yellow_threshold integer not null default 10 check (wait_yellow_threshold >= 0),
  wait_red_threshold integer not null default 20 check (wait_red_threshold >= 0),
  pickup_order_cutoff text not null default '18:30',
  pickup_deadline text not null default '19:30',
  wait_time_override integer check (wait_time_override is null or wait_time_override >= 0),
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

create table if not exists public.public_status (
  store_id uuid primary key references public.stores(id) on delete cascade,
  is_open boolean not null default false,
  updated_at timestamptz not null default now()
);

create table if not exists public.expense_categories (
  id uuid primary key default gen_random_uuid(),
  store_id uuid not null references public.stores(id) on delete cascade,
  name text not null,
  display_order integer not null default 0,
  created_at timestamptz not null default now(),
  unique(store_id,name)
);

create table if not exists public.operation_receipts (
  idempotency_key text primary key,
  operation text not null,
  result jsonb not null default '{}'::jsonb,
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
  insert into public.public_status (store_id,is_open)
  values (v_store,false)
  on conflict (store_id) do nothing;
  insert into public.expense_categories (store_id,name,display_order) values
    (v_store,'水果及蜜餞',1),
    (v_store,'砂糖',2),
    (v_store,'竹籤及包裝',3),
    (v_store,'攤位租金',4),
    (v_store,'其他支出',5)
  on conflict (store_id,name) do nothing;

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
create or replace function public.is_staff_for_store(p_store_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public
as $$
  select exists (
    select 1
    from public.staff_members sm
    where sm.store_id = p_store_id
      and sm.user_id = auth.uid()
      and sm.active
  );
$$;

create or replace function public.is_admin_for_store(p_store_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public
as $$
  select exists (
    select 1
    from public.staff_members sm
    where sm.store_id = p_store_id
      and sm.user_id = auth.uid()
      and sm.active
      and sm.role = 'admin'
  );
$$;

create or replace function public.is_staff_for_session(p_session_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public
as $$
  select exists (
    select 1
    from public.business_sessions bs
    join public.staff_members sm on sm.store_id = bs.store_id
    where bs.id = p_session_id
      and sm.user_id = auth.uid()
      and sm.active
  );
$$;

create or replace function public.is_staff_for_order(p_order_id uuid)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public
as $$
  select exists (
    select 1
    from public.orders o
    join public.business_sessions bs on bs.id = o.business_session_id
    join public.staff_members sm on sm.store_id = bs.store_id
    where o.id = p_order_id
      and sm.user_id = auth.uid()
      and sm.active
  );
$$;

alter table public.stores enable row level security;
alter table public.staff_members enable row level security;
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
alter table public.public_status enable row level security;
alter table public.expense_categories enable row level security;
alter table public.operation_receipts enable row level security;

drop policy if exists staff_self_read on public.staff_members;
create policy staff_self_read on public.staff_members for select to authenticated
using (user_id = auth.uid() or public.is_admin_for_store(store_id));

drop policy if exists store_staff_access on public.stores;
create policy store_staff_access on public.stores for all to authenticated
using (public.is_staff_for_store(id)) with check (public.is_staff_for_store(id));

drop policy if exists sessions_staff_access on public.business_sessions;
create policy sessions_staff_access on public.business_sessions for select to authenticated
using (public.is_staff_for_store(store_id));

drop policy if exists products_staff_access on public.products;
create policy products_staff_access on public.products for all to authenticated
using (public.is_staff_for_store(store_id)) with check (public.is_staff_for_store(store_id));

drop policy if exists discounts_staff_access on public.discount_rules;
create policy discounts_staff_access on public.discount_rules for all to authenticated
using (public.is_staff_for_store(store_id)) with check (public.is_staff_for_store(store_id));

drop policy if exists orders_staff_access on public.orders;
create policy orders_staff_access on public.orders for select to authenticated
using (public.is_staff_for_session(business_session_id));

drop policy if exists items_staff_access on public.order_items;
create policy items_staff_access on public.order_items for select to authenticated
using (public.is_staff_for_order(order_id));

drop policy if exists payments_staff_access on public.payment_transactions;
create policy payments_staff_access on public.payment_transactions for select to authenticated
using (public.is_staff_for_session(business_session_id));

drop policy if exists batches_staff_access on public.sugar_batches;
create policy batches_staff_access on public.sugar_batches for select to authenticated
using (public.is_staff_for_session(business_session_id));

drop policy if exists sugar_logs_staff_access on public.sugar_usage_logs;
create policy sugar_logs_staff_access on public.sugar_usage_logs for select to authenticated
using (exists(select 1 from public.sugar_batches b where b.id=sugar_batch_id and public.is_staff_for_session(b.business_session_id)));

drop policy if exists fulfillment_staff_access on public.fulfillment_logs;
create policy fulfillment_staff_access on public.fulfillment_logs for select to authenticated
using (public.is_staff_for_order(order_id));

drop policy if exists expenses_staff_access on public.expense_items;
create policy expenses_staff_access on public.expense_items for all to authenticated
using (public.is_staff_for_session(business_session_id)) with check (public.is_staff_for_session(business_session_id));

drop policy if exists settlements_staff_access on public.settlements;
create policy settlements_staff_access on public.settlements for all to authenticated
using (public.is_staff_for_session(business_session_id)) with check (public.is_staff_for_session(business_session_id));

drop policy if exists settings_staff_access on public.settings;
create policy settings_staff_access on public.settings for all to authenticated
using (public.is_staff_for_store(store_id)) with check (public.is_staff_for_store(store_id));

drop policy if exists audit_staff_access on public.audit_logs;
create policy audit_staff_access on public.audit_logs for select to authenticated
using (business_session_id is null or public.is_staff_for_session(business_session_id));

drop policy if exists public_status_read on public.public_status;
create policy public_status_read on public.public_status for select to anon, authenticated using (true);

drop policy if exists expense_categories_staff_access on public.expense_categories;
create policy expense_categories_staff_access on public.expense_categories for all to authenticated
using (public.is_staff_for_store(store_id)) with check (public.is_staff_for_store(store_id));

alter table public.public_status force row level security;
alter table public.operation_receipts enable row level security;

create or replace function public.get_public_store()
returns jsonb language sql stable security definer set search_path = pg_catalog, public as $$
  select jsonb_build_object(
    'name', coalesce(name, '撒麥 Sabai'),
    'slogan', coalesce(slogan, ''),
    'logo_url', logo_url,
    'theme', theme
  ) from public.stores order by created_at limit 1;
$$;

create or replace function public.get_public_tracking()
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public as $$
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

create or replace function public.open_business_session(p_store_id uuid default null)
returns uuid language plpgsql security definer set search_path = pg_catalog, public as $$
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

create or replace function public.close_business_session(p_session_id uuid)
returns void language plpgsql security definer set search_path = pg_catalog, public as $$
begin
  update public.business_sessions
  set status = 'closed', public_tracking_enabled = false, closed_at = now(), updated_at = now()
  where id = p_session_id;
  insert into public.audit_logs (business_session_id, action, new_value)
  values (p_session_id, 'close_business', jsonb_build_object('closed_at', now()));
end $$;

create or replace function public.reopen_business_session(p_session_id uuid)
returns void language plpgsql security definer set search_path = pg_catalog, public as $$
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

create or replace function public.calculate_discount(p_quantity integer)
returns integer language plpgsql stable security definer set search_path = pg_catalog, public as $$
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

create or replace function public.create_order(
  p_session_id uuid,
  p_items jsonb,
  p_note text default '',
  p_pay_now boolean default false,
  p_idempotency_key text default null
)
returns uuid language plpgsql security definer set search_path = pg_catalog, public as $$
declare
  v_session public.business_sessions;
  v_existing_session_id uuid;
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

create or replace function public.pay_order(p_order_id uuid,p_idempotency_key text default null)
returns void language plpgsql security definer set search_path = pg_catalog, public as $$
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

create or replace function public.cancel_order(p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path = pg_catalog, public as $$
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

create or replace function public.mark_prepared(p_order_id uuid,p_idempotency_key text default null)
returns void language plpgsql security definer set search_path = pg_catalog, public as $$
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

create or replace function public.mark_produced(p_order_id uuid,p_idempotency_key text default null)
returns void language plpgsql security definer set search_path = pg_catalog, public as $$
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

create or replace function public.ensure_sugar_batch(p_session_id uuid)
returns uuid language plpgsql security definer set search_path = pg_catalog, public as $$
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

create or replace function public.calculate_discount(p_quantity integer,p_store_id uuid)
returns integer
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $$
declare
  v_dp integer[];
  v_rule record;
  i integer;
begin
  if p_quantity<0 or p_quantity>10000 then raise exception '購買數量超出允許範圍'; end if;
  v_dp:=array_fill(0,ARRAY[p_quantity+1]);
  for v_rule in
    select required_quantity,discount_amount
    from public.discount_rules
    where store_id=p_store_id and is_active
    order by required_quantity,discount_amount desc
  loop
    for i in v_rule.required_quantity..p_quantity loop
      v_dp[i+1]:=greatest(v_dp[i+1],v_dp[i-v_rule.required_quantity+1]+v_rule.discount_amount);
    end loop;
  end loop;
  return v_dp[p_quantity+1];
end $$;

create or replace function public.create_order(
  p_session_id uuid,
  p_items jsonb,
  p_note text default '',
  p_pay_now boolean default false,
  p_idempotency_key text default null
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_session public.business_sessions;
  v_existing_session_id uuid;
  v_product public.products;
  v_order_id uuid;
  v_order_number text;
  v_subtotal integer:=0;
  v_quantity integer:=0;
  v_discount integer;
  v_line record;
begin
  if auth.uid() is null or p_idempotency_key is null or length(trim(p_idempotency_key))<16 then
    raise exception '請使用已登入工作人員及有效的冪等識別碼';
  end if;
  select * into v_session from public.business_sessions where id=p_session_id for update;
  if not found or not public.is_staff_for_store(v_session.store_id) then
    raise exception '工作人員權限不足或營業日不存在';
  end if;
  if v_session.status<>'open' then raise exception '營業已關閉，無法新增訂單'; end if;

  select id,business_session_id into v_order_id,v_existing_session_id
  from public.orders where idempotency_key=p_idempotency_key;
  if v_order_id is not null then
    if v_existing_session_id<>p_session_id then raise exception '冪等識別碼已用於其他營業日'; end if;
    return v_order_id;
  end if;
  if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 then
    raise exception '購物車不可為空';
  end if;

  for v_line in
    select product_id,quantity
    from jsonb_to_recordset(p_items) as x(product_id uuid,quantity integer)
  loop
    if v_line.product_id is null or v_line.quantity is null or v_line.quantity<=0 then
      raise exception '商品或數量無效';
    end if;
    select * into v_product from public.products
    where id=v_line.product_id and store_id=v_session.store_id
    for share;
    if not found or not v_product.is_active or v_product.is_sold_out then
      raise exception '商品不存在、已下架或售完';
    end if;
    v_subtotal:=v_subtotal+v_product.price*v_line.quantity;
    v_quantity:=v_quantity+v_line.quantity;
  end loop;
  if v_quantity=0 then raise exception '購物車不可為空'; end if;
  v_discount:=least(v_subtotal,public.calculate_discount(v_quantity,v_session.store_id));
  if v_session.next_order_number>2147483646 then raise exception '今日訂單序號已達資料庫上限'; end if;
  v_order_number:='A'||case when v_session.next_order_number<1000
    then lpad(v_session.next_order_number::text,3,'0') else v_session.next_order_number::text end;

  insert into public.orders(
    business_session_id,order_number,subtotal,discount_amount,total_amount,discount_snapshot,
    payment_status,note,paid_at,idempotency_key
  ) values(
    p_session_id,v_order_number,v_subtotal,v_discount,v_subtotal-v_discount,
    coalesce((select jsonb_agg(jsonb_build_object('required_quantity',required_quantity,'discount_amount',discount_amount))
      from public.discount_rules where store_id=v_session.store_id and is_active),'[]'::jsonb),
    case when p_pay_now then 'paid' else 'unpaid' end,
    coalesce(p_note,''),case when p_pay_now then now() else null end,p_idempotency_key
  ) returning id into v_order_id;

  for v_line in
    select product_id,quantity
    from jsonb_to_recordset(p_items) as x(product_id uuid,quantity integer)
  loop
    select * into v_product from public.products where id=v_line.product_id;
    insert into public.order_items(order_id,product_id,product_name_snapshot,unit_price_snapshot,quantity)
    values(v_order_id,v_product.id,v_product.name,v_product.price,v_line.quantity);
  end loop;

  if p_pay_now then
    insert into public.payment_transactions(
      order_id,business_session_id,transaction_type,amount,reason,idempotency_key
    ) values(v_order_id,p_session_id,'payment',v_subtotal-v_discount,'現金收款',p_idempotency_key||':initial-payment');
  end if;
  update public.business_sessions
  set next_order_number=next_order_number+1,updated_at=now()
  where id=p_session_id;
  insert into public.audit_logs(business_session_id,order_id,action,new_value)
  values(p_session_id,v_order_id,'create_order',jsonb_build_object(
    'order_number',v_order_number,'idempotency_key',p_idempotency_key,
    'subtotal',v_subtotal,'discount',v_discount,'total',v_subtotal-v_discount
  ));
  return v_order_id;
exception
  when unique_violation then
    select id into v_order_id from public.orders where idempotency_key=p_idempotency_key;
    if v_order_id is not null then return v_order_id; end if;
    raise;
end $$;

create or replace function public.refresh_payment_status(p_order_id uuid)
returns text
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_total integer;
  v_paid integer;
  v_count integer;
  v_current_status text;
  v_status text;
begin
  select total_amount,payment_status into v_total,v_current_status
  from public.orders where id=p_order_id;
  select count(*) into v_count from public.payment_transactions where order_id=p_order_id;
  select coalesce(sum(case when transaction_type in ('payment','additional_payment')
    then amount else -amount end),0)
  into v_paid from public.payment_transactions where order_id=p_order_id;
  v_status:=case
    when v_count=0 and v_current_status='unpaid' then 'unpaid'
    when v_paid<v_total then 'balance_due'
    when v_paid>v_total then 'partially_refunded'
    when v_paid=0 and v_total=0 then 'refunded'
    else 'paid'
  end;
  update public.orders set payment_status=v_status,updated_at=now()
  where id=p_order_id;
  return v_status;
end $$;

drop function if exists public.pay_order(uuid,text);
create or replace function public.pay_order(p_order_id uuid,p_idempotency_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_order public.orders;
  v_receipt jsonb;
  v_net_paid integer;
  v_due integer;
begin
  if auth.uid() is null or p_idempotency_key is null then raise exception '登入及冪等識別碼為必要欄位'; end if;
  select * into v_order from public.orders where id=p_order_id;
  if not found or not public.is_staff_for_session(v_order.business_session_id) then raise exception '工作人員權限不足或訂單不存在'; end if;
  perform 1 from public.business_sessions where id=v_order.business_session_id for update;
  select * into v_order from public.orders where id=p_order_id for update;
  select result into v_receipt from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_receipt is not null then return v_receipt; end if;
  if v_order.lifecycle_status<>'active' then raise exception '訂單已取消或作廢'; end if;
  if v_order.payment_status='paid' then
    v_receipt:=jsonb_build_object('payment_status','paid','order_id',p_order_id,'replayed',true);
  else
    if exists(select 1 from public.payment_transactions where idempotency_key=p_idempotency_key) then
      raise exception '冪等識別碼已被使用';
    end if;
    select coalesce(sum(case when transaction_type in ('payment','additional_payment') then amount else -amount end),0)
    into v_net_paid from public.payment_transactions where order_id=p_order_id;
    v_due:=v_order.total_amount-v_net_paid;
    if v_due<=0 then raise exception '訂單沒有尚待收款金額'; end if;
    insert into public.payment_transactions(order_id,business_session_id,transaction_type,amount,reason,idempotency_key)
    values(p_order_id,v_order.business_session_id,
      case when v_net_paid=0 then 'payment' else 'additional_payment' end,
      v_due,'現金收款',p_idempotency_key);
    v_receipt:=jsonb_build_object('payment_status',public.refresh_payment_status(p_order_id),'order_id',p_order_id);
    update public.orders set paid_at=coalesce(paid_at,now()),version=version+1 where id=p_order_id;
  end if;
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'pay_order',v_receipt);
  insert into public.audit_logs(business_session_id,order_id,action,new_value)
  values(v_order.business_session_id,p_order_id,'pay_order',v_receipt);
  return v_receipt;
end $$;

create or replace function public.update_order(
  p_order_id uuid,
  p_expected_version integer,
  p_items jsonb,
  p_note text,
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_order public.orders;
  v_session public.business_sessions;
  v_item public.order_items;
  v_product public.products;
  v_line record;
  v_qty integer;
  v_subtotal integer:=0;
  v_quantity integer:=0;
  v_discount integer;
  v_total integer;
  v_net_paid integer;
  v_result jsonb;
  v_existing_result jsonb;
begin
  if auth.uid() is null or p_idempotency_key is null then raise exception '登入及冪等識別碼為必要欄位'; end if;
  select * into v_order from public.orders where id=p_order_id;
  if not found or not public.is_staff_for_session(v_order.business_session_id) then raise exception '工作人員權限不足或訂單不存在'; end if;
  perform 1 from public.business_sessions where id=v_order.business_session_id for update;
  select * into v_order from public.orders where id=p_order_id for update;
  select result into v_existing_result from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing_result is not null then return v_existing_result; end if;
  if v_order.version<>p_expected_version then raise exception using message='訂單已被其他裝置更新，請重新載入',errcode='40001'; end if;
  if v_order.lifecycle_status<>'active' then raise exception '已取消或作廢訂單不可修改'; end if;
  select * into v_session from public.business_sessions where id=v_order.business_session_id;
  if jsonb_typeof(p_items)<>'array' then raise exception '商品明細格式錯誤'; end if;

  for v_item in select * from public.order_items where order_id=p_order_id for update loop
    select x.product_id,x.quantity
    into v_line
    from jsonb_to_recordset(p_items) as x(order_item_id uuid,product_id uuid,quantity integer)
    where x.order_item_id=v_item.id;
    if found then
      v_qty:=coalesce(v_line.quantity,0);
    else
      v_qty:=0;
    end if;
    if v_qty<0 or v_qty<v_item.collected_quantity then raise exception '修改數量不可低於已領取數量'; end if;
    if v_line.product_id is not null and v_line.product_id<>v_item.product_id then
      select * into v_product from public.products
      where id=v_line.product_id and store_id=v_session.store_id and is_active
      for share;
      if not found then raise exception '新增商品不存在或已下架'; end if;
      update public.order_items
      set product_id=v_product.id,product_name_snapshot=v_product.name,unit_price_snapshot=v_product.price
      where id=v_item.id;
      v_item.product_id:=v_product.id;
      v_item.product_name_snapshot:=v_product.name;
      v_item.unit_price_snapshot:=v_product.price;
    end if;
    if v_qty<v_item.produced_quantity+v_item.ready_stock_quantity then
      update public.order_items set waste_quantity=v_item.produced_quantity+v_item.ready_stock_quantity-v_qty
      where id=v_item.id;
    else
      update public.order_items set waste_quantity=0 where id=v_item.id;
    end if;
    update public.order_items
    set quantity=v_qty,prepared_quantity=least(prepared_quantity,greatest(0,v_qty-ready_stock_quantity-voided_quantity)),
      updated_at=now()
    where id=v_item.id;
    v_subtotal:=v_subtotal+v_qty*v_item.unit_price_snapshot;
    v_quantity:=v_quantity+v_qty;
  end loop;

  for v_line in
    select product_id,quantity,order_item_id
    from jsonb_to_recordset(p_items) as x(product_id uuid,quantity integer,order_item_id uuid)
    where order_item_id is null and coalesce(quantity,0)>0
  loop
    if v_line.quantity<=0 then raise exception '商品數量無效'; end if;
    select * into v_product from public.products
    where id=v_line.product_id and store_id=v_session.store_id and is_active
    for share;
    if not found then raise exception '新增商品不存在或已下架'; end if;
    insert into public.order_items(order_id,product_id,product_name_snapshot,unit_price_snapshot,quantity)
    values(p_order_id,v_product.id,v_product.name,v_product.price,v_line.quantity);
    v_subtotal:=v_subtotal+v_line.quantity*v_product.price;
    v_quantity:=v_quantity+v_line.quantity;
  end loop;
  if v_quantity=0 then raise exception '訂單至少保留一串商品'; end if;
  v_discount:=least(v_subtotal,public.calculate_discount(v_quantity,v_session.store_id));
  v_total:=v_subtotal-v_discount;
  select coalesce(sum(case when transaction_type in ('payment','additional_payment') then amount else -amount end),0)
  into v_net_paid from public.payment_transactions where order_id=p_order_id;

  update public.orders
  set subtotal=v_subtotal,discount_amount=v_discount,total_amount=v_total,
    discount_snapshot=coalesce((select jsonb_agg(jsonb_build_object('required_quantity',required_quantity,'discount_amount',discount_amount))
      from public.discount_rules where store_id=v_session.store_id and is_active),'[]'::jsonb),
    note=coalesce(p_note,''),version=version+1,updated_at=now(),
    preparation_status=case when exists(
      select 1 from public.order_items i where i.order_id=p_order_id
       and i.quantity-i.produced_quantity-i.ready_stock_quantity-i.voided_quantity>i.prepared_quantity
    ) then 'pending' else preparation_status end
  where id=p_order_id;
  perform public.refresh_payment_status(p_order_id);
  v_result:=jsonb_build_object(
    'order_id',p_order_id,'version',v_order.version+1,'subtotal',v_subtotal,'discount',v_discount,
    'total',v_total,'net_paid',v_net_paid,'adjustment',v_total-v_net_paid,
    'adjustment_type',case when v_total>v_net_paid then 'additional_payment' when v_total<v_net_paid then 'refund' else null end
  );
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'update_order',v_result);
  insert into public.audit_logs(business_session_id,order_id,action,old_value,new_value)
  values(v_order.business_session_id,p_order_id,'update_order',
    jsonb_build_object('version',v_order.version,'subtotal',v_order.subtotal,'total',v_order.total_amount),
    v_result||jsonb_build_object('items',p_items,'note',p_note));
  return v_result;
end $$;

create or replace function public.record_cash_adjustment(
  p_order_id uuid,
  p_transaction_type text,
  p_amount integer,
  p_reason text,
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_order public.orders;
  v_net_paid integer;
  v_result jsonb;
  v_existing jsonb;
begin
  if auth.uid() is null or p_idempotency_key is null or p_amount<=0 then
    raise exception '登入、正數金額及冪等識別碼為必要欄位';
  end if;
  select * into v_order from public.orders where id=p_order_id;
  if not found or not public.is_staff_for_session(v_order.business_session_id) then raise exception '工作人員權限不足或訂單不存在'; end if;
  perform 1 from public.business_sessions where id=v_order.business_session_id for update;
  select * into v_order from public.orders where id=p_order_id for update;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;
  if p_transaction_type not in ('additional_payment','refund') then raise exception '不支援的現金交易類型'; end if;
  if v_order.lifecycle_status<>'active' then raise exception '取消或作廢訂單須使用取消退款流程'; end if;
  select coalesce(sum(case when transaction_type in ('payment','additional_payment') then amount else -amount end),0)
  into v_net_paid from public.payment_transactions where order_id=p_order_id;

  if p_transaction_type='additional_payment' and p_amount>greatest(0,v_order.total_amount-v_net_paid) then
    raise exception '補收金額超過目前應收差額';
  end if;
  if p_transaction_type='refund' and p_amount>v_net_paid then
    raise exception '退款金額不可超過實際已收淨額';
  end if;
  insert into public.payment_transactions(order_id,business_session_id,transaction_type,amount,reason,idempotency_key)
  values(p_order_id,v_order.business_session_id,p_transaction_type,p_amount,coalesce(p_reason,''),p_idempotency_key);
  v_result:=jsonb_build_object('order_id',p_order_id,'amount',p_amount,
    'payment_status',public.refresh_payment_status(p_order_id));
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'record_cash_adjustment',v_result);
  insert into public.audit_logs(business_session_id,order_id,action,old_value,new_value)
  values(v_order.business_session_id,p_order_id,'record_cash_adjustment',
    jsonb_build_object('net_paid',v_net_paid),v_result||jsonb_build_object('reason',p_reason));
  return v_result;
end $$;

create or replace function public.cancel_order(
  p_order_id uuid,
  p_reason text,
  p_refund_amount integer,
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_order public.orders;
  v_item public.order_items;
  v_net_paid integer;
  v_result jsonb;
  v_existing jsonb;
begin
  if auth.uid() is null or p_idempotency_key is null or p_refund_amount<0 then
    raise exception '取消原因、退款金額及冪等識別碼無效';
  end if;
  select * into v_order from public.orders where id=p_order_id;
  if not found or not public.is_staff_for_session(v_order.business_session_id) then raise exception '工作人員權限不足或訂單不存在'; end if;
  perform 1 from public.business_sessions where id=v_order.business_session_id for update;
  select * into v_order from public.orders where id=p_order_id for update;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;
  if v_order.lifecycle_status<>'active' then raise exception '訂單已取消或作廢'; end if;
  select coalesce(sum(case when transaction_type in ('payment','additional_payment') then amount else -amount end),0)
  into v_net_paid from public.payment_transactions where order_id=p_order_id;
  if p_refund_amount>v_net_paid then raise exception '退款不可超過實際已收淨額'; end if;

  for v_item in select * from public.order_items where order_id=p_order_id for update loop
    update public.order_items
    set waste_quantity=greatest(waste_quantity,produced_quantity+ready_stock_quantity-collected_quantity),
        voided_quantity=quantity-collected_quantity,
        updated_at=now()
    where id=v_item.id;
  end loop;
  update public.orders
  set lifecycle_status='cancelled',cancelled_at=now(),cancel_reason=coalesce(p_reason,''),
      version=version+1,updated_at=now()
  where id=p_order_id;
  if p_refund_amount>0 then
    insert into public.payment_transactions(order_id,business_session_id,transaction_type,amount,reason,idempotency_key)
    values(p_order_id,v_order.business_session_id,'refund',p_refund_amount,coalesce(p_reason,'取消退款'),p_idempotency_key||':refund');
  end if;
  perform public.refresh_payment_status(p_order_id);
  v_result:=jsonb_build_object('order_id',p_order_id,'status','cancelled','refund_amount',p_refund_amount);
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'cancel_order',v_result);
  insert into public.audit_logs(business_session_id,order_id,action,old_value,new_value)
  values(v_order.business_session_id,p_order_id,'cancel_order',
    jsonb_build_object('lifecycle_status',v_order.lifecycle_status,'net_paid',v_net_paid),
    v_result||jsonb_build_object('reason',p_reason));
  return v_result;
end $$;

create or replace function public.void_order(
  p_order_id uuid,
  p_reason text,
  p_refund_amount integer,
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_order public.orders;
  v_item public.order_items;
  v_net_paid integer;
  v_result jsonb;
  v_existing jsonb;
begin
  if auth.uid() is null or p_idempotency_key is null or p_refund_amount<0 then raise exception '作廢參數無效'; end if;
  select * into v_order from public.orders where id=p_order_id;
  if not found or not public.is_staff_for_session(v_order.business_session_id) then raise exception '工作人員權限不足或訂單不存在'; end if;
  perform 1 from public.business_sessions where id=v_order.business_session_id for update;
  select * into v_order from public.orders where id=p_order_id for update;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;
  if v_order.lifecycle_status<>'active' then raise exception '訂單已取消或作廢'; end if;
  select coalesce(sum(case when transaction_type in ('payment','additional_payment') then amount else -amount end),0)
  into v_net_paid from public.payment_transactions where order_id=p_order_id;
  if p_refund_amount>v_net_paid then raise exception '退款不可超過實際已收淨額'; end if;
  for v_item in select * from public.order_items where order_id=p_order_id for update loop
    update public.order_items
    set waste_quantity=greatest(waste_quantity,produced_quantity+ready_stock_quantity-collected_quantity),
        voided_quantity=quantity-collected_quantity,updated_at=now()
    where id=v_item.id;
  end loop;
  update public.orders
  set lifecycle_status='voided',voided_at=now(),void_reason=coalesce(p_reason,''),
      version=version+1,updated_at=now()
  where id=p_order_id;
  if p_refund_amount>0 then
    insert into public.payment_transactions(order_id,business_session_id,transaction_type,amount,reason,idempotency_key)
    values(p_order_id,v_order.business_session_id,'refund',p_refund_amount,coalesce(p_reason,'逾時作廢退款'),p_idempotency_key||':refund');
  end if;
  perform public.refresh_payment_status(p_order_id);
  v_result:=jsonb_build_object('order_id',p_order_id,'status','voided','refund_amount',p_refund_amount);
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'void_order',v_result);
  insert into public.audit_logs(business_session_id,order_id,action,old_value,new_value)
  values(v_order.business_session_id,p_order_id,'void_order',
    jsonb_build_object('lifecycle_status',v_order.lifecycle_status,'net_paid',v_net_paid),
    v_result||jsonb_build_object('reason',p_reason));
  return v_result;
end $$;

create or replace function public.mark_orders_prepared(
  p_order_ids uuid[],
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_first public.orders;
  v_order public.orders;
  v_item public.order_items;
  v_session_id uuid;
  v_result jsonb;
  v_existing jsonb;
  v_done uuid[]:='{}';
begin
  if auth.uid() is null or p_idempotency_key is null or coalesce(array_length(p_order_ids,1),0)=0 then
    raise exception '登入、訂單及冪等識別碼為必要欄位';
  end if;
  select * into v_first from public.orders where id=p_order_ids[1];
  if not found or not public.is_staff_for_session(v_first.business_session_id) then raise exception '工作人員權限不足或訂單不存在'; end if;
  v_session_id:=v_first.business_session_id;
  perform 1 from public.business_sessions where id=v_session_id for update;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;

  if exists(select 1 from public.orders where id=any(p_order_ids) and business_session_id<>v_session_id) then
    raise exception '批次訂單必須屬於同一營業日';
  end if;
  for v_order in select * from public.orders
    where id=any(p_order_ids)
    order by substring(order_number from 2)::bigint
    for update
  loop
    if v_order.payment_status not in ('paid','partially_refunded')
      or v_order.lifecycle_status<>'active' then
      raise exception '未付款、待補款、已取消或已作廢訂單不可備料';
    end if;
    for v_item in select * from public.order_items where order_id=v_order.id for update loop
      update public.order_items
      set prepared_quantity=greatest(0,quantity-produced_quantity-ready_stock_quantity-voided_quantity),
          updated_at=now()
      where id=v_item.id;
    end loop;
    update public.orders
    set preparation_status='completed',prepared_at=now(),version=version+1,updated_at=now()
    where id=v_order.id;
    v_done:=array_append(v_done,v_order.id);
  end loop;
  v_result:=jsonb_build_object('prepared_order_ids',v_done);
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'mark_orders_prepared',v_result);
  insert into public.audit_logs(business_session_id,action,new_value)
  values(v_session_id,'mark_orders_prepared',v_result);
  return v_result;
end $$;

drop function if exists public.mark_prepared(uuid,text);
create or replace function public.mark_prepared(p_order_id uuid,p_idempotency_key text default null)
returns jsonb
language sql
security definer
set search_path = pg_catalog, public
as $$
  select public.mark_orders_prepared(array[p_order_id],p_idempotency_key)
$$;

create or replace function public.mark_orders_produced(
  p_order_ids uuid[],
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_first public.orders;
  v_order public.orders;
  v_item public.order_items;
  v_batch public.sugar_batches;
  v_session public.business_sessions;
  v_session_id uuid;
  v_remaining integer;
  v_take integer;
  v_before integer;
  v_total_requested integer:=0;
  v_total_produced integer:=0;
  v_order_produced integer;
  v_result jsonb;
  v_existing jsonb;
  v_results jsonb:='[]'::jsonb;
  v_item_key text;
  v_low_threshold integer;
begin
  if auth.uid() is null or p_idempotency_key is null or coalesce(array_length(p_order_ids,1),0)=0 then
    raise exception '登入、訂單及冪等識別碼為必要欄位';
  end if;
  select * into v_first from public.orders where id=p_order_ids[1];
  if not found or not public.is_staff_for_session(v_first.business_session_id) then raise exception '工作人員權限不足或訂單不存在'; end if;
  v_session_id:=v_first.business_session_id;
  perform 1 from public.business_sessions where id=v_session_id for update;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;
  if exists(select 1 from public.orders where id=any(p_order_ids) and business_session_id<>v_session_id) then
    raise exception '批次訂單必須屬於同一營業日';
  end if;
  select * into v_session from public.business_sessions where id=v_session_id;
  select sugar_low_threshold into v_low_threshold from public.settings where store_id=v_session.store_id;

  for v_order in select * from public.orders
    where id=any(p_order_ids)
    order by substring(order_number from 2)::bigint
    for update
  loop
    if v_order.payment_status not in ('paid','partially_refunded')
      or v_order.lifecycle_status<>'active' then
      raise exception '未付款、待補款、已取消或已作廢訂單不可製作';
    end if;
    if v_order.preparation_status<>'completed' then raise exception '必須先完成備料才能製作'; end if;
    for v_item in select * from public.order_items where order_id=v_order.id for update loop
      v_total_requested:=v_total_requested+greatest(0,v_item.quantity-v_item.produced_quantity-v_item.ready_stock_quantity-v_item.voided_quantity);
    end loop;
  end loop;

  for v_order in select * from public.orders
    where id=any(p_order_ids)
    order by substring(order_number from 2)::bigint
  loop
    v_order_produced:=0;
    for v_item in select * from public.order_items where order_id=v_order.id order by created_at for update loop
      v_remaining:=greatest(0,v_item.quantity-v_item.produced_quantity-v_item.ready_stock_quantity-v_item.voided_quantity);
      if v_remaining=0 then continue; end if;
      if v_item.prepared_quantity<v_item.produced_quantity+v_remaining then
        raise exception '備料數量不足，請重新完成備料';
      end if;
      while v_remaining>0 loop
        select * into v_batch
        from public.sugar_batches
        where business_session_id=v_session_id
          and status in ('available','low') and remaining_capacity>0
        order by batch_number
        limit 1
        for update;
        if not found then exit; end if;
        v_before:=v_batch.remaining_capacity;
        v_take:=least(v_remaining,v_before);
        v_item_key:=p_idempotency_key||':'||v_order.id||':'||v_item.id||':'||v_batch.id;
        update public.order_items
        set produced_quantity=produced_quantity+v_take,updated_at=now()
        where id=v_item.id;
        update public.sugar_batches
        set used_capacity=used_capacity+v_take,
            remaining_capacity=remaining_capacity-v_take,
            status=case when remaining_capacity-v_take=0 then 'depleted'
              when remaining_capacity-v_take<=v_low_threshold then 'low' else 'available' end,
            updated_at=now()
        where id=v_batch.id;
        insert into public.sugar_usage_logs(
          sugar_batch_id,order_id,order_item_id,operation_type,quantity,
          remaining_before,remaining_after,reason,idempotency_key
        ) values(v_batch.id,v_order.id,v_item.id,'production',v_take,v_before,v_before-v_take,
          '訂單製作',v_item_key);
        v_remaining:=v_remaining-v_take;
        v_order_produced:=v_order_produced+v_take;
        v_total_produced:=v_total_produced+v_take;
      end loop;
    end loop;
    if not exists(
      select 1 from public.order_items
      where order_id=v_order.id and quantity-produced_quantity-ready_stock_quantity-voided_quantity>0
    ) then
      update public.orders set production_status='completed',completed_at=now(),version=version+1,updated_at=now()
      where id=v_order.id;
    end if;
    v_results:=v_results||jsonb_build_array(jsonb_build_object(
      'order_id',v_order.id,'order_number',v_order.order_number,'produced',v_order_produced,
      'remaining',(select coalesce(sum(greatest(0,quantity-produced_quantity-ready_stock_quantity-voided_quantity)),0)
        from public.order_items where order_id=v_order.id),
      'production_status',(select production_status from public.orders where id=v_order.id)
    ));
  end loop;
  v_result:=jsonb_build_object('orders',v_results,'produced',v_total_produced,'requested',v_total_requested,
    'capacity_shortfall',greatest(0,v_total_requested-v_total_produced));
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'mark_orders_produced',v_result);
  insert into public.audit_logs(business_session_id,action,new_value)
  values(v_session_id,'mark_orders_produced',v_result);
  return v_result;
end $$;

drop function if exists public.mark_produced(uuid,text);
create or replace function public.mark_produced(p_order_id uuid,p_idempotency_key text default null)
returns jsonb
language sql
security definer
set search_path = pg_catalog, public
as $$
  select public.mark_orders_produced(array[p_order_id],p_idempotency_key)
$$;

create or replace function public.use_ready_stock(
  p_order_item_id uuid,p_quantity integer,p_note text,p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_item public.order_items;
  v_order public.orders;
  v_result jsonb;
  v_existing jsonb;
begin
  if auth.uid() is null or p_idempotency_key is null or p_quantity<=0 then raise exception '現貨參數無效'; end if;
  select * into v_item from public.order_items where id=p_order_item_id;
  if not found or not public.is_staff_for_order(v_item.order_id) then raise exception '工作人員權限不足或商品不存在'; end if;
  select * into v_order from public.orders where id=v_item.order_id;
  perform 1 from public.business_sessions where id=v_order.business_session_id for update;
  select * into v_order from public.orders where id=v_item.order_id for update;
  select * into v_item from public.order_items where id=p_order_item_id for update;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;
  if v_order.payment_status not in ('paid','partially_refunded') or v_order.lifecycle_status<>'active' then
    raise exception '訂單未付款或已取消';
  end if;
  if p_quantity>v_item.quantity-v_item.produced_quantity-v_item.ready_stock_quantity-v_item.voided_quantity then
    raise exception '現貨數量超出尚需製作數量';
  end if;
  update public.order_items
  set ready_stock_quantity=ready_stock_quantity+p_quantity,updated_at=now()
  where id=p_order_item_id;
  if not exists(select 1 from public.order_items where order_id=v_order.id and quantity-produced_quantity-ready_stock_quantity-voided_quantity>0) then
    update public.orders set production_status='completed',completed_at=coalesce(completed_at,now()),
      preparation_status='completed',prepared_at=coalesce(prepared_at,now()),
      version=version+1,updated_at=now()
    where id=v_order.id;
  else
    update public.orders set version=version+1,updated_at=now() where id=v_order.id;
  end if;
  v_result:=jsonb_build_object('order_id',v_order.id,'item_id',p_order_item_id,'quantity',p_quantity,'source','ready_stock');
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'use_ready_stock',v_result);
  insert into public.audit_logs(business_session_id,order_id,action,new_value)
  values(v_order.business_session_id,v_order.id,'use_ready_stock',v_result||jsonb_build_object('note',p_note));
  return v_result;
end $$;

create or replace function public.start_sugar_cooking(p_session_id uuid,p_idempotency_key text default null)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_session public.business_sessions;
  v_settings public.settings;
  v_batch public.sugar_batches;
  v_batch_id uuid;
  v_existing jsonb;
begin
  if auth.uid() is null or p_idempotency_key is null then raise exception '登入及冪等識別碼為必要欄位'; end if;
  select * into v_session from public.business_sessions where id=p_session_id for update;
  if not found or not public.is_staff_for_store(v_session.store_id) then raise exception '工作人員權限不足'; end if;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return (v_existing->>'batch_id')::uuid; end if;
  select * into v_settings from public.settings where store_id=v_session.store_id;
  select * into v_batch from public.sugar_batches
  where business_session_id=p_session_id order by batch_number desc limit 1 for update;

  if not found then
    insert into public.sugar_batches(
      business_session_id,batch_number,capacity,used_capacity,remaining_capacity,cooking_duration,
      cooking_started_at,estimated_ready_at,status
    ) values(p_session_id,1,v_settings.sugar_capacity,0,0,v_settings.sugar_cooking_minutes,
      now(),now()+(v_settings.sugar_cooking_minutes||' minutes')::interval,'cooking')
    returning id into v_batch_id;
  elsif v_batch.status='cooking' then
    return v_batch.id;
  elsif v_batch.status='not_started' then
    update public.sugar_batches
    set status='cooking',used_capacity=0,remaining_capacity=0,
      cooking_started_at=now(),
      estimated_ready_at=now()+(v_batch.cooking_duration||' minutes')::interval,
      updated_at=now()
    where id=v_batch.id
    returning id into v_batch_id;
  elsif v_batch.status='depleted' then
    insert into public.sugar_batches(
      business_session_id,batch_number,capacity,used_capacity,remaining_capacity,cooking_duration,
      cooking_started_at,estimated_ready_at,status
    ) values(p_session_id,v_batch.batch_number+1,v_settings.sugar_capacity,0,0,
      v_settings.sugar_cooking_minutes,now(),
      now()+(v_settings.sugar_cooking_minutes||' minutes')::interval,'cooking')
    returning id into v_batch_id;
  else
    raise exception '本鍋仍有糖量，不可開始下一鍋；請先確認提前用完或修正容量';
  end if;
  insert into public.sugar_usage_logs(sugar_batch_id,operation_type,quantity,remaining_before,remaining_after,reason,idempotency_key)
  values(v_batch_id,'manual_adjust',0,0,0,'開始煮糖',p_idempotency_key)
  on conflict(idempotency_key) do nothing;
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'start_sugar_cooking',jsonb_build_object('batch_id',v_batch_id));
  insert into public.audit_logs(business_session_id,action,new_value)
  values(p_session_id,'start_sugar_cooking',jsonb_build_object('batch_id',v_batch_id,'started_at',now()));
  return v_batch_id;
end $$;

create or replace function public.confirm_sugar_ready(p_batch_id uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare v_batch public.sugar_batches;
begin
  select * into v_batch from public.sugar_batches where id=p_batch_id for update;
  if not found or not public.is_staff_for_session(v_batch.business_session_id) then raise exception '工作人員權限不足或糖鍋不存在'; end if;
  if v_batch.status<>'cooking' then raise exception '目前糖鍋不是煮糖中狀態'; end if;
  if v_batch.estimated_ready_at>now() then raise exception '煮糖時間尚未結束'; end if;
  update public.sugar_batches
  set used_capacity=0,remaining_capacity=capacity,
      confirmed_ready_at=now(),status=case when capacity<=5 then 'low' else 'available' end,
      updated_at=now()
  where id=p_batch_id;
  insert into public.audit_logs(business_session_id,action,new_value)
  values(v_batch.business_session_id,'confirm_sugar_ready',
    jsonb_build_object('batch_id',p_batch_id,'capacity',v_batch.capacity,'confirmed_at',now()));
end $$;

create or replace function public.cancel_sugar_cooking(p_batch_id uuid,p_reason text)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare v_batch public.sugar_batches;
begin
  select * into v_batch from public.sugar_batches where id=p_batch_id for update;
  if not found or not public.is_staff_for_session(v_batch.business_session_id) then raise exception '工作人員權限不足或糖鍋不存在'; end if;
  if v_batch.status<>'cooking' then raise exception '只有煮糖中的糖鍋可以取消'; end if;
  update public.sugar_batches
  set used_capacity=capacity,remaining_capacity=0,status='depleted',
      cooking_started_at=null,estimated_ready_at=null,updated_at=now()
  where id=p_batch_id;
  insert into public.sugar_usage_logs(sugar_batch_id,operation_type,quantity,remaining_before,remaining_after,reason,idempotency_key)
  values(p_batch_id,'waste',v_batch.capacity,0,0,coalesce(p_reason,'煮糖失敗'),gen_random_uuid()::text);
  insert into public.audit_logs(business_session_id,action,old_value,new_value)
  values(v_batch.business_session_id,'cancel_sugar_cooking',
    jsonb_build_object('status',v_batch.status),
    jsonb_build_object('status','depleted','reason',p_reason));
end $$;

create or replace function public.adjust_sugar_capacity(
  p_batch_id uuid,
  p_remaining integer,
  p_reason text,
  p_ready_stock_quantity integer,
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_batch public.sugar_batches;
  v_final integer;
  v_before integer;
  v_result jsonb;
  v_existing jsonb;
  v_low integer;
begin
  if auth.uid() is null or p_idempotency_key is null or p_ready_stock_quantity<0 then raise exception '糖量修正參數無效'; end if;
  select * into v_batch from public.sugar_batches where id=p_batch_id for update;
  if not found or not public.is_staff_for_session(v_batch.business_session_id) then raise exception '工作人員權限不足或糖鍋不存在'; end if;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;
  if v_batch.status in ('cooking','not_started') then raise exception '尚未完成煮糖的糖鍋不可調整糖量'; end if;
  if p_remaining<0 or p_remaining>v_batch.capacity then raise exception '容量修正超出範圍'; end if;
  v_final:=p_remaining-p_ready_stock_quantity;
  if v_final<0 then raise exception '提前製作現貨串數不可大於修正後容量'; end if;
  v_before:=v_batch.remaining_capacity;
  select sugar_low_threshold into v_low from public.settings s
  join public.business_sessions bs on bs.store_id=s.store_id
  where bs.id=v_batch.business_session_id;

  update public.sugar_batches
  set remaining_capacity=v_final,used_capacity=capacity-v_final,
      status=case when v_final=0 then 'depleted' when v_final<=v_low then 'low' else 'available' end,
      updated_at=now()
  where id=p_batch_id;
  insert into public.sugar_usage_logs(
    sugar_batch_id,operation_type,quantity,remaining_before,remaining_after,reason,idempotency_key
  ) values(p_batch_id,'manual_adjust',p_remaining-v_before,v_before,p_remaining,
    coalesce(p_reason,'手動修正'),p_idempotency_key||':adjust');
  if p_ready_stock_quantity>0 then
    insert into public.sugar_usage_logs(
      sugar_batch_id,operation_type,quantity,remaining_before,remaining_after,reason,idempotency_key
    ) values(p_batch_id,'ready_stock',p_ready_stock_quantity,p_remaining,v_final,
      '提前製作現貨',p_idempotency_key||':stock');
  end if;
  v_result:=jsonb_build_object('batch_id',p_batch_id,'before',v_before,
    'corrected_remaining',p_remaining,'ready_stock',p_ready_stock_quantity,'remaining',v_final);
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'adjust_sugar_capacity',v_result);
  insert into public.audit_logs(business_session_id,action,old_value,new_value)
  values(v_batch.business_session_id,'adjust_sugar_capacity',
    jsonb_build_object('remaining',v_before),v_result||jsonb_build_object('reason',p_reason));
  return v_result;
end $$;

create or replace function public.collect_order_item(
  p_order_item_id uuid,
  p_quantity integer,
  p_source text,
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_item public.order_items;
  v_order public.orders;
  v_session_id uuid;
  v_stock_collected integer;
  v_kitchen_collected integer;
  v_stock_available integer;
  v_kitchen_available integer;
  v_from_stock integer:=0;
  v_from_kitchen integer:=0;
  v_result jsonb;
  v_existing jsonb;
begin
  if auth.uid() is null or p_idempotency_key is null or p_quantity<=0 then raise exception '領取參數無效'; end if;
  select * into v_item from public.order_items where id=p_order_item_id;
  if not found or not public.is_staff_for_order(v_item.order_id) then raise exception '工作人員權限不足或商品不存在'; end if;
  select * into v_order from public.orders where id=v_item.order_id;
  v_session_id:=v_order.business_session_id;
  perform 1 from public.business_sessions where id=v_session_id for update;
  select * into v_order from public.orders where id=v_item.order_id for update;
  select * into v_item from public.order_items where id=p_order_item_id for update;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;
  if v_order.payment_status not in ('paid','partially_refunded') or v_order.lifecycle_status<>'active' then
    raise exception '訂單未付款或已取消';
  end if;
  if p_source not in ('auto','kitchen','ready_stock') then raise exception '領取來源無效'; end if;

  select coalesce(sum(case when operation_type='collect' then quantity else -quantity end),0)
  into v_stock_collected from public.fulfillment_logs
  where order_item_id=p_order_item_id and source='ready_stock';
  select coalesce(sum(case when operation_type='collect' then quantity else -quantity end),0)
  into v_kitchen_collected from public.fulfillment_logs
  where order_item_id=p_order_item_id and source='kitchen';
  v_stock_available:=greatest(0,v_item.ready_stock_quantity-v_stock_collected);
  v_kitchen_available:=greatest(0,v_item.produced_quantity-v_item.waste_quantity-v_kitchen_collected);
  if p_source='ready_stock' then
    if p_quantity>v_stock_available then raise exception '現貨尚未備妥足夠數量'; end if;
    v_from_stock:=p_quantity;
  elsif p_source='kitchen' then
    if p_quantity>v_kitchen_available then raise exception '後台製作數量尚未備妥'; end if;
    v_from_kitchen:=p_quantity;
  else
    v_from_stock:=least(p_quantity,v_stock_available);
    v_from_kitchen:=p_quantity-v_from_stock;
    if v_from_kitchen>v_kitchen_available then raise exception '尚未備妥足夠商品'; end if;
  end if;
  if v_item.collected_quantity+p_quantity>v_item.quantity-v_item.voided_quantity then
    raise exception '領取數量超出尚未作廢的訂購數量';
  end if;
  update public.order_items set collected_quantity=collected_quantity+p_quantity,updated_at=now()
  where id=p_order_item_id;
  if v_from_stock>0 then
    insert into public.fulfillment_logs(order_id,order_item_id,quantity,source,operation_type,idempotency_key)
    values(v_order.id,p_order_item_id,v_from_stock,'ready_stock','collect',p_idempotency_key||':stock');
  end if;
  if v_from_kitchen>0 then
    insert into public.fulfillment_logs(order_id,order_item_id,quantity,source,operation_type,idempotency_key)
    values(v_order.id,p_order_item_id,v_from_kitchen,'kitchen','collect',p_idempotency_key||':kitchen');
  end if;
  if (select coalesce(sum(quantity-collected_quantity-voided_quantity),0) from public.order_items where order_id=v_order.id)=0 then
    update public.orders set fulfillment_status='fully_collected',fulfilled_at=now(),version=version+1,updated_at=now()
    where id=v_order.id;
  else
    update public.orders set fulfillment_status='partially_collected',version=version+1,updated_at=now()
    where id=v_order.id;
  end if;
  v_result:=jsonb_build_object('order_id',v_order.id,'item_id',p_order_item_id,
    'quantity',p_quantity,'ready_stock',v_from_stock,'kitchen',v_from_kitchen);
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'collect_order_item',v_result);
  insert into public.audit_logs(business_session_id,order_id,action,new_value)
  values(v_session_id,v_order.id,'collect_order_item',v_result);
  return v_result;
end $$;

create or replace function public.undo_fulfillment(
  p_operation_key text,
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_log public.fulfillment_logs;
  v_order public.orders;
  v_total integer:=0;
  v_result jsonb;
  v_existing jsonb;
begin
  if auth.uid() is null or p_idempotency_key is null then raise exception '登入及冪等識別碼為必要欄位'; end if;
  select * into v_log from public.fulfillment_logs
  where left(idempotency_key,length(p_operation_key||':'))=p_operation_key||':'
    and operation_type='collect'
  limit 1;
  if not found or not public.is_staff_for_order(v_log.order_id) then raise exception '領取紀錄不存在或無權限'; end if;
  select * into v_order from public.orders where id=v_log.order_id;
  perform 1 from public.business_sessions where id=v_order.business_session_id for update;
  select * into v_order from public.orders where id=v_log.order_id for update;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;
  for v_log in select * from public.fulfillment_logs
    where left(idempotency_key,length(p_operation_key||':'))=p_operation_key||':'
      and operation_type='collect'
      and not exists(select 1 from public.fulfillment_logs c where c.reverses_log_id=fulfillment_logs.id)
    for update
  loop
    update public.order_items
    set collected_quantity=collected_quantity-v_log.quantity,updated_at=now()
    where id=v_log.order_item_id and collected_quantity>=v_log.quantity;
    if not found then raise exception '領取數量已被後續操作改變，無法直接復原'; end if;
    insert into public.fulfillment_logs(order_id,order_item_id,quantity,source,operation_type,idempotency_key,reverses_log_id)
    values(v_log.order_id,v_log.order_item_id,v_log.quantity,v_log.source,'correction',
      p_idempotency_key||':'||v_log.id,v_log.id);
    v_total:=v_total+v_log.quantity;
  end loop;
  if v_total=0 then raise exception '此領取操作已被復原或不存在'; end if;
  if (select coalesce(sum(quantity-collected_quantity-voided_quantity),0) from public.order_items where order_id=v_order.id)=0 then
    update public.orders set fulfillment_status='fully_collected',fulfilled_at=coalesce(fulfilled_at,now()),version=version+1,updated_at=now()
    where id=v_order.id;
  elsif exists(select 1 from public.order_items where order_id=v_order.id and collected_quantity>0) then
    update public.orders set fulfillment_status='partially_collected',fulfilled_at=null,version=version+1,updated_at=now()
    where id=v_order.id;
  else
    update public.orders set fulfillment_status='not_collected',fulfilled_at=null,version=version+1,updated_at=now()
    where id=v_order.id;
  end if;
  v_result:=jsonb_build_object('order_id',v_order.id,'reversed_quantity',v_total);
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'undo_fulfillment',v_result);
  insert into public.audit_logs(business_session_id,order_id,action,new_value)
  values(v_order.business_session_id,v_order.id,'undo_fulfillment',v_result);
  return v_result;
end $$;

create or replace function public.collect_order_fulfillment(p_order_id uuid,p_idempotency_key text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_order public.orders;
  v_item public.order_items;
  v_remaining integer;
  v_ready_stock integer;
  v_kitchen integer;
  v_result jsonb;
  v_total integer:=0;
  v_source text;
begin
  select * into v_order from public.orders where id=p_order_id;
  if not found or not public.is_staff_for_session(v_order.business_session_id) then raise exception '工作人員權限不足或訂單不存在'; end if;
  perform 1 from public.business_sessions where id=v_order.business_session_id for update;
  select * into v_order from public.orders where id=p_order_id for update;
  select result into v_result from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_result is not null then return v_result; end if;
  if v_order.lifecycle_status<>'active' or v_order.payment_status not in ('paid','partially_refunded') then
    raise exception '訂單未付款或已取消';
  end if;
  for v_item in select * from public.order_items where order_id=p_order_id order by created_at for update loop
    v_remaining:=v_item.quantity-v_item.collected_quantity-v_item.voided_quantity;
    if v_remaining<=0 then continue; end if;
    select coalesce(sum(case when operation_type='collect' then quantity else -quantity end),0)
    into v_ready_stock from public.fulfillment_logs
    where order_item_id=v_item.id and source='ready_stock';
    select coalesce(sum(case when operation_type='collect' then quantity else -quantity end),0)
    into v_kitchen from public.fulfillment_logs
    where order_item_id=v_item.id and source='kitchen';
    v_ready_stock:=greatest(0,v_item.ready_stock_quantity-v_ready_stock);
    v_kitchen:=greatest(0,v_item.produced_quantity-v_item.waste_quantity-v_kitchen);
    if v_ready_stock+v_kitchen<v_remaining then raise exception '尚有商品未備妥，不能全部送出'; end if;
    if v_ready_stock>0 then
      perform public.collect_order_item(v_item.id,v_ready_stock,'ready_stock',p_idempotency_key||':'||v_item.id||':stock');
      v_total:=v_total+v_ready_stock;
    end if;
    if v_kitchen>0 then
      perform public.collect_order_item(v_item.id,v_kitchen,'kitchen',p_idempotency_key||':'||v_item.id||':kitchen');
      v_total:=v_total+v_kitchen;
    end if;
  end loop;
  v_result:=jsonb_build_object('order_id',p_order_id,'collected',v_total);
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'collect_order_fulfillment',v_result);
  return v_result;
end $$;

create or replace function public.get_staff_live_status(p_session_id uuid,p_extra_quantity integer default 0)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $$
declare
  v_batch public.sugar_batches;
  v_priority text;
  v_wait integer;
begin
  if not public.is_staff_for_session(p_session_id) then raise exception '工作人員權限不足'; end if;
  select * into v_batch from public.sugar_batches
  where business_session_id=p_session_id order by batch_number desc limit 1;
  select order_number into v_priority from public.orders
  where business_session_id=p_session_id and payment_status in ('paid','partially_refunded')
    and lifecycle_status='active' and production_status<>'completed'
  order by substring(order_number from 2)::bigint limit 1;
  v_wait:=public.estimate_order_wait(p_session_id,null,greatest(1,p_extra_quantity));
  return jsonb_build_object(
    'priority_order',v_priority,'new_order_wait',v_wait,
    'batch_number',v_batch.batch_number,'capacity',v_batch.capacity,
    'used_capacity',v_batch.used_capacity,'remaining_capacity',v_batch.remaining_capacity,
    'status',v_batch.status,'cooking_started_at',v_batch.cooking_started_at,
    'estimated_ready_at',v_batch.estimated_ready_at
  );
end $$;

-- Storage image buckets: public read, authenticated staff-only writes scoped by store UUID path.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values
  ('brand','brand',true,3145728,array['image/png','image/jpeg','image/webp']),
  ('products','products',true,3145728,array['image/png','image/jpeg','image/webp'])
on conflict(id) do update set public=true,file_size_limit=3145728,
  allowed_mime_types=array['image/png','image/jpeg','image/webp'];

drop policy if exists sabai_public_image_read on storage.objects;
create policy sabai_public_image_read on storage.objects
for select to anon,authenticated
using(bucket_id in ('brand','products'));

drop policy if exists sabai_staff_image_insert on storage.objects;
create policy sabai_staff_image_insert on storage.objects
for insert to authenticated
with check(
  bucket_id in ('brand','products')
  and exists(select 1 from public.stores s
    where s.id::text=(storage.foldername(name))[1]
      and public.is_staff_for_store(s.id))
);

drop policy if exists sabai_staff_image_update on storage.objects;
create policy sabai_staff_image_update on storage.objects
for update to authenticated
using(
  bucket_id in ('brand','products')
  and exists(select 1 from public.stores s
    where s.id::text=(storage.foldername(name))[1]
      and public.is_staff_for_store(s.id))
)
with check(
  bucket_id in ('brand','products')
  and exists(select 1 from public.stores s
    where s.id::text=(storage.foldername(name))[1]
      and public.is_staff_for_store(s.id))
);

drop policy if exists sabai_staff_image_delete on storage.objects;
create policy sabai_staff_image_delete on storage.objects
for delete to authenticated
using(
  bucket_id in ('brand','products')
  and exists(select 1 from public.stores s
    where s.id::text=(storage.foldername(name))[1]
      and public.is_staff_for_store(s.id))
);

-- Realtime includes only staff-readable data plus the deliberately public open/closed flag.
do $$
declare
  v_table text;
  v_tables text[]:=array[
    'public_status','business_sessions','products','discount_rules','orders','order_items',
    'payment_transactions','sugar_batches','sugar_usage_logs','fulfillment_logs',
    'expense_items','settlements','settings','audit_logs'
  ];
begin
  if not exists(select 1 from pg_publication where pubname='supabase_realtime') then
    create publication supabase_realtime;
  end if;
  foreach v_table in array v_tables loop
    if not exists(
      select 1 from pg_publication_tables
      where pubname='supabase_realtime'
        and schemaname='public' and tablename=v_table
    ) then
      execute format('alter publication supabase_realtime add table public.%I',v_table);
    end if;
  end loop;
end $$;

alter table public.public_status replica identity full;
alter table public.business_sessions replica identity full;
alter table public.products replica identity full;
alter table public.discount_rules replica identity full;
alter table public.orders replica identity full;
alter table public.order_items replica identity full;
alter table public.payment_transactions replica identity full;
alter table public.sugar_batches replica identity full;
alter table public.sugar_usage_logs replica identity full;
alter table public.fulfillment_logs replica identity full;
alter table public.expense_items replica identity full;
alter table public.settlements replica identity full;
alter table public.settings replica identity full;
alter table public.audit_logs replica identity full;


create or replace function public.use_ready_stock(
  p_order_item_id uuid,p_quantity integer,p_note text default ''
) returns void language plpgsql security definer set search_path = pg_catalog, public as $$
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

create or replace function public.collect_order_item(
  p_order_item_id uuid,p_quantity integer,p_source text default 'kitchen'
) returns void language plpgsql security definer set search_path = pg_catalog, public as $$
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

create or replace function public.void_order(p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path = pg_catalog, public as $$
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

create or replace function public.start_sugar_cooking(p_session_id uuid,p_idempotency_key text default null)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_session public.business_sessions;
  v_settings public.settings;
  v_batch public.sugar_batches;
  v_batch_id uuid;
  v_existing jsonb;
begin
  if auth.uid() is null or p_idempotency_key is null then raise exception '登入及冪等識別碼為必要欄位'; end if;
  select * into v_session from public.business_sessions where id=p_session_id for update;
  if not found or not public.is_staff_for_store(v_session.store_id) then raise exception '工作人員權限不足'; end if;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return (v_existing->>'batch_id')::uuid; end if;
  select * into v_settings from public.settings where store_id=v_session.store_id;
  select * into v_batch from public.sugar_batches
  where business_session_id=p_session_id order by batch_number desc limit 1 for update;

  if not found then
    insert into public.sugar_batches(
      business_session_id,batch_number,capacity,used_capacity,remaining_capacity,cooking_duration,
      cooking_started_at,estimated_ready_at,status
    ) values(p_session_id,1,v_settings.sugar_capacity,0,0,v_settings.sugar_cooking_minutes,
      now(),now()+(v_settings.sugar_cooking_minutes||' minutes')::interval,'cooking')
    returning id into v_batch_id;
  elsif v_batch.status='cooking' then
    return v_batch.id;
  elsif v_batch.status='not_started' then
    update public.sugar_batches
    set status='cooking',used_capacity=0,remaining_capacity=0,
      cooking_started_at=now(),
      estimated_ready_at=now()+(v_batch.cooking_duration||' minutes')::interval,updated_at=now()
    where id=v_batch.id
    returning id into v_batch_id;
  elsif v_batch.status='depleted' then
    insert into public.sugar_batches(
      business_session_id,batch_number,capacity,used_capacity,remaining_capacity,cooking_duration,
      cooking_started_at,estimated_ready_at,status
    ) values(p_session_id,v_batch.batch_number+1,v_settings.sugar_capacity,0,0,
      v_settings.sugar_cooking_minutes,now(),
      now()+(v_settings.sugar_cooking_minutes||' minutes')::interval,'cooking')
    returning id into v_batch_id;
  else
    raise exception '本鍋仍有糖量，不可開始下一鍋；請先確認提前用完或修正容量';
  end if;

  insert into public.sugar_usage_logs(sugar_batch_id,operation_type,quantity,remaining_before,remaining_after,reason,idempotency_key)
  values(v_batch_id,'manual_adjust',0,0,0,'開始煮糖',p_idempotency_key)
  on conflict(idempotency_key) do nothing;
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'start_sugar_cooking',jsonb_build_object('batch_id',v_batch_id));
  insert into public.audit_logs(business_session_id,action,new_value)
  values(p_session_id,'start_sugar_cooking',jsonb_build_object('batch_id',v_batch_id,'started_at',now()));
  return v_batch_id;
end $$;

create or replace function public.confirm_sugar_ready(p_batch_id uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare v_batch public.sugar_batches;
begin
  select * into v_batch from public.sugar_batches where id=p_batch_id for update;
  if not found or not public.is_staff_for_session(v_batch.business_session_id) then raise exception '工作人員權限不足或糖鍋不存在'; end if;
  if v_batch.status<>'cooking' then raise exception '目前糖鍋不是煮糖中狀態'; end if;
  if v_batch.estimated_ready_at>now() then raise exception '煮糖時間尚未結束'; end if;
  update public.sugar_batches
  set remaining_capacity=capacity,used_capacity=0,confirmed_ready_at=now(),
    status=case when capacity<=5 then 'low' else 'available' end,updated_at=now()
  where id=p_batch_id;
  insert into public.audit_logs (business_session_id,action,new_value)
  values (v_batch.business_session_id,'confirm_sugar_ready',
    jsonb_build_object('batch_id',p_batch_id,'capacity',v_batch.capacity));
end $$;

create or replace function public.adjust_sugar_capacity(
  p_batch_id uuid,p_remaining integer,p_reason text,p_ready_stock_quantity integer default 0
) returns void language plpgsql security definer set search_path = pg_catalog, public as $$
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

-- A public projection only. Never grant anonymous table access to operational data.
create or replace function public.get_public_store()
returns jsonb
language sql
stable
security definer
set search_path = pg_catalog, public
as $$
  select jsonb_build_object(
    'name',s.name,'slogan',s.slogan,'logo_url',s.logo_url
  )
  from public.stores s
  join public.public_status ps on ps.store_id=s.id
  order by s.created_at
  limit 1
$$;

create or replace function public.estimate_order_wait(
  p_session_id uuid,
  p_order_id uuid default null,
  p_extra_quantity integer default 0
)
returns integer
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $$
declare
  v_batch public.sugar_batches;
  v_settings public.settings;
  v_capacity integer := 0;
  v_batch_capacity integer := 25;
  v_cook_minutes integer := 15;
  v_production_minutes integer := 3;
  v_cook_remaining integer := 0;
  v_elapsed integer := 0;
  v_needed integer;
  v_take integer;
  v_batch_started boolean := false;
  v_o record;
  v_is_target boolean;
  v_target_wait integer := 0;
begin
  select st.* into v_settings
  from public.business_sessions bs
  join public.settings st on st.store_id=bs.store_id
  where bs.id=p_session_id;
  if found then
    v_batch_capacity:=v_settings.sugar_capacity;
    v_cook_minutes:=v_settings.sugar_cooking_minutes;
    v_production_minutes:=v_settings.production_minutes;
  end if;
  if p_order_id is not null and exists(
    select 1 from public.orders
    where id=p_order_id and (payment_status='unpaid' or lifecycle_status<>'active' or production_status='completed')
  ) then return 0; end if;
  if v_settings.wait_time_override is not null then
    return greatest(0,v_settings.wait_time_override);
  end if;

  select * into v_batch
  from public.sugar_batches
  where business_session_id=p_session_id
  order by batch_number desc limit 1;

  if found then
    if v_batch.status in ('available','low') then
      v_capacity:=v_batch.remaining_capacity;
    elsif v_batch.status='cooking' then
      v_capacity:=0;
      v_cook_remaining:=greatest(0,ceil(extract(epoch from (v_batch.estimated_ready_at-now()))/60)::integer);
    else
      v_cook_remaining:=v_cook_minutes;
    end if;
  else
    v_cook_remaining:=v_cook_minutes;
  end if;

  for v_o in
    select o.id,o.order_number,o.payment_status,o.production_status,o.lifecycle_status
    from public.orders o
    where o.business_session_id=p_session_id
    order by substring(o.order_number from 2)::bigint
  loop
    v_is_target := v_o.id=p_order_id;
    if v_o.payment_status='unpaid' or v_o.lifecycle_status<>'active'
      or v_o.production_status='completed' then
      if v_is_target then return 0; end if;
      continue;
    end if;

    select coalesce(sum(greatest(0,
      i.quantity-i.produced_quantity-i.ready_stock_quantity-i.voided_quantity)),0)
    into v_needed
    from public.order_items i where i.order_id=v_o.id;

    while v_needed>0 loop
      if v_capacity=0 then
        v_elapsed:=v_elapsed+greatest(v_cook_remaining,v_cook_minutes);
        v_cook_remaining:=0;
        v_capacity:=v_batch_capacity;
        v_batch_started:=false;
      end if;
      if not v_batch_started then
        v_elapsed:=v_elapsed+v_production_minutes;
        v_batch_started:=true;
      end if;
      v_take:=least(v_needed,v_capacity);
      v_needed:=v_needed-v_take;
      v_capacity:=v_capacity-v_take;
      if v_capacity=0 then v_batch_started:=false; end if;
    end loop;
    if v_is_target then return v_elapsed; end if;
  end loop;

  if p_extra_quantity>0 then
    v_needed:=p_extra_quantity;
    while v_needed>0 loop
      if v_capacity=0 then
        v_elapsed:=v_elapsed+greatest(v_cook_remaining,v_cook_minutes);
        v_cook_remaining:=0;
        v_capacity:=v_batch_capacity;
        v_batch_started:=false;
      end if;
      if not v_batch_started then
        v_elapsed:=v_elapsed+v_production_minutes;
        v_batch_started:=true;
      end if;
      v_take:=least(v_needed,v_capacity);
      v_needed:=v_needed-v_take;
      v_capacity:=v_capacity-v_take;
      if v_capacity=0 then v_batch_started:=false; end if;
    end loop;
    return v_elapsed;
  end if;
  return 0;
end $$;

create or replace function public.get_public_tracking()
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public
as $$
declare
  v_session public.business_sessions;
  v_store_id uuid;
  v_first_order uuid;
  v_new_wait integer;
begin
  select s.id into v_store_id
  from public.stores s join public.public_status ps on ps.store_id=s.id
  where ps.is_open order by s.created_at limit 1;

  if v_store_id is null then
    return jsonb_build_object('open',false,'orders','[]'::jsonb);
  end if;

  select * into v_session
  from public.business_sessions
  where store_id=v_store_id and status='open' and public_tracking_enabled
  order by opened_at desc limit 1;

  if v_session.id is null then
    return jsonb_build_object('open',false,'orders','[]'::jsonb);
  end if;

  select o.id into v_first_order
  from public.orders o
  where o.business_session_id=v_session.id
    and o.payment_status<>'unpaid'
    and o.lifecycle_status='active'
    and o.production_status<>'completed'
  order by substring(o.order_number from 2)::bigint
  limit 1;

  v_new_wait:=public.estimate_order_wait(v_session.id,null,1);

  return jsonb_build_object(
    'open',true,
    'store',public.get_public_store(),
    'priority_order',(
      select order_number from public.orders where id=v_first_order
    ),
    'new_order_wait',v_new_wait,
    'wait_yellow_threshold',(select wait_yellow_threshold from public.settings where store_id=v_store_id),
    'wait_red_threshold',(select wait_red_threshold from public.settings where store_id=v_store_id),
    'orders',coalesce((
      select jsonb_agg(jsonb_build_object(
        'order_number',o.order_number,
        'production_status',o.production_status,
        'fulfillment_status',o.fulfillment_status,
        'lifecycle_status',o.lifecycle_status,
        'estimated_wait',case when o.production_status='completed' then 0 else public.estimate_order_wait(v_session.id,o.id,0) end,
        'collected_quantity',coalesce((select sum(i.collected_quantity) from public.order_items i where i.order_id=o.id),0),
        'total_quantity',coalesce((select sum(i.quantity) from public.order_items i where i.order_id=o.id),0)
      ) order by substring(o.order_number from 2)::bigint)
      from public.orders o
      where o.business_session_id=v_session.id
        and o.payment_status<>'unpaid'
    ),'[]'::jsonb)
  );
end $$;

create or replace function public.get_staff_access()
returns jsonb
language sql
stable
security definer
set search_path = pg_catalog, public
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'store_id',sm.store_id,'role',sm.role,'store_name',s.name
  )),'[]'::jsonb)
  from public.staff_members sm
  join public.stores s on s.id=sm.store_id
  where sm.user_id=auth.uid() and sm.active
$$;

create or replace function public.open_business_session(p_store_id uuid default null)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_store_id uuid;
  v_session_id uuid;
  v_today date := (now() at time zone 'Asia/Taipei')::date;
begin
  select s.id into v_store_id
  from public.stores s
  where p_store_id is null or s.id=p_store_id
  order by s.created_at limit 1
  for update;
  if v_store_id is null or not public.is_staff_for_store(v_store_id) then
    raise exception '工作人員權限不足';
  end if;

  select id into v_session_id from public.business_sessions
  where store_id=v_store_id and status='open' for update;
  if v_session_id is not null then return v_session_id; end if;

  select id into v_session_id from public.business_sessions
  where store_id=v_store_id and business_date=v_today for update;
  if v_session_id is not null then
    update public.business_sessions
    set status='open',public_tracking_enabled=true,closed_at=null,updated_at=now()
    where id=v_session_id;
  else
    insert into public.business_sessions(store_id,business_date)
    values(v_store_id,v_today) returning id into v_session_id;
    insert into public.settlements(business_session_id) values(v_session_id)
    on conflict(business_session_id) do nothing;
  end if;

  insert into public.public_status(store_id,is_open,updated_at)
  values(v_store_id,true,now())
  on conflict(store_id) do update set is_open=true,updated_at=now();
  perform public.ensure_sugar_batch(v_session_id);
  insert into public.audit_logs(business_session_id,action,new_value)
  values(v_session_id,'open_business',jsonb_build_object('session_id',v_session_id));
  return v_session_id;
end $$;

create or replace function public.close_business_session(p_session_id uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare v_store_id uuid;
begin
  select store_id into v_store_id from public.business_sessions
  where id=p_session_id for update;
  if not found or not public.is_staff_for_session(p_session_id) then
    raise exception '工作人員權限不足或營業日不存在';
  end if;
  update public.business_sessions
  set status='closed',public_tracking_enabled=false,closed_at=now(),updated_at=now()
  where id=p_session_id;
  update public.public_status set is_open=false,updated_at=now() where store_id=v_store_id;
  insert into public.audit_logs(business_session_id,action,new_value)
  values(p_session_id,'close_business',jsonb_build_object('closed_at',now()));
end $$;

create or replace function public.reopen_business_session(p_session_id uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare v_store_id uuid;
begin
  select store_id into v_store_id from public.business_sessions
  where id=p_session_id for update;
  if not found or not public.is_staff_for_session(p_session_id) then
    raise exception '工作人員權限不足或營業日不存在';
  end if;
  if exists(select 1 from public.business_sessions where store_id=v_store_id and status='open' and id<>p_session_id) then
    raise exception '另一個營業日仍在營業中';
  end if;
  update public.business_sessions
  set status='open',public_tracking_enabled=true,closed_at=null,updated_at=now()
  where id=p_session_id;
  update public.public_status set is_open=true,updated_at=now() where store_id=v_store_id;
  insert into public.audit_logs(business_session_id,action,new_value)
  values(p_session_id,'reopen_business',jsonb_build_object('opened_at',now()));
end $$;

create or replace function public.ensure_sugar_batch(p_session_id uuid)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_store_id uuid;
  v_settings public.settings;
  v_batch_id uuid;
begin
  select store_id into v_store_id from public.business_sessions where id=p_session_id;
  if not found or not public.is_staff_for_session(p_session_id) then
    raise exception '工作人員權限不足或營業日不存在';
  end if;
  select * into v_settings from public.settings where store_id=v_store_id;
  select id into v_batch_id from public.sugar_batches
  where business_session_id=p_session_id order by batch_number desc limit 1;
  if v_batch_id is not null then return v_batch_id; end if;

  insert into public.sugar_batches(
    business_session_id,batch_number,capacity,used_capacity,remaining_capacity,cooking_duration,status
  ) values(
    p_session_id,1,v_settings.sugar_capacity,0,0,v_settings.sugar_cooking_minutes,'not_started'
  ) returning id into v_batch_id;
  return v_batch_id;
end $$;

create or replace function public.undo_prepared(
  p_order_id uuid,p_expected_version integer,p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_order public.orders;
  v_result jsonb;
  v_existing jsonb;
begin
  if auth.uid() is null or p_idempotency_key is null then raise exception '登入及冪等識別碼為必要欄位'; end if;
  select * into v_order from public.orders where id=p_order_id;
  if not found or not public.is_staff_for_session(v_order.business_session_id) then raise exception '工作人員權限不足或訂單不存在'; end if;
  perform 1 from public.business_sessions where id=v_order.business_session_id for update;
  select * into v_order from public.orders where id=p_order_id for update;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;
  if v_order.version<>p_expected_version then raise exception using message='訂單已被其他裝置更新，無法復原',errcode='40001'; end if;
  if v_order.lifecycle_status<>'active' or v_order.production_status='completed'
    or exists(select 1 from public.order_items where order_id=p_order_id and produced_quantity>0) then
    raise exception '訂單已有製作或生命週期狀態變更，不能撤銷備料';
  end if;
  update public.order_items set prepared_quantity=0,updated_at=now() where order_id=p_order_id;
  update public.orders set preparation_status='pending',prepared_at=null,version=version+1,updated_at=now()
  where id=p_order_id;
  v_result:=jsonb_build_object('order_id',p_order_id,'preparation_status','pending');
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'undo_prepared',v_result);
  insert into public.audit_logs(business_session_id,order_id,action,new_value)
  values(v_order.business_session_id,p_order_id,'undo_prepared',v_result);
  return v_result;
end $$;

create or replace function public.undo_ready_stock(p_operation_key text,p_idempotency_key text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_operation jsonb;
  v_item public.order_items;
  v_order public.orders;
  v_quantity integer;
  v_result jsonb;
  v_existing jsonb;
begin
  if auth.uid() is null or p_idempotency_key is null then raise exception '登入及冪等識別碼為必要欄位'; end if;
  select result into v_operation from public.operation_receipts
  where idempotency_key=p_operation_key and operation='use_ready_stock';
  if v_operation is null then raise exception '找不到現貨供應操作紀錄'; end if;
  select * into v_item from public.order_items where id=(v_operation->>'item_id')::uuid;
  if not found or not public.is_staff_for_order(v_item.order_id) then raise exception '工作人員權限不足或商品不存在'; end if;
  select * into v_order from public.orders where id=v_item.order_id;
  perform 1 from public.business_sessions where id=v_order.business_session_id for update;
  select * into v_order from public.orders where id=v_item.order_id for update;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;
  select * into v_item from public.order_items where id=v_item.id for update;
  v_quantity:=(v_operation->>'quantity')::integer;
  if v_item.ready_stock_quantity<v_quantity or exists(
    select 1 from public.fulfillment_logs
    where order_item_id=v_item.id and source='ready_stock' and operation_type='collect'
  ) then raise exception '現貨已被後續領取或修改，無法安全復原'; end if;
  update public.order_items
  set ready_stock_quantity=ready_stock_quantity-v_quantity,updated_at=now()
  where id=v_item.id;
  update public.orders
  set production_status=case when exists(
        select 1 from public.order_items i where i.order_id=v_order.id
          and i.quantity-i.produced_quantity-i.ready_stock_quantity-i.voided_quantity>0
      ) then 'pending' else 'completed' end,
      completed_at=case when exists(
        select 1 from public.order_items i where i.order_id=v_order.id
          and i.quantity-i.produced_quantity-i.ready_stock_quantity-i.voided_quantity>0
      ) then null else coalesce(completed_at,now()) end,
      preparation_status=case when exists(
        select 1 from public.order_items i where i.order_id=v_order.id
          and i.quantity-i.produced_quantity-i.ready_stock_quantity-i.voided_quantity>i.prepared_quantity
      ) then 'pending' else preparation_status end,
      prepared_at=case when exists(
        select 1 from public.order_items i where i.order_id=v_order.id
          and i.quantity-i.produced_quantity-i.ready_stock_quantity-i.voided_quantity>i.prepared_quantity
      ) then null else prepared_at end,
      version=version+1,updated_at=now()
  where id=v_order.id;
  v_result:=jsonb_build_object('order_id',v_order.id,'item_id',v_item.id,'quantity',v_quantity);
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'undo_ready_stock',v_result);
  insert into public.audit_logs(business_session_id,order_id,action,new_value)
  values(v_order.business_session_id,v_order.id,'undo_ready_stock',v_result);
  return v_result;
end $$;

create or replace function public.undo_production(
  p_order_id uuid,p_operation_key text,p_expected_version integer,p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_order public.orders;
  v_log public.sugar_usage_logs;
  v_prefix text:=p_operation_key||':'||p_order_id||':';
  v_before integer;
  v_remaining integer;
  v_low integer;
  v_result jsonb;
  v_existing jsonb;
  v_count integer:=0;
begin
  if auth.uid() is null or p_operation_key is null or p_idempotency_key is null then raise exception '登入及冪等識別碼為必要欄位'; end if;
  select * into v_order from public.orders where id=p_order_id;
  if not found or not public.is_staff_for_session(v_order.business_session_id) then raise exception '工作人員權限不足或訂單不存在'; end if;
  perform 1 from public.business_sessions where id=v_order.business_session_id for update;
  select * into v_order from public.orders where id=p_order_id for update;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;
  if v_order.version<>p_expected_version or v_order.lifecycle_status<>'active' then
    raise exception '訂單已變更或已取消，無法復原';
  end if;
  if exists(select 1 from public.fulfillment_logs where order_id=p_order_id) then
    raise exception '訂單已有領取操作，無法安全撤銷製作';
  end if;
  if not exists(
    select 1 from public.sugar_usage_logs
    where order_id=p_order_id and operation_type='production'
      and left(idempotency_key,length(v_prefix))=v_prefix
  ) then raise exception '找不到此製作操作紀錄'; end if;

  for v_log in
    select * from public.sugar_usage_logs
    where order_id=p_order_id and operation_type='production'
      and left(idempotency_key,length(v_prefix))=v_prefix
    order by created_at desc for update
  loop
    if exists(
      select 1 from public.sugar_usage_logs later
      where later.sugar_batch_id=v_log.sugar_batch_id
        and later.created_at>v_log.created_at
        and left(coalesce(later.idempotency_key,''),length(v_prefix))<>v_prefix
    ) then raise exception '此糖鍋已有後續操作，無法安全撤銷製作'; end if;
    update public.order_items
    set produced_quantity=produced_quantity-v_log.quantity,updated_at=now()
    where id=v_log.order_item_id and produced_quantity>=v_log.quantity;
    if not found then raise exception '製作數量已被後續修改，無法安全撤銷'; end if;
    select remaining_capacity into v_before from public.sugar_batches
    where id=v_log.sugar_batch_id for update;
    v_remaining:=v_before+v_log.quantity;
    select s.sugar_low_threshold into v_low
    from public.settings s join public.business_sessions bs on bs.store_id=s.store_id
    where bs.id=v_order.business_session_id;
    update public.sugar_batches
    set used_capacity=used_capacity-v_log.quantity,remaining_capacity=v_remaining,
        status=case when v_remaining=0 then 'depleted' when v_remaining<=v_low then 'low' else 'available' end,
        updated_at=now()
    where id=v_log.sugar_batch_id and used_capacity>=v_log.quantity;
    if not found then raise exception '糖鍋容量已被後續修改，無法安全撤銷'; end if;
    insert into public.sugar_usage_logs(
      sugar_batch_id,order_id,order_item_id,operation_type,quantity,
      remaining_before,remaining_after,reason,idempotency_key
    ) values(v_log.sugar_batch_id,p_order_id,v_log.order_item_id,'manual_adjust',-v_log.quantity,
      v_before,v_remaining,'撤銷製作',p_idempotency_key||':'||v_log.id);
    v_count:=v_count+v_log.quantity;
  end loop;
  update public.orders
  set production_status='pending',completed_at=null,version=version+1,updated_at=now()
  where id=p_order_id;
  v_result:=jsonb_build_object('order_id',p_order_id,'reversed_quantity',v_count);
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'undo_production',v_result);
  insert into public.audit_logs(business_session_id,order_id,action,new_value)
  values(v_order.business_session_id,p_order_id,'undo_production',v_result);
  return v_result;
end $$;

-- Apply the privilege allowlist after every function definition so newly-added
-- SECURITY DEFINER functions never retain PostgreSQL's default PUBLIC grant.
revoke all on all tables in schema public from public,anon,authenticated;
grant usage on schema public to anon,authenticated;
grant select on public.public_status to anon,authenticated;
grant select on public.staff_members,public.stores,public.business_sessions,public.products,
  public.discount_rules,public.orders,public.order_items,public.payment_transactions,
  public.sugar_batches,public.sugar_usage_logs,public.fulfillment_logs,public.expense_items,
  public.settlements,public.settings,public.audit_logs,public.expense_categories
to authenticated;
grant update on public.stores to authenticated;
grant insert,update,delete on public.products,public.discount_rules,public.expense_items,
  public.expense_categories to authenticated;
grant update on public.settings to authenticated;
grant insert,update on public.settlements to authenticated;
grant usage,select on all sequences in schema public to authenticated;
revoke all on public.operation_receipts from public,anon,authenticated;
revoke insert,update,delete on public.staff_members,public.business_sessions,public.orders,
  public.order_items,public.payment_transactions,public.sugar_batches,public.sugar_usage_logs,
  public.fulfillment_logs,public.audit_logs,public.public_status
from public,anon,authenticated;

revoke execute on all functions in schema public from public,anon,authenticated;
grant execute on function public.is_staff_for_store(uuid) to authenticated;
grant execute on function public.is_admin_for_store(uuid) to authenticated;
grant execute on function public.is_staff_for_session(uuid) to authenticated;
grant execute on function public.is_staff_for_order(uuid) to authenticated;
grant execute on function public.get_public_store() to anon,authenticated;
grant execute on function public.get_public_tracking() to anon,authenticated;
grant execute on function public.calculate_discount(integer) to anon,authenticated;
grant execute on function public.get_staff_access() to authenticated;
grant execute on function public.open_business_session(uuid) to authenticated;
grant execute on function public.close_business_session(uuid) to authenticated;
grant execute on function public.reopen_business_session(uuid) to authenticated;
grant execute on function public.ensure_sugar_batch(uuid) to authenticated;
grant execute on function public.create_order(uuid,jsonb,text,boolean,text) to authenticated;
grant execute on function public.pay_order(uuid,text) to authenticated;
grant execute on function public.update_order(uuid,integer,jsonb,text,text) to authenticated;
grant execute on function public.record_cash_adjustment(uuid,text,integer,text,text) to authenticated;
grant execute on function public.cancel_order(uuid,text,integer,text) to authenticated;
grant execute on function public.void_order(uuid,text,integer,text) to authenticated;
grant execute on function public.mark_orders_prepared(uuid[],text) to authenticated;
grant execute on function public.mark_prepared(uuid,text) to authenticated;
grant execute on function public.mark_orders_produced(uuid[],text) to authenticated;
grant execute on function public.mark_produced(uuid,text) to authenticated;
grant execute on function public.use_ready_stock(uuid,integer,text,text) to authenticated;
grant execute on function public.start_sugar_cooking(uuid,text) to authenticated;
grant execute on function public.confirm_sugar_ready(uuid) to authenticated;
grant execute on function public.cancel_sugar_cooking(uuid,text) to authenticated;
grant execute on function public.adjust_sugar_capacity(uuid,integer,text,integer,text) to authenticated;
grant execute on function public.collect_order_item(uuid,integer,text,text) to authenticated;
grant execute on function public.collect_order_fulfillment(uuid,text) to authenticated;
grant execute on function public.get_staff_live_status(uuid,integer) to authenticated;
grant execute on function public.undo_fulfillment(text,text) to authenticated;
grant execute on function public.undo_prepared(uuid,integer,text) to authenticated;
grant execute on function public.undo_ready_stock(text,text) to authenticated;
grant execute on function public.undo_production(uuid,text,integer,text) to authenticated;
