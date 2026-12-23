-- =====================================================================
--  LOLA  |  ONE-SHOT INSTALL FOR A BRAND-NEW SUPABASE PROJECT
--  Run this file ONCE in Supabase > SQL Editor.
-- =====================================================================
--  It does NOT delete anything. It builds, top to bottom:
--   1. 16 tables with Row Level Security (only your admin can read/write)
--   2. Phone-number cleaning, consent rules, groups and smart segments
--   3. The SMS sending engine, delivery tracking, analytics helpers
--   4. Private auto-generated secrets (webhook + scheduler)
--   5. "First login you create becomes the one and only admin"
--   6. Two private storage buckets (cloud backups, import archive)
--   7. The every-minute scheduler for scheduled campaigns
--   8. A final permission lock-down and a summary result
--
--  Safe by design:
--   * If LOLA is already installed, it stops and changes nothing.
--   * If any step fails, Supabase rolls the whole run back.
--
--  Optional: set admin_email below to allow only that email to become admin.
--  Leave it empty and the first user you create in Authentication becomes admin.
-- =====================================================================
create temp table _lola_cfg as select
  ''::text as admin_email,                                         -- optional: restrict the admin to this email
  'https://ovjwgfvjzsdvwedfnmny.supabase.co'::text as project_url; -- your project address (used by the scheduler)

do $$
begin
  if exists (select 1 from information_schema.tables where table_schema = 'public' and table_name in ('campaigns', 'contacts', 'admin_profiles')) then
    raise exception 'STOPPED (nothing was changed): LOLA is already installed in this project. This file is only for a brand-new project.';
  end if;
  begin perform cron.unschedule('lola-scheduler'); exception when others then null; end;   -- harmless if pg_cron is not enabled yet
end $$;

-- #####################################################################
-- SECTION 2: core tables, security (RLS), helpers  [was 001]
-- #####################################################################
-- =====================================================================
-- LOLA  |  Migration 001  |  Core schema + Row Level Security
-- Run in Supabase: SQL Editor -> New query -> paste -> Run
-- Single-user design: only users listed in admin_profiles may touch data.
-- Edge Functions use the service-role key (bypasses RLS) and must
-- re-check that the caller is the admin before acting.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- ENUMS ----------------------------------------------------
create type consent_status as enum ('granted','pending','withdrawn','unknown');
create type campaign_status as enum
  ('draft','scheduled','sending','paused','submitted','partially_delivered',
   'delivered','failed','cancelled');
create type message_status as enum
  ('queued','submitting','submitted','delivered','failed','pending','unknown','uncertain','skipped');
create type send_mode as enum ('immediate','batch');
create type sms_encoding as enum ('GSM7','UCS2');

-- ---------- HELPERS --------------------------------------------------
create or replace function set_updated_at() returns trigger
language plpgsql as $$
begin new.updated_at = now(); return new; end $$;

-- Normalise Ghana numbers to 233XXXXXXXXX (digits only). Returns NULL if invalid.
-- Accepts 024XXXXXXX, 23324XXXXXXX, +23324XXXXXXX, 24XXXXXXX.
create or replace function normalize_gh_phone(raw text) returns text
language plpgsql immutable as $$
declare d text;
begin
  if raw is null then return null; end if;
  d := regexp_replace(raw, '[^0-9]', '', 'g');
  if d like '233%' and length(d) = 12 then null;
  elsif d like '0%' and length(d) = 10 then d := '233' || substr(d, 2);
  elsif length(d) = 9 then d := '233' || d;
  else return null; end if;
  if substr(d,4,1) not in ('2','5') then return null; end if;  -- GH mobile prefixes 02x / 05x
  return d;
end $$;

-- ---------- ADMIN ----------------------------------------------------
create table admin_profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text,
  timezone text not null default 'Africa/Accra',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger t_admin_upd before update on admin_profiles for each row execute function set_updated_at();

create or replace function is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from admin_profiles where id = auth.uid());
$$;

-- ---------- CONTACTS -------------------------------------------------
create table custom_field_definitions (
  id uuid primary key default gen_random_uuid(),
  key text not null unique check (key ~ '^[a-z][a-z0-9_]{0,39}$'),
  label text not null,
  created_at timestamptz not null default now()
);

