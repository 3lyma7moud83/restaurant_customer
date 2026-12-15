import { PGlite } from '@electric-sql/pglite';
import { readFile } from 'node:fs/promises';
import assert from 'node:assert/strict';

// Offline PostgreSQL: synthetic IDs only, no Supabase URL or credentials.
// Function bodies, complaint trigger bindings, and RLS predicates are a
// read-only snapshot of the live catalog captured on 2026-10-30.
const fixture = JSON.parse(await readFile(new URL('./fixtures/live_complaint_schema_20261030.json', import.meta.url), 'utf8'));
const migration = await readFile(new URL('../migrations/20261030093440_fix_complaints_manager_notification_fields.sql', import.meta.url), 'utf8');
const db = new PGlite();
const results = [];
const ids = {
  customer: '00000000-0000-4000-8000-000000000001',
  other: '00000000-0000-4000-8000-000000000002',
  manager: '00000000-0000-4000-8000-000000000003',
  secondManager: '00000000-0000-4000-8000-000000000004',
  otherManager: '00000000-0000-4000-8000-000000000005',
  restaurant: '00000000-0000-4000-8000-000000000006',
  otherRestaurant: '00000000-0000-4000-8000-000000000007',
  order: '00000000-0000-4000-8000-000000000008',
};
const uuid = n => `00000000-0000-4000-8000-${String(n).padStart(12, '0')}`;
const fn = name => {
  const found = fixture.functions.find(item => item.proname === name);
  assert.ok(found, `Missing live function snapshot: ${name}`);
  return found;
};
const count = async (table, where = 'true') =>
  (await db.query(`select count(*)::integer n from ${table} where ${where}`)).rows[0].n;
const check = (name, test) => { test(); results.push({test: name, status: 'PASS'}); };
const setUser = async id => db.query("select set_config('request.jwt.claim.sub',$1,false)", [id]);
const errorCode = async (sql, code) => {
  try { await db.exec(sql); assert.fail(`Expected SQLSTATE ${code}`); }
  catch (error) { assert.equal(error.code, code, error.message); }
};

