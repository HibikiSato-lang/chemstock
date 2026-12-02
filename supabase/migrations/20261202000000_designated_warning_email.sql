-- Preserve unrounded ratios for messages close to a threshold.
alter table public.notifications
  alter column ratio type numeric,
  add column warning_ratio numeric,
  drop constraint notifications_type_check,
  add constraint notifications_type_check check (
    type = 'designated_quantity_exceeded' or
    (type = 'designated_quantity_approaching' and warning_ratio is not null
     and warning_ratio > 0 and ratio >= warning_ratio and ratio < 1)
  );

create table private.designated_warning_state (
  singleton boolean primary key default true check (singleton),
  below_warning boolean not null
);
revoke all on private.designated_warning_state from public, anon, authenticated, service_role;
insert into private.designated_warning_state (below_warning)
  select total_ratio < value::numeric from private.designated_quantity_status
  cross join public.settings where key = 'warning_ratio';

-- Changing the configured threshold establishes a new baseline without mailing.
create function private.reset_warning_baseline() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update private.designated_warning_state set below_warning =
    (select total_ratio < new.value::numeric from private.designated_quantity_status)
    where singleton;
  return null;
end;
$$;
revoke all on function private.reset_warning_baseline() from public, anon, authenticated;
create trigger reset_warning_baseline after update of value on public.settings
  for each row when (new.key = 'warning_ratio' and old.value is distinct from new.value)
  execute function private.reset_warning_baseline();
update public.settings set description = '接近表示と接近通知の警告倍率' where key = 'warning_ratio';

create or replace function private.recheck_designated_quantity()
returns trigger
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_ratio numeric;
  v_armed boolean;
  v_warning numeric;
  v_was_below boolean;
begin
  select total_ratio into v_ratio from private.designated_quantity_status;

  select value::numeric into strict v_warning from public.settings where key = 'warning_ratio';
  select below_warning into strict v_was_below from private.designated_warning_state
    where singleton for update;
  if v_was_below and v_ratio >= v_warning and v_ratio < 1 then
    insert into public.notifications (type, ratio, warning_ratio, message)
    values ('designated_quantity_approaching', v_ratio, v_warning,
            pg_catalog.format('指定数量に接近しました（警告値 %s 倍）', v_warning));
  end if;
  update private.designated_warning_state set below_warning = v_ratio < v_warning
    where singleton and below_warning <> (v_ratio < v_warning);

  if v_ratio < 1 then
    update public.settings set value = 'true' where key = 'dq_arm_over';
    if not found then
      raise exception 'dq_arm_over setting is missing';
    end if;
    return null;
  end if;

  select value::boolean into v_armed from public.settings where key = 'dq_arm_over';
  if not found then
    raise exception 'dq_arm_over setting is missing';
  end if;

  if v_armed then
    insert into public.notifications (type, ratio, message, status)
    values (
      'designated_quantity_exceeded',
      v_ratio,
      pg_catalog.format('指定数量の倍数が %s になり、1.0以上となりました', round(v_ratio, 2)),
      'unread'
    ) on conflict do nothing;
    update public.settings set value = 'false' where key = 'dq_arm_over';
  end if;
  return null;
end;
$$;

create function public.email_worker_claim(p_limit integer, p_include_approaching boolean)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_config private.email_notification_config%rowtype;
  v_limit integer;
  v_result jsonb;
begin
  v_limit := least(greatest(coalesce(p_limit, 10), 1), 20);
  select * into v_config from private.email_notification_config where singleton;
  if not found or not v_config.enabled then
    return '[]'::jsonb;
  end if;

  -- notifications is the durable source. Polling after commit means an email
  -- service outage cannot roll back inventory or the in-app notification.
  insert into private.email_notification_deliveries
    (notification_id, recipient_email, sender_email, event_ratio, event_at)
  select n.id, v_config.recipient_email, v_config.sender_email, n.ratio, n.notified_at
  from public.notifications n
  where (n.type = 'designated_quantity_exceeded' or p_include_approaching)
    and n.notified_at >= v_config.enabled_at
    and not exists (
      select 1 from private.email_notification_deliveries d
      where d.notification_id = n.id
    )
  order by n.notified_at, n.id
  limit v_limit
  on conflict (notification_id) do nothing;

  -- Graph sendMail has no documented idempotency key. An expired lease may
  -- have sent successfully, so never send it again automatically.
  update private.email_notification_deliveries d
     set status = 'failed', last_error_code = 'UNKNOWN_SEND_OUTCOME',
         lease_token = null, lease_until = null,
         updated_at = pg_catalog.clock_timestamp()
   where d.status = 'sending' and d.lease_until < pg_catalog.clock_timestamp();

  update private.email_notification_deliveries d
     set status = 'failed', last_error_code = 'ENABLE_EPOCH_CHANGED',
         updated_at = pg_catalog.clock_timestamp()
   where d.status in ('pending', 'retry') and d.event_at < v_config.enabled_at;

  update private.email_notification_deliveries d
     set status = 'failed', last_error_code = 'EVENT_EXPIRED',
         lease_token = null, lease_until = null,
         updated_at = pg_catalog.clock_timestamp()
   where d.status in ('pending', 'retry')
     and d.event_at < pg_catalog.clock_timestamp() - interval '24 hours';

  with due as (
    select d.id
    from private.email_notification_deliveries d
    join public.notifications n on n.id = d.notification_id
    where (p_include_approaching or n.type = 'designated_quantity_exceeded')
      and d.status in ('pending', 'retry')
      and d.next_attempt_at <= pg_catalog.clock_timestamp()
      and d.event_at >= v_config.enabled_at
    order by d.next_attempt_at, d.id
    for update of d skip locked
    limit v_limit
  ), claimed as (
    update private.email_notification_deliveries d
       set status = 'sending', attempt_count = d.attempt_count + 1,
           lease_token = gen_random_uuid(),
           lease_until = pg_catalog.clock_timestamp() + interval '2 minutes',
           updated_at = pg_catalog.clock_timestamp()
      from due
     where d.id = due.id
     returning d.id, d.notification_id, d.recipient_email, d.sender_email,
               d.event_ratio, d.event_at, d.lease_token
  )
  select coalesce(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
    'id', claimed.id, 'notificationId', notification_id,
    'recipientEmail', recipient_email, 'senderEmail', sender_email,
    'eventRatio', case when p_include_approaching then to_jsonb(trim_scale(n.ratio)::text)
                       else to_jsonb(claimed.event_ratio) end,
    'eventType', n.type,
    'warningRatio', trim_scale(n.warning_ratio)::text,
    'eventAt', event_at, 'leaseToken', lease_token
  )), '[]'::jsonb) into v_result from claimed join public.notifications n on n.id = claimed.notification_id;
  return v_result;
end;
$$;


revoke all on function public.email_worker_claim(integer, boolean) from public, anon, authenticated;
grant execute on function public.email_worker_claim(integer, boolean) to service_role;

-- Older workers and the Graph provider only claim exceeded notifications.
create or replace function public.email_worker_claim(p_limit integer default 10)
returns jsonb language sql security definer set search_path = '' as $$
  select public.email_worker_claim(p_limit, false);
$$;
