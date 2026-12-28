-- MIX ONE: customer account recovery requests and optional contact email metadata.
-- Apply this migration in Supabase SQL Editor before using the recovery UI.

create table if not exists public.customer_recovery_requests (
  id uuid primary key default gen_random_uuid(),
  phone text not null,
  request_type text not null check (request_type in ('password','email')),
  status text not null default 'pending' check (status in ('pending','processing','resolved')),
  admin_notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  resolved_at timestamptz
);

create index if not exists customer_recovery_requests_status_created_idx
  on public.customer_recovery_requests(status, created_at desc);
create index if not exists customer_recovery_requests_phone_idx
  on public.customer_recovery_requests(phone);

alter table public.customer_recovery_requests enable row level security;

drop policy if exists "admin read customer recovery requests" on public.customer_recovery_requests;
create policy "admin read customer recovery requests"
  on public.customer_recovery_requests for select to authenticated
  using ((select public.is_admin()));

drop policy if exists "admin update customer recovery requests" on public.customer_recovery_requests;
create policy "admin update customer recovery requests"
  on public.customer_recovery_requests for update to authenticated
  using ((select public.is_admin()))
  with check ((select public.is_admin()));

grant select, update on public.customer_recovery_requests to authenticated;

create or replace function public.mixone_submit_account_recovery_request(
  p_phone text,
  p_request_type text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_digits text := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
  v_phone text;
  v_type text := lower(trim(coalesce(p_request_type, '')));
begin
  v_phone := case
    when v_digits like '00967%' then substr(v_digits, 3)
    when v_digits like '0%' and length(v_digits) = 10 then '967' || substr(v_digits, 2)
    when length(v_digits) = 9 and v_digits like '7%' then '967' || v_digits
    else v_digits
  end;
  if length(v_phone) < 7 or length(v_phone) > 20 then
    raise exception 'يرجى إدخال رقم هاتف صحيح';
  end if;
  if v_type not in ('password','email') then
    raise exception 'نوع طلب الاستعادة غير صحيح';
  end if;

  -- Serialize submissions for the same normalized phone and request type.
  -- This closes the race where concurrent requests both pass the duplicate check.
  perform pg_advisory_xact_lock(hashtextextended(v_phone || ':' || v_type, 0));

  -- Avoid repeated notifications for the same number in a short period.
  if exists (
    select 1
    from public.customer_recovery_requests r
    where r.phone = v_phone
      and r.request_type = v_type
      and r.status in ('pending','processing','verified')
      and r.created_at > now() - interval '10 minutes'
  ) then
    return jsonb_build_object('accepted', true, 'duplicate', true);
  end if;

  insert into public.customer_recovery_requests(phone, request_type)
  values (v_phone, v_type);

  return jsonb_build_object('accepted', true, 'duplicate', false);
end;
$$;

revoke all on function public.mixone_submit_account_recovery_request(text,text) from public;
grant execute on function public.mixone_submit_account_recovery_request(text,text) to anon, authenticated;

-- Keep the optional contact email in profiles even for phone-based auth accounts.
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
begin
  insert into public.profiles
    (id, email, display_name, phone, city, location, governorate, district, address, gender, avatar_url)
  values
    (
      new.id,
      coalesce(new.email, nullif(trim(new.raw_user_meta_data ->> 'contact_email'), '')),
      coalesce(nullif(trim(new.raw_user_meta_data ->> 'display_name'), ''), nullif(trim(new.raw_user_meta_data ->> 'full_name'), ''), nullif(trim(new.raw_user_meta_data ->> 'name'), ''), ''),
      nullif(trim(coalesce(new.phone, new.raw_user_meta_data ->> 'phone')), ''),
      nullif(trim(new.raw_user_meta_data ->> 'city'), ''),
      nullif(trim(new.raw_user_meta_data ->> 'location'), ''),
      nullif(trim(new.raw_user_meta_data ->> 'governorate'), ''),
      nullif(trim(new.raw_user_meta_data ->> 'district'), ''),
      nullif(trim(new.raw_user_meta_data ->> 'address'), ''),
      case when new.raw_user_meta_data ->> 'gender' in ('male','female')
           then new.raw_user_meta_data ->> 'gender' else null end,
      nullif(trim(new.raw_user_meta_data ->> 'avatar_url'), '')
    )
  on conflict (id) do update
    set email = excluded.email,
        phone = coalesce(excluded.phone, public.profiles.phone);
  return new;
end;
$$;


-- Customer phone numbers are login identities and must not be changed through profile edits.
create or replace function public.mixone_guard_customer_phone_change()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if old.role = 'customer' and new.phone is distinct from old.phone then
    raise exception 'رقم الهاتف الموثق لا يمكن تغييره من الملف الشخصي';
  end if;
  return new;
end;
$$;

drop trigger if exists mixone_guard_customer_phone_change_trigger on public.profiles;
create trigger mixone_guard_customer_phone_change_trigger
before update of phone on public.profiles
for each row execute function public.mixone_guard_customer_phone_change();

revoke all on function public.mixone_guard_customer_phone_change() from public;
