-- Additive customer-only preferences. No order, payment, producer or FCM changes.
-- Validated against the read-only 2026-11-01 catalog; apply separately after review.
begin;
create table if not exists public.customer_favorites (
  user_id uuid not null references auth.users(id) on delete cascade,
  kind text not null check (kind in ('restaurant','item')),
  target_id uuid not null,
  created_at timestamptz not null default now(),
  primary key (user_id,kind,target_id)
);
-- Polymorphic target IDs intentionally have no FK: restaurant identity lives in
-- managers.restaurant_id, not a restaurants table. No names/prices are copied.
-- Dangling/deleted targets remain removable and are revalidated before ordering.
alter table public.customer_favorites enable row level security;
revoke all on public.customer_favorites from anon, authenticated;
grant select,insert,delete on public.customer_favorites to authenticated;
drop policy if exists customer_favorites_select_own on public.customer_favorites;
create policy customer_favorites_select_own on public.customer_favorites for select to authenticated using (user_id=(select auth.uid()));
drop policy if exists customer_favorites_insert_own on public.customer_favorites;
create policy customer_favorites_insert_own on public.customer_favorites for insert to authenticated with check (user_id=(select auth.uid()));
drop policy if exists customer_favorites_delete_own on public.customer_favorites;
create policy customer_favorites_delete_own on public.customer_favorites for delete to authenticated using (user_id=(select auth.uid()));

create table if not exists public.customer_notification_reads (
  user_id uuid not null references auth.users(id) on delete cascade,
  source_kind text not null check(source_kind in ('customer','generic')),
  notification_id uuid not null,
  read_at timestamptz not null default now(),
  primary key(user_id,source_kind,notification_id)
);
alter table public.customer_notification_reads enable row level security;
revoke all on public.customer_notification_reads from anon,authenticated;
grant select,insert on public.customer_notification_reads to authenticated;
drop policy if exists customer_notification_reads_select_own on public.customer_notification_reads;
create policy customer_notification_reads_select_own on public.customer_notification_reads for select to authenticated using (user_id=(select auth.uid()));
drop policy if exists customer_notification_reads_insert_own on public.customer_notification_reads;
create policy customer_notification_reads_insert_own on public.customer_notification_reads for insert to authenticated with check (
  user_id=(select auth.uid()) and (
    (source_kind='customer' and exists(select 1 from public.customer_notifications n where n.id=customer_notification_reads.notification_id and n.customer_user_id=(select auth.uid())))
    or (source_kind='generic' and exists(select 1 from public.notifications n where n.id=customer_notification_reads.notification_id and (n.user_id=(select auth.uid()) or n.recipient_user_id=(select auth.uid()))))
  )
);
-- INSERT events only are consumed by the inbox. Existing FCM producer unchanged.
do $migration$ begin
  if exists(select 1 from pg_publication where pubname='supabase_realtime') and not exists(
    select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='customer_notifications'
  ) then alter publication supabase_realtime add table public.customer_notifications; end if;
end $migration$;
commit;
