-- MIX ONE: support nested main and sub-categories without changing existing products.
alter table public.categories
  add column if not exists parent_id uuid;

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conname = 'categories_parent_id_fkey'
      and conrelid = 'public.categories'::regclass
  ) then
    alter table public.categories
      add constraint categories_parent_id_fkey
      foreign key (parent_id) references public.categories(id)
      on delete set null;
  end if;

  if not exists (
    select 1
    from pg_constraint
    where conname = 'categories_not_own_parent'
      and conrelid = 'public.categories'::regclass
  ) then
    alter table public.categories
      add constraint categories_not_own_parent
      check (parent_id is null or parent_id <> id);
  end if;
end;
$$;

create index if not exists categories_parent_sort_idx
  on public.categories(parent_id, sort_order, name);

create or replace function public.mixone_prevent_category_cycle()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if new.parent_id is null then
    return new;
  end if;

  if exists (
    with recursive ancestors(id, parent_id) as (
      select c.id, c.parent_id
      from public.categories c
      where c.id = new.parent_id

      union all

      select c.id, c.parent_id
      from public.categories c
      join ancestors a on c.id = a.parent_id
    )
    select 1 from ancestors where id = new.id
  ) then
    raise exception 'لا يمكن وضع القسم داخل أحد أقسامه الفرعية';
  end if;

  return new;
end;
$$;

drop trigger if exists categories_prevent_cycle on public.categories;
create trigger categories_prevent_cycle
before insert or update of parent_id on public.categories
for each row execute function public.mixone_prevent_category_cycle();
