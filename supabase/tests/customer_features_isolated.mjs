import { PGlite } from '@electric-sql/pglite';
import { readFile } from 'node:fs/promises';
import assert from 'node:assert/strict';
const db = new PGlite();
const migration = await readFile(new URL('../migrations/20261101071715_customer_discovery_favorites_inbox.sql', import.meta.url),'utf8');
const id = n => `00000000-0000-4000-8000-${String(n).padStart(12,'0')}`;
let passed=0;
async function check(name, fn) {await fn();passed++;console.log(`PASS ${name}`);}
async function scalar(sql) {return Object.values((await db.query(sql)).rows[0])[0];}
await db.exec(`
 create role anon; create role authenticated;
 create schema auth; create table auth.users(id uuid primary key);
 create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
 grant usage on schema public,auth to authenticated,anon; grant execute on function auth.uid() to authenticated,anon;
 create table public.customer_notifications(id uuid primary key,customer_user_id uuid,created_at timestamptz default now());
 create table public.notifications(id uuid primary key,user_id uuid,recipient_user_id uuid,notification_id uuid,is_read boolean default false);
 alter table public.customer_notifications enable row level security;
 alter table public.notifications enable row level security;
 create policy own on public.customer_notifications for select to authenticated using(customer_user_id=auth.uid());
 create policy own on public.notifications for select to authenticated using(user_id=auth.uid() or recipient_user_id=auth.uid());
 grant select on public.customer_notifications,public.notifications to authenticated;
 insert into auth.users values('${id(1)}'),('${id(2)}');
 insert into public.customer_notifications(id,customer_user_id) values('${id(10)}','${id(1)}'),('${id(11)}','${id(2)}');
 insert into public.notifications values('${id(12)}','${id(1)}',null,null,false),('${id(13)}','${id(2)}',null,'${id(13)}',false);
`);
await check('migration applies and reruns without losing rows',async()=>{
 await db.exec(migration);await db.exec(`insert into public.customer_favorites(user_id,kind,target_id) values('${id(1)}','item','${id(100)}')`);
 await db.exec(migration);assert.equal(await scalar('select count(*)::int from public.customer_favorites'),1);
});
async function user(n){await db.exec(`reset role;set role authenticated;set request.jwt.claim.sub='${id(n)}';`);}
await user(1);
await check('customer sees own favorites',async()=>assert.equal(await scalar('select count(*)::int from public.customer_favorites'),1));
await check('favorites duplicate insert is idempotent',async()=>{await db.exec(`insert into public.customer_favorites(user_id,kind,target_id) values('${id(1)}','item','${id(100)}') on conflict do nothing`);assert.equal(await scalar('select count(*)::int from public.customer_favorites'),1);});
await check('favorites reject spoofed owner',async()=>assert.rejects(db.exec(`insert into public.customer_favorites(user_id,kind,target_id) values('${id(2)}','item','${id(101)}')`),/row-level security/));
await check('favorites reject invalid kind',async()=>assert.rejects(db.exec(`insert into public.customer_favorites(user_id,kind,target_id) values('${id(1)}','secret','${id(101)}')`),/check constraint/));
await check('owner can save restaurant and item independently',async()=>{await db.exec(`insert into public.customer_favorites(user_id,kind,target_id) values('${id(1)}','restaurant','${id(100)}')`);assert.equal(await scalar('select count(*)::int from public.customer_favorites'),2);});
await check('owner can mark own status notification read',async()=>{await db.exec(`insert into public.customer_notification_reads(user_id,source_kind,notification_id) values('${id(1)}','customer','${id(10)}')`);assert.equal(await scalar('select count(*)::int from public.customer_notification_reads'),1);});
await check('read marker is idempotent',async()=>{await db.exec(`insert into public.customer_notification_reads(user_id,source_kind,notification_id) values('${id(1)}','customer','${id(10)}') on conflict do nothing`);assert.equal(await scalar('select count(*)::int from public.customer_notification_reads'),1);});
await check('owner can mark generic notification read without changing delivery row',async()=>{await db.exec(`insert into public.customer_notification_reads(user_id,source_kind,notification_id) values('${id(1)}','generic','${id(12)}')`);assert.equal(await scalar(`select is_read from public.notifications where id='${id(12)}'`),false);});
await check('cross-user status notification marker denied',async()=>assert.rejects(db.exec(`insert into public.customer_notification_reads(user_id,source_kind,notification_id) values('${id(1)}','customer','${id(11)}')`),/row-level security/));
await check('generic notification self-referencing ID cannot bypass ownership',async()=>assert.rejects(db.exec(`insert into public.customer_notification_reads(user_id,source_kind,notification_id) values('${id(1)}','generic','${id(13)}')`),/row-level security/));
await check('spoofed read-marker user denied',async()=>assert.rejects(db.exec(`insert into public.customer_notification_reads(user_id,source_kind,notification_id) values('${id(2)}','customer','${id(10)}')`),/row-level security/));
await check('nonexistent notification marker denied',async()=>assert.rejects(db.exec(`insert into public.customer_notification_reads(user_id,source_kind,notification_id) values('${id(1)}','customer','${id(999)}')`),/row-level security/));
await user(2);
await check('second customer sees no first-customer favorites or reads',async()=>{assert.equal(await scalar('select count(*)::int from public.customer_favorites'),0);assert.equal(await scalar('select count(*)::int from public.customer_notification_reads'),0);});
await check('cross-user delete cannot remove favorites',async()=>{await db.exec(`delete from public.customer_favorites where user_id='${id(1)}'`);await user(1);assert.equal(await scalar('select count(*)::int from public.customer_favorites'),2);});
await check('own favorite removal succeeds',async()=>{await db.exec(`delete from public.customer_favorites where kind='item'`);assert.equal(await scalar('select count(*)::int from public.customer_favorites'),1);});
await check('anon has no preference or read-marker grants',async()=>{await db.exec('reset role;set role anon');await assert.rejects(db.exec('select * from public.customer_favorites'),/permission denied/);await assert.rejects(db.exec('select * from public.customer_notification_reads'),/permission denied/);});
await check('auth deletion cascades preference data',async()=>{await db.exec(`reset role;delete from auth.users where id='${id(1)}'`);assert.equal(await scalar('select count(*)::int from public.customer_favorites'),0);assert.equal(await scalar('select count(*)::int from public.customer_notification_reads'),0);});
await check('Realtime table enrollment is idempotent',async()=>{
 await db.exec('reset role;create publication supabase_realtime;');await db.exec(migration);await db.exec(migration);
 assert.equal(await scalar("select count(*)::int from pg_publication_tables where pubname='supabase_realtime' and tablename='customer_notifications'"),1);
});
console.log(`RESULT ${passed}/${passed} PASS; isolated PostgreSQL only; no production writes.`);
await db.close();