create table contacts (
  id uuid primary key default gen_random_uuid(),
  first_name text,
  last_name text,
  full_name text,
  phone_raw text not null,
  phone_e164 text not null check (phone_e164 ~ '^233[0-9]{9}$'),
  email text,
  class text,
  level text,
  department text,
  programme text,
  gender text,
  tags text[] not null default '{}',
  custom_fields jsonb not null default '{}'::jsonb,
  source text,
  consent_status consent_status not null default 'unknown',
  consent_date timestamptz,
  consent_note text,                         -- how/where consent was obtained
  opted_out boolean not null default false,
  opted_out_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint contacts_phone_unique unique (phone_e164),
  constraint consent_needs_date check (consent_status <> 'granted' or consent_date is not null)
);
create index contacts_level_idx on contacts(level);
create index contacts_department_idx on contacts(department);
create index contacts_class_idx on contacts(class);
create index contacts_tags_gin on contacts using gin(tags);
create index contacts_custom_gin on contacts using gin(custom_fields);
create index contacts_name_idx on contacts(lower(full_name));
create trigger t_contacts_upd before update on contacts for each row execute function set_updated_at();

-- Auto-fill full_name and force normalised phone on every write.
create or replace function contacts_before_write() returns trigger
language plpgsql as $$
begin
  new.phone_e164 := normalize_gh_phone(coalesce(new.phone_e164, new.phone_raw));
  if new.phone_e164 is null then raise exception 'Invalid Ghana phone number: %', new.phone_raw; end if;
  if new.full_name is null or btrim(new.full_name) = '' then
    new.full_name := nullif(btrim(coalesce(new.first_name,'') || ' ' || coalesce(new.last_name,'')), '');
  end if;
  if new.opted_out and new.opted_out_at is null then new.opted_out_at := now(); end if;
  if new.opted_out then new.consent_status := 'withdrawn'; end if;
  return new;
end $$;
create trigger t_contacts_bw before insert or update on contacts for each row execute function contacts_before_write();

-- Only these contacts may ever receive campaign SMS.
create view eligible_contacts with (security_invoker = true) as
  select * from contacts where consent_status = 'granted' and opted_out = false;

