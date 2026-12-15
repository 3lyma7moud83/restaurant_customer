-- Customer restaurant discovery: one authoritative location row per restaurant.
-- Do not deploy this file together with unrelated local migrations.
begin;

-- The public signal contains no manager fields, coordinates, customer IDs or
-- order data. The existing restaurant_locations table remains the location
-- authority and is deliberately NOT added to the Realtime publication.
create table if not exists public.customer_restaurant_feed_revision (
  id smallint primary key check (id = 1),
  revision bigint not null default 0 check (revision >= 0),
  changed_at timestamptz not null default now()
);

insert into public.customer_restaurant_feed_revision (id, revision)
values (1, 0)
on conflict (id) do nothing;

alter table public.customer_restaurant_feed_revision enable row level security;
revoke all on public.customer_restaurant_feed_revision from public, anon, authenticated;
grant select on public.customer_restaurant_feed_revision to authenticated;

do $policy$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename = 'customer_restaurant_feed_revision'
      and policyname = 'customer_restaurant_feed_authenticated_read'
  ) then
    create policy customer_restaurant_feed_authenticated_read
      on public.customer_restaurant_feed_revision
      for select to authenticated using (true);
  end if;
end;
$policy$;

-- This function is internal to the three triggers below. SECURITY DEFINER is
-- needed because no client role has write access to the revision table.
create or replace function public.bump_customer_restaurant_feed_revision()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if tg_table_name = 'restaurant_locations' and tg_op = 'UPDATE' then
    if row(new.lat, new.lng) is not distinct from row(old.lat, old.lng) then
      return new;
    end if;
  elsif tg_table_name = 'managers' and tg_op = 'UPDATE' then
    if row(new.restaurant_id, new.name, new.image_url,
           new.restaurant_type, new.phone, new.address, new.full_address,
           new.location_address, new.street_address, new.street,
           new.district, new.city, new.area, new.governorate,
           new.service_radius_meters, new.is_paused,
           new.open_time, new.close_time)
       is not distinct from
       row(old.restaurant_id, old.name, old.image_url,
           old.restaurant_type, old.phone, old.address, old.full_address,
           old.location_address, old.street_address, old.street,
           old.district, old.city, old.area, old.governorate,
           old.service_radius_meters, old.is_paused,
           old.open_time, old.close_time) then
      return new;
    end if;
  elsif tg_table_name = 'profiles' then
    if row(new.role, new.is_active) is not distinct from
       row(old.role, old.is_active) then
      return new;
    end if;
    if not exists (
      select 1 from public.managers m where m.user_id = new.id
    ) then
      return new;
    end if;
  end if;

  update public.customer_restaurant_feed_revision
     set revision = revision + 1,
         changed_at = clock_timestamp()
   where id = 1;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$function$;
revoke all on function public.bump_customer_restaurant_feed_revision()
  from public, anon, authenticated;

drop trigger if exists trg_customer_restaurant_feed_location
  on public.restaurant_locations;
create trigger trg_customer_restaurant_feed_location
after insert or update or delete on public.restaurant_locations
for each row execute function public.bump_customer_restaurant_feed_revision();

drop trigger if exists trg_customer_restaurant_feed_manager
  on public.managers;
create trigger trg_customer_restaurant_feed_manager
after insert or update or delete on public.managers
for each row execute function public.bump_customer_restaurant_feed_revision();

drop trigger if exists trg_customer_restaurant_feed_profile
  on public.profiles;
create trigger trg_customer_restaurant_feed_profile
after update of role, is_active on public.profiles
for each row execute function public.bump_customer_restaurant_feed_revision();

-- Current self-update RLS permits a manager to change restaurant_id and then
-- gain access through the membership-based location policy. Keep legitimate
-- administrator reassignment subject to the existing administrator RLS.
create or replace function public.guard_manager_restaurant_assignment()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $function$
begin
  if new.restaurant_id is distinct from old.restaurant_id
     and auth.uid() = old.user_id then
    raise exception 'manager_restaurant_reassignment_admin_required'
      using errcode = '42501';
  end if;
  return new;
end;
$function$;
revoke all on function public.guard_manager_restaurant_assignment()
  from public, anon, authenticated;

drop trigger if exists trg_guard_manager_restaurant_assignment
  on public.managers;
create trigger trg_guard_manager_restaurant_assignment
before update of restaurant_id on public.managers
for each row execute function public.guard_manager_restaurant_assignment();

-- Existing Manager releases write coordinates to managers. Treat their old
-- mirror as an optimistic concurrency token: a stale mirror cannot replace a
-- newer authoritative location. A restaurant reassignment keeps both location
-- rows and aligns the manager mirror with the destination when it exists.
create or replace function public.sync_legacy_manager_coordinates()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $function$
declare
  v_location public.restaurant_locations%rowtype;
