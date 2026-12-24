-- MIX ONE: add city management and per-city inventory without changing live stock logic.
-- Existing product stock is copied into an unassigned row (city_id IS NULL).
-- products.stock_quantity remains authoritative until the storefront and sale RPC are migrated.

create table if not exists public.cities (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  governorate text not null default '',
  sort_order integer not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint cities_name_not_blank check (length(btrim(name)) > 0)
);

create table if not exists public.product_city_inventory (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id) on delete cascade,
  city_id uuid references public.cities(id) on delete restrict,
  quantity integer not null default 0 check (quantity >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- One row per product in each actual city, and at most one unassigned row per product.
create unique index if not exists product_city_inventory_product_city_uidx
  on public.product_city_inventory(product_id, city_id)
  where city_id is not null;

create unique index if not exists product_city_inventory_unassigned_uidx
  on public.product_city_inventory(product_id)
  where city_id is null;

create index if not exists product_city_inventory_city_product_idx
  on public.product_city_inventory(city_id, product_id);

create index if not exists cities_active_sort_idx
  on public.cities(is_active, sort_order, name);

alter table public.cities enable row level security;
alter table public.product_city_inventory enable row level security;

drop policy if exists "public read active cities" on public.cities;
create policy "public read active cities"
  on public.cities
  for select
  to anon, authenticated
  using (is_active or public.is_admin());

drop policy if exists "admin manage cities" on public.cities;
create policy "admin manage cities"
  on public.cities
  for all
  to authenticated
  using (public.is_admin())
  with check (public.is_admin());

drop policy if exists "public read active city inventory" on public.product_city_inventory;
create policy "public read active city inventory"
  on public.product_city_inventory
  for select
  to anon, authenticated
  using (
    city_id is not null
    and exists (
      select 1 from public.cities c
      where c.id = product_city_inventory.city_id and c.is_active
    )
    and exists (
      select 1 from public.products p
      where p.id = product_city_inventory.product_id and p.is_active
    )
  );

drop policy if exists "admin manage city inventory" on public.product_city_inventory;
create policy "admin manage city inventory"
  on public.product_city_inventory
  for all
  to authenticated
  using (public.is_admin())
  with check (public.is_admin());

-- Preserve current stock in the new structure without assigning it to a city.
-- This is safe to run more than once and does not modify products.stock_quantity.
insert into public.product_city_inventory (product_id, city_id, quantity)
select p.id, null, p.stock_quantity
from public.products p
where not exists (
    select 1
    from public.product_city_inventory i
    where i.product_id = p.id and i.city_id is null
  );

-- Keep timestamps consistent with the existing catalogue tables.
drop trigger if exists cities_set_updated_at on public.cities;
create trigger cities_set_updated_at
before update on public.cities
for each row execute function public.set_updated_at();

drop trigger if exists product_city_inventory_set_updated_at on public.product_city_inventory;
create trigger product_city_inventory_set_updated_at
before update on public.product_city_inventory
for each row execute function public.set_updated_at();