-- ---------- GROUPS ---------------------------------------------------
create table contact_groups (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  description text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger t_groups_upd before update on contact_groups for each row execute function set_updated_at();

create table contact_group_members (
  group_id uuid not null references contact_groups(id) on delete cascade,
  contact_id uuid not null references contacts(id) on delete cascade,
  added_at timestamptz not null default now(),
  primary key (group_id, contact_id)
);
create index cgm_contact_idx on contact_group_members(contact_id);

-- rules example: {"match":"all","conditions":[{"field":"level","op":"eq","value":"200"},
--                                             {"field":"department","op":"eq","value":"Accounting"}]}
-- Evaluated live at query time, so smart groups update automatically.
create table smart_segments (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  description text,
  rules jsonb not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger t_segments_upd before update on smart_segments for each row execute function set_updated_at();

-- ---------- IMPORTS --------------------------------------------------
create table contact_import_history (
  id uuid primary key default gen_random_uuid(),
  file_name text,
  total_rows int not null default 0,
  imported int not null default 0,
  duplicates_skipped int not null default 0,
  invalid_skipped int not null default 0,
  column_mapping jsonb,
  status text not null default 'completed' check (status in ('previewed','completed','cancelled','failed')),
  created_at timestamptz not null default now()
);

-- ---------- TEMPLATES ------------------------------------------------
create table message_templates (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  body text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger t_tpl_upd before update on message_templates for each row execute function set_updated_at();

-- ---------- PROVIDER SETTINGS ---------------------------------------
-- No API keys here. Keys live only in Edge Function secrets.
create table sms_provider_settings (
  id uuid primary key default gen_random_uuid(),
  provider text not null default 'arkesel' check (provider in ('arkesel','hubtel')),
  is_active boolean not null default true,
  sender_id text,
  sender_id_status text not null default 'unverified',   -- only 'approved' if provider confirms
  connection_status text not null default 'unknown',
  last_connected_at timestamptz,
  last_balance numeric,
  last_balance_at timestamptz,
  price_per_segment numeric,                              -- admin-entered, used for estimates only
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index one_active_provider on sms_provider_settings(is_active) where is_active;
create trigger t_prov_upd before update on sms_provider_settings for each row execute function set_updated_at();

-- ---------- CAMPAIGNS ------------------------------------------------
create table campaigns (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  body text not null,
  status campaign_status not null default 'draft',
  send_mode send_mode not null default 'immediate',
  batch_size int check (batch_size is null or batch_size between 1 and 1000),
  batch_pause_seconds int not null default 0 check (batch_pause_seconds >= 0),
  recipient_selection jsonb not null default '{}'::jsonb,  -- {contacts:[], groups:[], segments:[]}
  scheduled_at timestamptz,                                -- stored UTC, shown in Africa/Accra
  idempotency_key uuid not null default gen_random_uuid() unique,
  submitted_at timestamptz,
  claimed_at timestamptz,                                  -- set atomically; prevents double send
  total_recipients int not null default 0,
  total_segments int not null default 0,
  estimated_cost numeric,
  actual_cost numeric,
  submitted_count int not null default 0,
  delivered_count int not null default 0,
  failed_count int not null default 0,
  current_batch int not null default 0,
  total_batches int not null default 0,
  provider text not null default 'arkesel',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint scheduled_needs_time check (status <> 'scheduled' or scheduled_at is not null)
);
create index campaigns_status_idx on campaigns(status, scheduled_at);
create trigger t_camp_upd before update on campaigns for each row execute function set_updated_at();

-- One row per recipient per campaign: frozen audience + rendered text + delivery state.
-- (Replaces separate campaign_recipients/messages tables; one row is simpler and safer.)
create table messages (
  id uuid primary key default gen_random_uuid(),
  campaign_id uuid not null references campaigns(id) on delete cascade,
  contact_id uuid references contacts(id) on delete set null,
  phone_e164 text not null,
  recipient_name text,
  rendered_body text not null,
  encoding sms_encoding not null,
  char_count int not null,
  segments int not null check (segments >= 1),
  batch_no int,
  status message_status not null default 'queued',
  client_ref uuid not null default gen_random_uuid() unique,  -- our unique ID per message
  provider_message_id text,
  submit_attempts int not null default 0,
  submitted_at timestamptz,
  delivered_at timestamptz,
  failure_reason text,
  provider_cost numeric,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (campaign_id, phone_e164)               -- same number never twice in one campaign
);
create index messages_campaign_status_idx on messages(campaign_id, status);
create index messages_provider_id_idx on messages(provider_message_id);
create index messages_submitted_idx on messages(submitted_at);
create trigger t_msg_upd before update on messages for each row execute function set_updated_at();

-- Append-only raw provider callbacks / status polls.
create table delivery_reports (
  id uuid primary key default gen_random_uuid(),
  message_id uuid references messages(id) on delete set null,
  provider_message_id text,
  status text,
  raw_payload jsonb,
  source text not null default 'webhook' check (source in ('webhook','poll')),
  received_at timestamptz not null default now()
);
create index dr_provider_id_idx on delivery_reports(provider_message_id);

-- ---------- CREDITS --------------------------------------------------
create table credit_transactions (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('balance_snapshot','campaign_usage','topup_note','adjustment')),
  campaign_id uuid references campaigns(id) on delete set null,
  amount numeric,
  balance_after numeric,
  note text,
  created_at timestamptz not null default now()
);

-- ---------- NOTIFICATIONS + AUDIT -----------------------------------
create table notifications (
  id uuid primary key default gen_random_uuid(),
  type text not null,
  title text not null,
  body text,
  link text,
  is_read boolean not null default false,
  created_at timestamptz not null default now()
);
create index notif_unread_idx on notifications(is_read, created_at desc);

create table audit_logs (
  id bigint generated always as identity primary key,
  actor uuid,
  action text not null,
  record_type text,
  record_id text,
  details jsonb,
  created_at timestamptz not null default now()
);
create index audit_created_idx on audit_logs(created_at desc);

-- ---------- ATOMIC SCHEDULE CLAIM (no double sends) -----------------
-- Called only by the scheduler Edge Function (service role).
create or replace function claim_due_campaigns(max_n int default 5)
returns setof campaigns language plpgsql security definer set search_path = public as $$
begin
  return query
  update campaigns c set status = 'sending', claimed_at = now()
  where c.id in (
    select id from campaigns
    where status = 'scheduled' and scheduled_at <= now() and claimed_at is null
    order by scheduled_at
    for update skip locked
    limit max_n)
  returning c.*;
end $$;
revoke all on function claim_due_campaigns(int) from public, anon, authenticated;

-- ---------- ROW LEVEL SECURITY --------------------------------------
do $$
declare t text;
begin
  foreach t in array array[
    'admin_profiles','custom_field_definitions','contacts','contact_groups',
    'contact_group_members','smart_segments','contact_import_history',
    'message_templates','sms_provider_settings','campaigns','messages',
    'delivery_reports','credit_transactions','notifications','audit_logs']
  loop
    execute format('alter table %I enable row level security', t);
    execute format('alter table %I force row level security', t);
  end loop;
end $$;

-- Full access for the admin on most tables.
do $$
declare t text;
begin
  foreach t in array array[
    'custom_field_definitions','contacts','contact_groups','contact_group_members',
    'smart_segments','contact_import_history','message_templates',
    'sms_provider_settings','campaigns','messages','notifications']
  loop
    execute format('create policy %I on %I for all to authenticated using (is_admin()) with check (is_admin())',
                   t || '_admin_all', t);
  end loop;
end $$;

-- Read-only from the browser (written by Edge Functions / service role).
create policy admin_profiles_self on admin_profiles for select to authenticated using (id = auth.uid());
create policy admin_profiles_update on admin_profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());
create policy delivery_reports_read on delivery_reports for select to authenticated using (is_admin());
create policy credit_tx_read on credit_transactions for select to authenticated using (is_admin());

-- Audit log: admin can read and append; never edit or delete.
create policy audit_read on audit_logs for select to authenticated using (is_admin());
create policy audit_insert on audit_logs for insert to authenticated with check (is_admin());

-- Anonymous users get nothing.
revoke all on all tables in schema public from anon;
revoke all on all functions in schema public from anon;

-- #####################################################################
-- SECTION 3a: dashboard statistics  [was 002]
-- #####################################################################
-- LOLA Migration 002: dashboard statistics (all numbers come from real rows).
-- security invoker = RLS applies, so only the admin gets data back.
-- Ghana is UTC+0 all year, so Africa/Accra day buckets equal UTC days.

create or replace function dashboard_stats(p_from timestamptz, p_to timestamptz default now())
returns jsonb language sql stable security invoker set search_path = public as $$
  with m as (
    select status, segments, submitted_at, created_at
    from messages
    where coalesce(submitted_at, created_at) between p_from and p_to
  )
  select jsonb_build_object(
    'contacts_total',    (select count(*) from contacts),
    'contacts_eligible', (select count(*) from contacts where consent_status = 'granted' and not opted_out),
    'campaigns_total',   (select count(*) from campaigns),
    'campaigns_range',   (select count(*) from campaigns where created_at between p_from and p_to),
    'submitted',  (select count(*) from m where submitted_at is not null),
    'delivered',  (select count(*) from m where status = 'delivered'),
    'failed',     (select count(*) from m where status = 'failed'),
    'pending',    (select count(*) from m where status in ('submitted','pending','unknown','uncertain')),
    'segments',   (select coalesce(sum(segments),0) from m where submitted_at is not null),
    'daily', (
      select coalesce(jsonb_agg(to_jsonb(r) order by r.day), '[]'::jsonb) from (
        select (coalesce(submitted_at, created_at) at time zone 'Africa/Accra')::date as day,
               count(*) filter (where submitted_at is not null) as submitted,
               count(*) filter (where status = 'delivered') as delivered,
               count(*) filter (where status = 'failed') as failed
        from m group by 1) r),
    'contact_base', (select count(*) from contacts where created_at < p_from),
    'contact_daily', (
      select coalesce(jsonb_agg(to_jsonb(r) order by r.day), '[]'::jsonb) from (
        select (created_at at time zone 'Africa/Accra')::date as day, count(*) as added
        from contacts where created_at between p_from and p_to group by 1) r)
  );
$$;
grant execute on function dashboard_stats(timestamptz, timestamptz) to authenticated;
revoke execute on function dashboard_stats(timestamptz, timestamptz) from anon;

-- #####################################################################
-- SECTION 3b: contacts + groups helpers  [was 003]
-- #####################################################################
-- LOLA Migration 003: contacts + groups helpers. Run after 001 and 002.

-- Auto-fill consent_date when consent is granted (keeps the constraint from failing).
create or replace function contacts_before_write() returns trigger
language plpgsql as $$
begin
  new.phone_e164 := normalize_gh_phone(coalesce(new.phone_e164, new.phone_raw));
  if new.phone_e164 is null then raise exception 'Invalid Ghana phone number: %', new.phone_raw; end if;
  if new.full_name is null or btrim(new.full_name) = '' then
    new.full_name := nullif(btrim(coalesce(new.first_name,'') || ' ' || coalesce(new.last_name,'')), '');
  end if;
  if new.opted_out then
    new.consent_status := 'withdrawn';
    if new.opted_out_at is null then new.opted_out_at := now(); end if;
  else
    new.opted_out_at := null;
  end if;
  if new.consent_status = 'granted' and new.consent_date is null then new.consent_date := now(); end if;
  return new;
end $$;

-- Distinct values for filter dropdowns (accurate beyond 1000 rows).
create or replace function contact_facets() returns jsonb
language sql stable security invoker set search_path = public as $$
  select jsonb_build_object(
    'level',      (select coalesce(jsonb_agg(v order by v), '[]') from (select distinct level v from contacts where coalesce(level,'') <> '') x),
    'department', (select coalesce(jsonb_agg(v order by v), '[]') from (select distinct department v from contacts where coalesce(department,'') <> '') x),
    'class',      (select coalesce(jsonb_agg(v order by v), '[]') from (select distinct class v from contacts where coalesce(class,'') <> '') x),
    'programme',  (select coalesce(jsonb_agg(v order by v), '[]') from (select distinct programme v from contacts where coalesce(programme,'') <> '') x),
    'source',     (select coalesce(jsonb_agg(v order by v), '[]') from (select distinct source v from contacts where coalesce(source,'') <> '') x),
    'tags',       (select coalesce(jsonb_agg(v order by v), '[]') from (select distinct unnest(tags) v from contacts) x)
  );
$$;

-- Add/remove tags on many contacts at once.
create or replace function bulk_tags(p_ids uuid[], p_add text[] default '{}', p_remove text[] default '{}')
returns int language sql security invoker set search_path = public as $$
  with u as (
    update contacts c
       set tags = (select coalesce(array_agg(distinct t), '{}')
                   from unnest(c.tags || p_add) t where t <> all(p_remove))
     where c.id = any(p_ids)
    returning 1)
  select count(*)::int from u;
$$;

-- Bulk consent. Never silently re-enables someone who opted out.
create or replace function bulk_set_consent(p_ids uuid[], p_status consent_status, p_note text)
returns int language sql security invoker set search_path = public as $$
  with u as (
    update contacts c
       set consent_status = p_status,
           consent_note   = coalesce(p_note, c.consent_note),
           consent_date   = case when p_status = 'granted' then coalesce(c.consent_date, now()) else c.consent_date end,
           opted_out      = case when p_status = 'withdrawn' then true else c.opted_out end
     where c.id = any(p_ids) and not (c.opted_out and p_status <> 'withdrawn')
    returning 1)
  select count(*)::int from u;
$$;

grant execute on function contact_facets() to authenticated;
grant execute on function bulk_tags(uuid[], text[], text[]) to authenticated;
grant execute on function bulk_set_consent(uuid[], consent_status, text) to authenticated;
revoke execute on function contact_facets() from anon;
revoke execute on function bulk_tags(uuid[], text[], text[]) from anon;
revoke execute on function bulk_set_consent(uuid[], consent_status, text) from anon;

-- #####################################################################
-- SECTION 4: sending engine + analytics  [was 004]
-- #####################################################################
-- LOLA Migration 004: sending engine, analytics helpers. Run after 001-003.

alter table campaigns
  add column if not exists driver text not null default 'client' check (driver in ('client','server')),
  add column if not exists next_batch_at timestamptz,
  add column if not exists last_error text,
  add column if not exists balance_before numeric,
  add column if not exists prepared_at timestamptz;

alter table sms_provider_settings
  add column if not exists balance_unit text not null default 'credits' check (balance_unit in ('credits','ghs'));

alter table notifications add column if not exists dedupe_key text;
create unique index if not exists notif_dedupe on notifications(dedupe_key) where dedupe_key is not null;
create index if not exists messages_queued_idx on messages(campaign_id) where status = 'queued';

-- Atomically claim queued messages. Two workers can never claim the same row.
create or replace function claim_messages(p_campaign uuid, p_limit int)
returns setof messages language plpgsql security definer set search_path = public as $$
begin
  return query
  update messages m set status = 'submitting', submit_attempts = m.submit_attempts + 1
  where m.id in (
    select id from messages
    where campaign_id = p_campaign and status = 'queued'
    order by created_at, id
    for update skip locked
    limit p_limit)
  returning m.*;
end $$;

-- Recount a campaign and roll its status up. Leaves draft/scheduled/paused/cancelled alone.
create or replace function refresh_campaign(p_id uuid)
returns campaigns language plpgsql security definer set search_path = public as $$
declare c campaigns; sub int; del int; fai int; que int; act int; ns campaign_status;
begin
  select count(*) filter (where submitted_at is not null),
         count(*) filter (where status = 'delivered'),
         count(*) filter (where status = 'failed'),
         count(*) filter (where status in ('queued','submitting')),
         count(*) filter (where status <> 'skipped')
    into sub, del, fai, que, act
    from messages where campaign_id = p_id;
  select * into c from campaigns where id = p_id;
  ns := c.status;
  if c.status in ('sending','submitted','partially_delivered','delivered','failed') and que = 0 then
    if act = 0 then ns := 'failed';
    elsif del = act then ns := 'delivered';
    elsif fai = act then ns := 'failed';
    elsif del > 0 then ns := 'partially_delivered';
    else ns := 'submitted'; end if;
  end if;
  update campaigns set submitted_count = sub, delivered_count = del, failed_count = fai, status = ns
   where id = p_id returning * into c;
  return c;
end $$;

-- Extra numbers for the Analytics page (real rows only).
create or replace function analytics_extra(p_from timestamptz, p_to timestamptz default now())
returns jsonb language sql stable security invoker set search_path = public as $$
  select jsonb_build_object(
    'reached', (select count(distinct phone_e164) from messages where submitted_at between p_from and p_to),
    'segments_daily', (select coalesce(jsonb_agg(to_jsonb(r) order by r.day), '[]'::jsonb) from (
        select (submitted_at at time zone 'Africa/Accra')::date as day, sum(segments)::int as segments
        from messages where submitted_at between p_from and p_to group by 1) r),
    'campaigns_daily', (select coalesce(jsonb_agg(to_jsonb(r) order by r.day), '[]'::jsonb) from (
        select (created_at at time zone 'Africa/Accra')::date as day, count(*)::int as n
        from campaigns where created_at between p_from and p_to group by 1) r),
    'campaigns', (select coalesce(jsonb_agg(to_jsonb(r)), '[]'::jsonb) from (
        select name, submitted_count, delivered_count, failed_count from campaigns
        where created_at between p_from and p_to and status not in ('draft','cancelled')
        order by created_at desc limit 10) r)
  );
$$;
grant execute on function analytics_extra(timestamptz, timestamptz) to authenticated;
revoke execute on function analytics_extra(timestamptz, timestamptz) from anon;

-- Only the Edge Function (service role) may use the sending helpers.
revoke all on function claim_messages(uuid, int) from public, anon, authenticated;
revoke all on function refresh_campaign(uuid) from public, anon, authenticated;

-- Block hard-deleting a campaign that has already been submitted.
create or replace function protect_sent_campaigns() returns trigger language plpgsql as $$
begin
  if old.status in ('sending','submitted','partially_delivered','delivered','failed') and old.submitted_count > 0 then
    raise exception 'Submitted campaigns cannot be deleted (they are your sending records).';
  end if;
  return old;
end $$;
drop trigger if exists t_protect_sent on campaigns;
create trigger t_protect_sent before delete on campaigns for each row execute function protect_sent_campaigns();


-- =====================================================================
-- SECTION 5: private secrets (generated here, never shown to the browser)
-- =====================================================================
create table system_secrets (
  key text primary key,
  value text not null,
  created_at timestamptz not null default now()
);
alter table system_secrets enable row level security;
alter table system_secrets force row level security;       -- no policies = nobody but the server can read it
revoke all on system_secrets from anon, authenticated;
insert into system_secrets (key, value) values
  ('webhook_token', replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '')),
  ('cron_secret',   replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '')),
  ('admin_email',   (select lower(btrim(admin_email)) from _lola_cfg));

