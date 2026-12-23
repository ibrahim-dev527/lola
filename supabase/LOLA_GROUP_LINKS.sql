-- =====================================================================
--  LOLA  |  UPDATE: GROUP REGISTRATION LINKS      (run ONCE, on your LIVE project)
--  Supabase > SQL Editor > New query > paste all > Run.
--  Safe: deletes nothing, can be run twice without harm.
--
--  What it does
--   1. Every contact list (class) gets its own sign-up link named after the class.
--   2. A link can be switched off/on, and can stamp a Class and Level onto
--      everybody who registers through it (so you can search by class/level).
--   3. People you add are eligible to receive messages straight away
--      (no extra "agreed" tick). Anyone who opted out stays blocked.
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

select 'Group links installed. Lists: ' || count(*) as result from contact_groups;
