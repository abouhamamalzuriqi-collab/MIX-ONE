-- MIX ONE: harden the public recovery-submission RPC.
-- Replaces the SECURITY DEFINER function from migration 014 with an empty
-- search_path so untrusted schemas cannot shadow built-in functions.
-- This preserves the existing request contract and 10-minute per-phone guard.
-- It does not replace gateway-level/IP-based abuse controls.

create or replace function public.mixone_submit_account_recovery_request(
  p_phone text,
  p_request_type text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_digits text := pg_catalog.regexp_replace(
    pg_catalog.coalesce(p_phone, ''),
    '[^0-9]',
    '',
    'g'
  );
  v_phone text;
  v_type text := pg_catalog.lower(pg_catalog.btrim(pg_catalog.coalesce(p_request_type, '')));
begin
  v_phone := case
    when v_digits like '00967%' then pg_catalog.substr(v_digits, 3)
    when v_digits like '0%' and pg_catalog.length(v_digits) = 10
      then '967' || pg_catalog.substr(v_digits, 2)
    when pg_catalog.length(v_digits) = 9 and v_digits like '7%'
      then '967' || v_digits
    else v_digits
  end;

  if pg_catalog.length(v_phone) < 7 or pg_catalog.length(v_phone) > 20 then
    raise exception 'يرجى إدخال رقم هاتف صحيح';
  end if;

  if v_type not in ('password', 'email') then
    raise exception 'نوع طلب الاستعادة غير صحيح';
  end if;

  -- Serialize submissions for the same normalized phone and request type.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_phone || ':' || v_type, 0)
  );

  if exists (
    select 1
    from public.customer_recovery_requests r
    where r.phone = v_phone
      and r.request_type = v_type
      and r.status in ('pending', 'processing', 'verified')
      and r.created_at > pg_catalog.now() - interval '10 minutes'
  ) then
    return pg_catalog.jsonb_build_object('accepted', true, 'duplicate', true);
  end if;

  insert into public.customer_recovery_requests(phone, request_type)
  values (v_phone, v_type);

  return pg_catalog.jsonb_build_object('accepted', true, 'duplicate', false);
end;
$$;

revoke all on function public.mixone_submit_account_recovery_request(text, text)
  from public;
grant execute on function public.mixone_submit_account_recovery_request(text, text)
  to anon, authenticated;