-- =====================================================================
-- SECTION 6: single admin. Only YOUR email is ever linked as admin.
-- =====================================================================
create unique index one_admin on admin_profiles ((true));   -- the database itself refuses a 2nd admin

create or replace function lola_first_admin() returns trigger
language plpgsql security definer set search_path = public as $$
declare want text := (select value from system_secrets where key = 'admin_email');
begin
  -- Only when there is no admin yet; if an email was set above it must match.
  if not exists (select 1 from admin_profiles) and (want = '' or lower(new.email) = want) then
    insert into admin_profiles (id, display_name) values (new.id, split_part(new.email, '@', 1)) on conflict do nothing;
  end if;
  return new;
end $$;
create trigger lola_first_admin after insert on auth.users for each row execute function lola_first_admin();

-- If you already created the login before running this file, link it now.
insert into admin_profiles (id, display_name)
  select id, split_part(email, '@', 1) from auth.users
  where (select value from system_secrets where key = 'admin_email') = '' and (select count(*) from auth.users) = 1
     or lower(email) = (select value from system_secrets where key = 'admin_email') and (select value from system_secrets where key = 'admin_email') <> ''
  order by created_at limit 1
  on conflict do nothing;

-- Default provider row (you fill in the Sender ID in the app's Settings page).
insert into sms_provider_settings (provider) values ('arkesel');

-- =====================================================================
-- SECTION 7: scheduler (runs every minute; sends scheduled campaigns)
-- =====================================================================
do $$
begin
  create extension if not exists pg_cron;
  create extension if not exists pg_net;
  perform cron.schedule('lola-scheduler', '* * * * *', format($f$
    select net.http_post(
      url := %L,
      headers := jsonb_build_object('Content-Type', 'application/json',
                  'x-cron-secret', (select value from public.system_secrets where key = 'cron_secret')),
      body := '{"action":"scheduler"}'::jsonb) $f$,
    (select project_url from _lola_cfg) || '/functions/v1/lola-api'));
  raise notice 'Scheduler job installed.';
exception when others then
  raise notice 'Scheduler NOT installed (%). Turn on pg_cron and pg_net in Database > Extensions, then re-run only SECTION 7. Everything else works without it, except scheduled sending.', sqlerrm;
end $$;


-- =====================================================================
-- SECTION 7b: file storage (two PRIVATE buckets, admin-only)
--   lola-backups : full data backups you save from Settings
--   lola-imports : the original CSV/Excel files you import (audit trail)
-- =====================================================================
do $$
begin
  insert into storage.buckets (id, name, public, file_size_limit) values
    ('lola-backups', 'lola-backups', false, 52428800),
    ('lola-imports', 'lola-imports', false, 10485760)
  on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit;
  drop policy if exists lola_storage_admin on storage.objects;
  create policy lola_storage_admin on storage.objects for all to authenticated
    using      (bucket_id in ('lola-backups', 'lola-imports') and public.is_admin())
    with check (bucket_id in ('lola-backups', 'lola-imports') and public.is_admin());
exception when others then
  raise notice 'Storage setup skipped (%). The app still works; cloud backups and import archiving will not.', sqlerrm;
end $$;

-- =====================================================================
-- SECTION 7c: class sign-up links (v2.4): each list gets its own link, named after the class
-- =====================================================================
alter table contact_groups
  add column if not exists join_token   text,
  add column if not exists join_enabled boolean not null default true,
  add column if not exists join_class   text,
  add column if not exists join_level   text;

-- Give every existing list its own random secret code (32 hex characters).
update contact_groups set join_token = replace(gen_random_uuid()::text, '-', '') where join_token is null;
alter table contact_groups alter column join_token set default replace(gen_random_uuid()::text, '-', '');
alter table contact_groups alter column join_token set not null;
create unique index if not exists contact_groups_join_token_key on contact_groups(join_token);

-- Friendly link name made from the class name, plus 8 random characters so strangers cannot guess it
-- (example: level-100-procurement-k7x2m9qa). Made automatically for every new list.
alter table contact_groups add column if not exists join_slug text;
create or replace function lola_set_slug() returns trigger language plpgsql as $f$
declare
  base text; suffix text := ''; al text := 'abcdefghjkmnpqrstuvwxyz23456789';
  h1 text := replace(gen_random_uuid()::text, '-', ''); h2 text := replace(gen_random_uuid()::text, '-', '');
begin
  if new.join_slug is null or new.join_slug = '' then
    base := trim(both '-' from regexp_replace(lower(new.name), '[^a-z0-9]+', '-', 'g'));
    if base = '' then base := 'list'; end if;
    for i in 0..7 loop   -- 8 random characters: about 850 billion possible links per class name
      suffix := suffix || substr(al, 1 + (('x' || case when i < 6 then substr(h1, 2*i + 1, 2) else substr(h2, 2*(i-6) + 1, 2) end)::bit(8)::int % 31), 1);
    end loop;
    new.join_slug := left(base, 50) || '-' || suffix;
  end if;
  return new;
end $f$;
revoke execute on function lola_set_slug() from public, anon, authenticated;
drop trigger if exists t_groups_slug on contact_groups;
create trigger t_groups_slug before insert or update on contact_groups for each row execute function lola_set_slug();
-- Lists that do not have a link name yet get one now (lists that already have one keep it, so links you already shared still work).
update contact_groups set join_slug = '' where join_slug is null;
alter table contact_groups alter column join_slug set not null;
create unique index if not exists contact_groups_join_slug_key on contact_groups(join_slug);

-- New contacts count as eligible unless you say otherwise (consent date is filled in by the existing trigger).
alter table contacts alter column consent_status set default 'granted';

-- Which list did this person register through, and when (for your own records).
create index if not exists cgm_added_idx on contact_group_members(group_id, added_at desc);


-- =====================================================================
-- SECTION 8: final lock-down of permissions
-- =====================================================================
revoke execute on all functions in schema public from public, anon, authenticated;
grant  execute on all functions in schema public to postgres, service_role;
grant  execute on function
  is_admin(), normalize_gh_phone(text),
  dashboard_stats(timestamptz, timestamptz), analytics_extra(timestamptz, timestamptz),
  contact_facets(), bulk_tags(uuid[], text[], text[]), bulk_set_consent(uuid[], consent_status, text)
  to authenticated;
-- Tables: signed-in users get ordinary read/write only (RLS then limits them to the admin). No TRUNCATE, no schema changes.
revoke all on all tables    in schema public from anon, authenticated;
grant select, insert, update, delete on all tables in schema public to authenticated;
grant all on all tables in schema public to postgres, service_role;
revoke all on all sequences in schema public from anon;
grant usage, select on all sequences in schema public to authenticated;
grant all on all sequences in schema public to postgres, service_role;
revoke all on system_secrets from authenticated;

-- =====================================================================
-- DONE. This last result is what you see in the SQL Editor:
-- =====================================================================
select 'LOLA installed' as status,
  (select count(*) from information_schema.tables where table_schema = 'public' and table_type = 'BASE TABLE') as tables,
  (select count(*) from pg_policies where schemaname = 'public') as security_policies,
  (select count(*) from storage.buckets where id in ('lola-backups','lola-imports')) as storage_buckets,
  (select count(*) from admin_profiles) as admin_linked,
  case when exists (select 1 from admin_profiles)
       then 'Admin linked. Next: deploy the lola-api function.'
       else 'Next: Authentication > Users > Add user (your email + password). That first user becomes the admin automatically. Then deploy the lola-api function.' end as next_step;
