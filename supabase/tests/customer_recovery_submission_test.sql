begin;

select plan(3);

-- Exercise the public submission RPC as anon. The random Yemen-style phone
-- keeps the test isolated; the transaction is rolled back at the end.
create temporary table recovery_submission_test_context (
  phone text primary key,
  first_result jsonb,
  second_result jsonb
) on commit drop;

grant select, insert, update on recovery_submission_test_context to anon;

insert into recovery_submission_test_context(phone)
values ('7' || lpad((floor(random() * 100000000)::bigint)::text, 8, '0'));

set local role anon;

insert into recovery_submission_test_context(phone, first_result)
select phone,
       public.mixone_submit_account_recovery_request(phone, 'email')
from recovery_submission_test_context;

update recovery_submission_test_context
set second_result = public.mixone_submit_account_recovery_request(phone, 'email');

reset role;

select is(
  (select first_result ->> 'duplicate' from recovery_submission_test_context),
  'false',
  'the first valid anonymous recovery request is accepted as new'
);

select is(
  (select second_result ->> 'duplicate' from recovery_submission_test_context),
  'true',
  'a repeated request for the same normalized phone and type is deduplicated'
);

select is(
  (
    select count(*)::integer
    from public.customer_recovery_requests r
    join recovery_submission_test_context t
      on r.phone = public.mixone_normalize_phone(t.phone)
    where r.request_type = 'email'
  ),
  1,
  'duplicate submissions create only one recovery request row'
);

select * from finish();

rollback;