begin
  if new.lat not between -90 and 90 or new.lng not between -180 and 180 then
    raise exception 'invalid_restaurant_location' using errcode = '22023';
  end if;

  select * into v_location
    from public.restaurant_locations
   where restaurant_id = new.restaurant_id;

  if tg_op = 'UPDATE'
     and new.restaurant_id is distinct from old.restaurant_id then
    if not found then
      -- Coordinates inherited from the old restaurant are not evidence of
      -- the new restaurant's location. Require an explicit pair in this write.
      if row(new.lat, new.lng) is not distinct from row(old.lat, old.lng) then
        raise exception 'destination_restaurant_location_required'
          using errcode = '22023';
      end if;
      insert into public.restaurant_locations (restaurant_id, lat, lng, updated_at)
      values (new.restaurant_id, new.lat, new.lng, now());
      return new;
    end if;
  elsif not found then
    insert into public.restaurant_locations (restaurant_id, lat, lng, updated_at)
    values (new.restaurant_id, new.lat, new.lng, now())
    on conflict (restaurant_id) do nothing;
    return new;
  end if;

  if tg_op = 'INSERT'
     or new.restaurant_id is distinct from old.restaurant_id then
    if row(new.lat, new.lng) is distinct from
       row(v_location.lat, v_location.lng) then
      if (tg_op = 'INSERT'
          or row(new.lat, new.lng) is distinct from
             row(old.lat, old.lng))
         and not (abs(new.lat - v_location.lat) <= 1e-12
                  and abs(new.lng - v_location.lng) <= 1e-12) then
        raise exception 'destination_restaurant_location_conflict'
          using errcode = '40001';
      end if;
      -- The destination row wins. This nested coordinate-only update does
      -- not bump the manager metadata revision or change the location row.
      update public.managers
         set lat = v_location.lat, lng = v_location.lng
       where user_id = new.user_id;
    end if;
    return new;
  end if;

  if row(new.lat, new.lng) is not distinct from
     row(v_location.lat, v_location.lng) then
    return new;
  end if;
  -- Ignore only sub-micrometre floating-point serialization drift in the
  -- old mirror; any material difference means another location edit won.
  if row(old.lat, old.lng) is distinct from
     row(v_location.lat, v_location.lng)
     and not (old.lat is not null and old.lng is not null
              and abs(old.lat - v_location.lat) <= 1e-12
              and abs(old.lng - v_location.lng) <= 1e-12) then
    raise exception 'stale_manager_location_mirror'
      using errcode = '40001';
  end if;
  update public.restaurant_locations
     set lat = new.lat, lng = new.lng, updated_at = now()
   where restaurant_id = new.restaurant_id;
  return new;
end;
$function$;
revoke all on function public.sync_legacy_manager_coordinates()
  from public, anon, authenticated;

drop trigger if exists trg_sync_new_manager_coordinates on public.managers;
create trigger trg_sync_new_manager_coordinates
after insert on public.managers
for each row
when (new.restaurant_id is not null and new.lat is not null
      and new.lng is not null)
execute function public.sync_legacy_manager_coordinates();

drop trigger if exists trg_sync_legacy_manager_coordinates on public.managers;
create trigger trg_sync_legacy_manager_coordinates
after update of restaurant_id, lat, lng on public.managers
for each row
when (new.restaurant_id is not null and new.lat is not null
      and new.lng is not null
      and (new.restaurant_id is distinct from old.restaurant_id
           or new.lat is distinct from old.lat
           or new.lng is distinct from old.lng))
execute function public.sync_legacy_manager_coordinates();

-- Backfill only restaurants that have no location row and exactly one
-- unambiguous coordinate pair. Existing rows and all conflicts are preserved.
insert into public.restaurant_locations (restaurant_id, lat, lng)
select m.restaurant_id, min(m.lat), min(m.lng)
from public.managers m
where m.restaurant_id is not null
group by m.restaurant_id
having count(*) = count(m.lat)
   and count(*) = count(m.lng)
   and count(distinct row(m.lat, m.lng)) = 1
on conflict (restaurant_id) do nothing;

-- Manager Editor uses one transaction for location and manager metadata.
-- Invoker privileges and existing table RLS are enforced on both writes.
create or replace function public.save_restaurant_location(
  p_restaurant_id uuid,
  p_lat double precision,
  p_lng double precision,
  p_address text,
  p_service_radius_meters integer
)
returns void
language plpgsql
security invoker
set search_path = ''
as $function$
begin
  if p_restaurant_id is null or p_lat is null or p_lng is null
     or p_lat not between -90 and 90
     or p_lng not between -180 and 180
     or (p_lat = 0 and p_lng = 0)
     or p_service_radius_meters is null
     or p_service_radius_meters not between 1000 and 20000 then
    raise exception 'invalid_restaurant_location' using errcode = '22023';
  end if;

  if auth.uid() is null
     or not public.rls_is_manager_of_restaurant(p_restaurant_id) then
    raise exception 'manager_restaurant_access_required' using errcode = '42501';
  end if;

  insert into public.restaurant_locations (restaurant_id, lat, lng, updated_at)
  values (p_restaurant_id, p_lat, p_lng, now())
  on conflict (restaurant_id) do update
    set lat = excluded.lat,
        lng = excluded.lng,
        updated_at = excluded.updated_at
  where public.restaurant_locations.lat is distinct from excluded.lat
     or public.restaurant_locations.lng is distinct from excluded.lng;

  update public.managers
     set lat = p_lat, lng = p_lng,
         address = btrim(coalesce(p_address, '')),
         full_address = btrim(coalesce(p_address, '')),
         service_radius_meters = p_service_radius_meters
   where user_id = auth.uid()
     and restaurant_id = p_restaurant_id;
  if not found then
    raise exception 'manager_restaurant_access_required' using errcode = '42501';
  end if;

end;
$function$;
revoke all on function public.save_restaurant_location(
  uuid, double precision, double precision, text, integer)
  from public, anon;
grant execute on function public.save_restaurant_location(
  uuid, double precision, double precision, text, integer)
  to authenticated;

-- Add only the sanitized revision signal; do not publish managers or raw
-- restaurant_locations. The guard makes reapplying this migration safe.
do $publication$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'customer_restaurant_feed_revision'
  ) then
    alter publication supabase_realtime
      add table public.customer_restaurant_feed_revision;
  end if;
end;
$publication$;

commit;
