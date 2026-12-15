begin;

create or replace function public.report_delivery_issue(
  p_order_id uuid,
  p_reason text,
  p_authoritative_state_version bigint default null,
  p_order_version bigint default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  actor_id uuid := auth.uid();
  target_order public.orders%rowtype;
  reason text := btrim(p_reason);
  complaint_id uuid;
  complaint_title constant text := 'اعتراض على التسليم';
begin
  if actor_id is null then
    raise exception 'not_authenticated' using errcode = '42501';
  end if;

  if reason is null or char_length(reason) not between 1 and 1000 then
    raise exception 'invalid_delivery_issue_reason' using errcode = '22023';
  end if;

  -- Use the same row lock as delivery confirmation to serialize both actions.
  select * into target_order
  from public.orders
  where id = p_order_id and customer_id = actor_id
  for update;

  if not found then
    raise exception 'order_forbidden' using errcode = '42501';
  end if;

  -- A caller retry after a lost response should not create another complaint.
  select c.id into complaint_id
  from public.restaurant_complaints c
  where c.order_id = target_order.id
    and c.restaurant_id = target_order.restaurant_id
    and c.customer_id = actor_id and c.user_id = actor_id
    and c.title = complaint_title and c.message = reason
  order by c.created_at nulls last, c.id
  limit 1;

  if complaint_id is not null then
    return jsonb_build_object('ok', true, 'complaint_id', complaint_id);
  end if;

  if lower(replace(coalesce(btrim(target_order.status), ''), '-', '_'))
     not in ('awaiting_customer_confirmation', 'customer_waiting_confirmation') then
    raise exception 'invalid_order_state' using errcode = '22023';
  end if;

  if (p_authoritative_state_version is not null
      and target_order.authoritative_state_version is distinct from p_authoritative_state_version)
     or (p_order_version is not null
      and target_order.order_version is distinct from p_order_version) then
    raise exception 'stale_order_state' using errcode = 'PT409';
  end if;

  insert into public.restaurant_complaints (
    order_id, restaurant_id, customer_id, user_id, title, message, status
  ) values (
    target_order.id, target_order.restaurant_id, actor_id, actor_id,
    complaint_title, reason, 'pending'
  )
  returning id into complaint_id;

  return jsonb_build_object('ok', true, 'complaint_id', complaint_id);
end;
$function$;

revoke all on function public.report_delivery_issue(uuid, text, bigint, bigint)
  from public, anon, authenticated;
grant execute on function public.report_delivery_issue(uuid, text, bigint, bigint)
  to authenticated;

commit;
