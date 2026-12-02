-- Uses the fixture created in verify_inventory_commands.py and rolls back all changes.
begin;
do $$
declare
  stock uuid := '00000000-0000-0000-0000-000000000201';
  jobs jsonb;
begin
  update private.email_notification_config set enabled = true, enabled_at = now(),
    sender_email = 'sender@example.org', recipient_email = 'admin@example.org',
    sender_confirmed_at = now(), recipient_confirmed_at = now();
  update public.inventory set amount = 80 where id = stock;
  update public.inventory set amount = 82 where id = stock;
  assert (select count(*) from public.notifications) = 1;
  assert public.email_worker_claim(10) = '[]'::jsonb;
  jobs := public.email_worker_claim(10, true);
  assert jsonb_array_length(jobs) = 1;
  assert jobs->0->>'eventType' = 'designated_quantity_approaching';
  assert jobs->0->>'eventRatio' = '0.8';
  assert public.email_worker_claim(10, true) = '[]'::jsonb;
  update public.inventory set amount = 100 where id = stock;
  assert (select count(*) from public.notifications) = 2;
  update public.inventory set amount = 90 where id = stock;
  assert (select count(*) from public.notifications) = 2;
  update public.inventory set amount = 70 where id = stock;
  update public.inventory set amount = 99.96 where id = stock;
  assert (select count(*) from public.notifications) = 3;
  jobs := public.email_worker_claim(10, true);
  assert exists (select 1 from jsonb_array_elements(jobs) j where j->>'eventRatio' = '0.9996');
  update public.settings set value = '0.6' where key = 'warning_ratio';
  update public.inventory set amount = 75 where id = stock;
  assert (select count(*) from public.notifications) = 3;
end;
$$;
rollback;
