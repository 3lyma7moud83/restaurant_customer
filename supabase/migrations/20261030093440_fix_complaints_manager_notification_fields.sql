-- Review-only migration. Apply only after separate production approval.
-- The function serves both public.complaints and public.restaurant_complaints.
-- Keep the existing trigger definitions, recipients, event types and payload keys.
CREATE OR REPLACE FUNCTION public.notify_manager_customer_complaint()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_manager record;
  v_type text;
  v_title text;
  v_body text;
  v_new jsonb := to_jsonb(new);
  v_old jsonb;
  v_order_id_text text;
  v_order_id uuid;
begin
  if tg_op = 'UPDATE' then
    v_old := to_jsonb(old);
    if v_new->>'status' is not distinct from v_old->>'status'
       and coalesce(v_new->>'title', v_new->>'complaint_title') is not distinct from coalesce(v_old->>'title', v_old->>'complaint_title')
       and coalesce(v_new->>'message', v_new->>'complaint_message') is not distinct from coalesce(v_old->>'message', v_old->>'complaint_message') then
      return new;
    end if;
  end if;
  -- complaints has no order_id. restaurant_complaints stores a UUID; legacy
  -- text values in a future compatible row must never abort complaint saving.
  v_order_id_text := nullif(btrim(v_new->>'order_id'), '');
  if v_order_id_text is not null
     and pg_catalog.pg_input_is_valid(v_order_id_text, 'uuid') then
    v_order_id := v_order_id_text::uuid;
  end if;
  v_type := case when tg_op = 'INSERT' then 'customer_complaint' else 'customer_complaint_updated' end;
  v_title := case when tg_op = 'INSERT' then 'لديك شكوى جديدة' else 'تم تحديث شكوى' end;
  v_body := case
    when tg_op = 'INSERT' then coalesce(nullif(btrim(coalesce(v_new->>'message', v_new->>'complaint_message')), ''), 'تم إرسال شكوى جديدة.')
    else 'تم تحديث حالة أو تفاصيل شكوى موجودة.'
  end;
  for v_manager in
    select distinct m.user_id
    from public.managers m
    join public.profiles p on p.id = m.user_id
    where m.restaurant_id = new.restaurant_id
      and p.role = 'manager'
      and coalesce(p.is_active, true)
  loop
    perform public.create_manager_notification(
      v_manager.user_id, v_title, v_body, v_type,
      jsonb_build_object(
        'complaint_id', new.id,
        'order_id', v_order_id,
        'restaurant_id', new.restaurant_id,
        'screen', 'complaints'
      )
    );
  end loop;
  return new;
end;
$function$;