try {
  await db.exec(`
    create schema auth;
    create role authenticated;
    create role anon;
    create role service_role;
    create table auth.users(id uuid primary key);
    create function auth.uid() returns uuid language sql stable as $$
      select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
    $$;
    create function auth.jwt() returns jsonb language sql stable as $$
      select coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb
    $$;
    grant usage on schema auth, public to anon, authenticated, service_role;
    grant execute on function auth.uid(), auth.jwt() to anon, authenticated;
    create table public.profiles(id uuid primary key, role text not null, is_active boolean);
    create table public.managers(user_id uuid primary key, restaurant_id uuid);
    create table public.complaints(
      id uuid primary key default gen_random_uuid(),
      user_id uuid references auth.users(id), customer_name text not null,
      customer_phone text, restaurant_id uuid, complaint_title text not null,
      complaint_message text not null, status text not null default 'pending',
      created_at timestamptz default now(), updated_at timestamptz default now()
    );
    create table public.restaurant_complaints(
      id uuid primary key default gen_random_uuid(), restaurant_id uuid not null,
      customer_id uuid, user_id uuid, order_id uuid, title text not null,
      message text not null, status text default 'new', priority text default 'medium',
      admin_reply text
    );
    create table public.manager_notifications(
      id uuid primary key default gen_random_uuid(), manager_id uuid not null references auth.users(id),
      title text not null, body text not null, type text not null,
      data jsonb not null default '{}'::jsonb, is_read boolean not null default false,
      created_at timestamptz not null default now(),
      constraint manager_notifications_type_check check(type in
        ('subscription_status_changed','customer_complaint','customer_complaint_updated',
         'support_message','manager_payment_status_changed','unpaid_daily_reminder',
         'order_created','order_status_changed','staff_created','staff_status_changed','system_update'))
    );
    create table public.admin_notification_capture(id uuid default gen_random_uuid(), complaint_id text);
    create function public.notify_admins_on_event(text,text,text,jsonb) returns void language sql as $$
      insert into public.admin_notification_capture(complaint_id) values ($4->>'complaint_id')
    $$;
    create function public.build_admin_notification_payload(text,text,text,text,text,jsonb)
      returns jsonb language sql as $$ select $6 $$;
    alter table public.complaints enable row level security;
    alter table public.manager_notifications enable row level security;
    grant select,insert,update,delete on public.complaints, public.manager_notifications to anon,authenticated;
    grant select on public.profiles to authenticated;
  `);
  for (const id of Object.values(ids).slice(0, 5)) {
    await db.query('insert into auth.users(id) values ($1)', [id]);
  }
  await db.query('insert into public.managers values ($1,$2),($3,$2),($4,$5)',
    [ids.manager, ids.restaurant, ids.secondManager, ids.otherManager, ids.otherRestaurant]);
  await db.query("insert into public.profiles values ($1,'manager',true),($2,'manager',true),($3,'manager',true)",
    [ids.manager, ids.secondManager, ids.otherManager]);
  for (const name of ['is_admin_user', 'create_manager_notification', 'notify_manager_customer_complaint', 'admin_notify_on_complaint_insert']) {
    await db.exec(fn(name).definition);
  }
  // Exact live ACL snapshot: postgres owner and service_role may EXECUTE;
  // anon/authenticated may not invoke these privileged functions directly.
  for (const name of ['create_manager_notification', 'notify_manager_customer_complaint']) {
    const signature = `public.${fn(name).signature}`;
    assert.deepEqual(fn(name).acl.sort(), ['postgres=X/postgres','service_role=X/postgres']);
    await db.exec(`revoke all on function ${signature} from public, anon, authenticated`);
    await db.exec(`grant execute on function ${signature} to service_role`);
  }
  // Install the actual live RLS predicates, not permissive replacement policies.
  for (const policy of fixture.policies) {
    assert.deepEqual(policy.roles, ['authenticated']);
    const using = policy.qual == null ? '' : ` using (${policy.qual})`;
    const checkSql = policy.with_check == null ? '' : ` with check (${policy.with_check})`;
    await db.exec(`create policy "${policy.policyname}" on public.${policy.tablename}
      for ${policy.cmd.toLowerCase()} to authenticated${using}${checkSql}`);
  }
  await db.exec(`create trigger trg_admin_notify_complaint_insert_v2
    after insert on public.complaints for each row
    execute function public.admin_notify_on_complaint_insert()`);
  for (const binding of fixture.triggers) await db.exec(binding.definition);
  check('Live schema: complaints omits order_id/title/message; restaurant_complaints has typed UUID order_id', () => {
    assert.match(migration, /to_jsonb\(new\)/i);
    assert.match(fn('notify_manager_customer_complaint').definition, /new\.title/);
  });
  check('create_manager_notification signature, SECURITY DEFINER and empty search_path', () => {
    assert.equal(fn('create_manager_notification').signature, 'create_manager_notification(uuid,text,text,text,jsonb)');
    assert.match(fn('create_manager_notification').definition, /SECURITY DEFINER[\s\S]*SET search_path TO ''/);
  });
  await db.exec('set role authenticated');
  await setUser(ids.customer);
  const first = `insert into public.complaints(id,user_id,customer_name,customer_phone,restaurant_id,complaint_title,complaint_message)
    values ('${uuid(100)}','${ids.customer}','Customer','01000000000','${ids.restaurant}','Title','Complaint body')`;
  await errorCode(first, '42703');
  check('Original trigger reproduces missing NEW.title, without saving a row', () => {});
  await db.exec('reset role');
  assert.equal(await count('public.complaints'), 0);
  assert.equal(await count('public.manager_notifications'), 0);
  await db.exec(migration);
  await db.exec(migration);
  check('Exact migration executes twice with retained EXECUTE ACL', () => {});
  assert.equal((await db.query("select has_function_privilege('authenticated','public.create_manager_notification(uuid,text,text,text,jsonb)','EXECUTE') allowed")).rows[0].allowed,false);
  assert.equal((await db.query("select has_function_privilege('service_role','public.create_manager_notification(uuid,text,text,text,jsonb)','EXECUTE') allowed")).rows[0].allowed,true);
  await db.exec('set role authenticated');
  await setUser(ids.customer);
  await db.exec(first);
  check('Customer own INSERT with complaint_title/complaint_message, no order_id', () => {});
  assert.equal(await count('public.complaints'), 1);
  await db.exec('reset role');
  let customerNotices = (await db.query("select * from public.manager_notifications where type='customer_complaint' order by manager_id")).rows;
  check('One insert produces one notice per active manager of the same restaurant', () => {
    assert.equal(customerNotices.length, 2);
    assert.deepEqual(customerNotices.map(x => x.manager_id), [ids.manager,ids.secondManager]);
    for (const n of customerNotices) {
      assert.equal(n.body,'Complaint body');
      assert.equal(n.data.order_id,null);
      assert.equal(n.data.restaurant_id,ids.restaurant);
      assert.equal(n.data.complaint_id,uuid(100));
      assert.equal(n.data.screen,'complaints');
    }
  });
  check('No notice sent to another restaurant', () => {
    assert.ok(!customerNotices.some(x => x.manager_id === ids.otherManager));
  });
  await db.exec('set role authenticated');
  await setUser(ids.customer);
  await errorCode(first.replace(uuid(100),uuid(101)).replace(ids.customer,ids.other), '42501');
  check('Copied production RLS rejects cross-user INSERT', () => {});
  await setUser(ids.other);
  assert.equal(await count('public.complaints'), 0);
  await setUser(ids.customer);
  assert.equal(await count('public.complaints'), 1);
  check('Copied production RLS allows own SELECT and hides other customer rows', () => {});
  await db.exec('reset role; set role anon');
  await errorCode(first.replace(uuid(100),uuid(102)), '42501');
  assert.equal(await count('public.complaints'), 0);
  check('Copied production RLS rejects anonymous INSERT/SELECT', () => {});
  await db.exec('reset role; set role authenticated');
  await setUser(ids.customer);
  assert.equal(await count('public.manager_notifications'), 0);
  assert.equal((await db.query("select has_function_privilege('authenticated','public.create_manager_notification(uuid,text,text,text,jsonb)','EXECUTE') allowed")).rows[0].allowed,false);
  await setUser(ids.manager);
  assert.equal(await count('public.manager_notifications'), 1);
  await setUser(ids.otherManager);
  assert.equal(await count('public.manager_notifications'), 0);
  check('Manager notification SELECT/EXECUTE permissions match production', () => {});
  await setUser(ids.manager);
  await errorCode(`insert into public.manager_notifications(manager_id,title,body,type,data)
    values ('${ids.manager}','Forged','Forged','customer_complaint','{}')`, '42501');
  await errorCode(`select public.create_manager_notification('${ids.manager}','Forged','Forged','customer_complaint','{}')`, '42501');
  check('Authenticated manager cannot directly insert or invoke privileged notification function', () => {});
  await db.exec('reset role');
  // PostgreSQL's typed UUID order_id guarantees valid values; null is valid too.
  const restaurantInsert = `insert into public.restaurant_complaints
    (id,restaurant_id,customer_id,user_id,order_id,title,message)
    values ('${uuid(200)}','${ids.restaurant}','${ids.customer}','${ids.customer}','${ids.order}','Restaurant title','Restaurant message')`;
  await db.exec(restaurantInsert);
  let next = (await db.query(`select * from public.manager_notifications where data->>'complaint_id'='${uuid(200)}'`)).rows;
  check('restaurant_complaints keeps valid UUID and existing payload/event type', () => {
    assert.equal(next.length,2);
    for (const n of next) {
      assert.equal(n.type,'customer_complaint');
      assert.equal(n.data.order_id,ids.order);
      assert.equal(n.body,'Restaurant message');
    }
  });
  await db.exec(`update public.restaurant_complaints set status='reviewing' where id='${uuid(200)}'`);
  next = (await db.query(`select * from public.manager_notifications where data->>'complaint_id'='${uuid(200)}' and type='customer_complaint_updated'`)).rows;
  check('Status UPDATE emits one update notice per manager', () => { assert.equal(next.length,2); });
  await db.exec(`update public.restaurant_complaints set status='reviewing' where id='${uuid(200)}'`);
  await db.exec(`update public.restaurant_complaints set priority='high' where id='${uuid(200)}'`);
  assert.equal(await count('public.manager_notifications', `data->>'complaint_id'='${uuid(200)}'`),4);
  check('Unchanged status and unrelated priority do not duplicate notices', () => {});
  // Synthetic legacy table deliberately uses text order_id to test malformed
  // optional values. The real restaurant_complaints column is UUID typed.
  await db.exec(`create table public.legacy_complaint_probe
    (id uuid primary key, restaurant_id uuid, status text, title text, message text, order_id text);
    create trigger legacy_complaint_probe_notify after insert on public.legacy_complaint_probe
    for each row execute function public.notify_manager_customer_complaint();`);
  for (const [value,expected,n] of [[ids.order,ids.order,300],['',null,301],['invalid-order-id',null,302]]) {
    await db.query('insert into public.legacy_complaint_probe values ($1,$2,$3,$4,$5,$6)',
      [uuid(n),ids.restaurant,'new','Legacy title','Legacy message',value]);
    const rows=(await db.query('select * from public.manager_notifications where data->>\'complaint_id\'=$1',[uuid(n)])).rows;
    assert.equal(rows.length,2);
    assert.equal(rows[0].data.order_id,expected);
  }
  check('Optional order_id: valid UUID passes; blank/invalid become NULL without abort', () => {});
  assert.equal(await count('public.complaints'),1);
  check('No UUID breakage or extra complaint row after notification tests', () => {});
  console.log(JSON.stringify({environment:'isolated in-memory PGlite', migration:'20261030093440_fix_complaints_manager_notification_fields.sql', results},null,2));
} finally {
  await db.close();
}
