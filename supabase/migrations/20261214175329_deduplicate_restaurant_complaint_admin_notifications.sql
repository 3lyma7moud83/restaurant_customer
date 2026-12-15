begin;

-- The dedicated restaurant trigger already notifies active administrators.
-- Keep the generic route for recipients outside that trigger's eligibility.
do $migration$
begin
  if not exists (
    select 1
    from pg_catalog.pg_trigger
    where tgrelid = 'public.restaurant_complaints'::regclass
      and tgname = 'restaurant_complaints_notify_admin_tr'
      and tgfoid = 'public.notify_admin_restaurant_complaint()'::regprocedure
      and tgenabled in ('O', 'A')
      and not tgisinternal
  ) then
    raise exception 'Enabled dedicated restaurant complaint Admin trigger required';
  end if;
end;
$migration$;

create or replace function public.admin_notify_on_complaint_insert()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  row_data jsonb := to_jsonb(new);
  notification_title text := 'شكوى جديدة';
  notification_body text :=
    coalesce(nullif(row_data->>'title', ''), 'تم تسجيل شكوى جديدة.');
  notification_data jsonb := public.build_admin_notification_payload(
    row_data->>'id',
    tg_table_name,
    row_data->>'restaurant_id',
    coalesce(row_data->>'severity', 'normal'),
    coalesce(row_data->>'status', 'pending'),
    jsonb_build_object('complaint_id', row_data->>'id')
  );
begin
  if tg_relid = 'public.restaurant_complaints'::regclass then
    insert into public.admin_notifications (admin_id, title, body, type, data)
    select p.id, notification_title, notification_body, 'complaint_created',
           coalesce(notification_data, '{}'::jsonb)
    from public.profiles p
    where p.role in ('admin', 'management_admin')
      and coalesce(p.is_active, true)
      and not (p.role = 'admin' and coalesce(p.is_active, false));
  else
    perform public.notify_admins_on_event(
      notification_title, notification_body, 'complaint_created', notification_data
    );
  end if;
  return new;
end;
$function$;

-- The tenant guard is restrictive. A separate permissive SELECT policy is
-- needed for the Admin inbox to read notifications within that guard.
drop policy if exists admin_notifications_active_owner_select
  on public.admin_notifications;
create policy admin_notifications_active_owner_select
  on public.admin_notifications
  for select to authenticated
  using (
    admin_id = (select auth.uid())
    and public.is_current_active_admin()
  );

commit;
