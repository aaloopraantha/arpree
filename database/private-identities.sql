-- Preserve real names separately; public profiles retain stable, non-identifying aliases.
create schema arpree_internal;
revoke all on schema arpree_internal from public, anon, authenticated;
grant usage on schema arpree_internal to authenticated;
create function arpree_internal.name_key(value text) returns text
language sql immutable strict set search_path='' as $$
 select regexp_replace(translate(lower(normalize(value,NFKC)),
 'àáâãäåçèéêëìíîïñòóôõöùúûüýÿ','aaaaaaceeeeiiiinooooouuuuyy'),'[^[:alnum:]]','','g')
$$;
revoke all on function arpree_internal.name_key(text) from public, anon, authenticated;
create function arpree_internal.member_alias(uid uuid) returns text
language sql immutable strict set search_path='' as $$
 select 'Membre '||upper(substr(replace(uid::text,'-',''),1,12))
$$;
revoke all on function arpree_internal.member_alias(uuid) from public, anon, authenticated;
create table public.journal_private_names (
 user_id uuid primary key references public.journal_profiles(id) on delete cascade,
 full_name text not null check (char_length(trim(full_name)) between 1 and 50),
 name_key text not null unique check (length(name_key)>0)
);
alter table public.journal_private_names enable row level security;
revoke all on public.journal_private_names from public, anon, authenticated;
grant select on public.journal_private_names to anon,authenticated;
create table arpree_internal.reserved_names (
 name_key text primary key,
 owner_id uuid references auth.users(id) on delete set null
);
alter table arpree_internal.reserved_names enable row level security;
revoke all on arpree_internal.reserved_names from public, anon, authenticated;
insert into public.journal_private_names(user_id,full_name,name_key)
select id,display_name,arpree_internal.name_key(display_name) from public.journal_profiles;
-- Existing usernames remain intact; no names are exposed by the public projection.
update public.journal_profiles set display_name=arpree_internal.member_alias(id);
create function arpree_internal.can_read_name(target uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select auth.uid() is not null
 and coalesce(auth.jwt()->>'is_anonymous','false') <> 'true'
 and (target=auth.uid() or (
 exists(select 1 from public.journal_follows f where f.user_id=auth.uid() and f.target_id=target)
 and exists(select 1 from public.journal_follows f where f.user_id=target and f.target_id=auth.uid())
 ))
$$;
revoke all on function arpree_internal.can_read_name(uuid) from public, anon, authenticated;
grant execute on function arpree_internal.can_read_name(uuid) to authenticated;
create policy private_names_mutual_select on public.journal_private_names
 for select to authenticated using (arpree_internal.can_read_name(user_id));
create view public.journal_visible_profiles with (security_invoker=true) as
select p.id,coalesce(n.full_name,p.display_name) as display_name,
 p.display_name as public_name,(n.user_id is not null) as full_name_visible,
 p.level,p.bio,p.public_profile,p.show_journals,p.show_calendar,p.joined
from public.journal_profiles p left join public.journal_private_names n on p.id=n.user_id;
revoke all on public.journal_visible_profiles from public, anon, authenticated;
grant select on public.journal_visible_profiles to anon,authenticated;
-- Block direct writes to the public identity projection, including column-level grants.
revoke insert (id,display_name,level,public_profile,show_journals,show_calendar),
 update (display_name,level,bio,public_profile,show_journals,show_calendar,joined)
 on public.journal_profiles from authenticated;
revoke insert,update,delete,truncate on public.journal_profiles from anon,authenticated,public;
drop policy if exists profile_add on public.journal_profiles;
drop policy if exists profile_edit on public.journal_profiles;
-- A deliberately conservative multilingual starter blocklist; maintain as needed.
create function arpree_internal.name_is_blocked(value text) returns boolean
language sql immutable strict set search_path='' as $$
 select
 lower(normalize(value,NFKC)) ~ '(^|[^[:alnum:]])(ass|arse|bitch|slut|whore|dick|piss|pute|putain|merde|con|connard|connasse|salope|encule|enculé|bordel|chutiya|bhosdi|gandu|gaand|randi|harami|kutta|kamina)([^[:alnum:]]|$)'
 or translate(arpree_internal.name_key(value),'013457','oleast') ~ '(fuck|fuk|fck|motherf|shit|shlt|bitch|bltch|asshole|bastard|cocksucker|dickhead|porn|nigger|nigga|faggot|rapist|killyourself|connard|connasse|salope|encule|putain|fdp|madarchod|maderchod|behenchod|bhenchod|bahenchod|banchod|chutiya|chootiya|bhosdike|bhosdi|gandu|gaandu|haramzada)'
$$;
revoke all on function arpree_internal.name_is_blocked(text) from public,anon,authenticated;
create function arpree_internal.save_settings(
 p_name text,p_level text,p_bio text,p_default text,p_private boolean,p_allow boolean,
 p_show_level boolean,p_show_bio boolean,p_show_journals boolean,p_show_calendar boolean,p_show_joined boolean
) returns void language plpgsql security definer set search_path='' as $$
declare
 uid uuid:=auth.uid(); enabled boolean:=not p_private and p_allow;
 joined_at timestamptz; chosen text; canonical text; existing_name text; existing_key text;
 public_alias text;
begin
 if uid is null or coalesce(auth.jwt()->>'is_anonymous','false')='true' then raise exception 'Authentication required'; end if;
 if p_name is null or p_private is null or p_allow is null or p_show_level is null or p_show_bio is null or p_show_journals is null or p_show_calendar is null or p_show_joined is null then raise exception 'Invalid profile'; end if;
 if char_length(coalesce(p_bio,''))>240 or p_default is null or p_default not in ('private','public') or (nullif(p_level,'') is not null and p_level not in ('A1','A2','B1','B2','C1','C2')) then raise exception 'Invalid profile'; end if;
 public_alias:=arpree_internal.member_alias(uid);
 select full_name,name_key into existing_name,existing_key from public.journal_private_names where user_id=uid;
 chosen:=trim(normalize(p_name,NFKC));
 -- Old cached clients may submit their own generated public_alias: preserve the real name.
 if existing_name is not null and chosen=public_alias then chosen:=existing_name; end if;
 canonical:=arpree_internal.name_key(chosen);
 if existing_name is distinct from chosen then
  if char_length(chosen) not between 2 and 50 or chosen !~ '^[[:alnum:] ._''’-]+$' or chosen !~ '[[:alpha:]]' or length(canonical)<2 then
   raise exception 'Choose a name of 2–50 characters using letters, numbers, spaces or simple punctuation.';
  end if;
  if arpree_internal.name_is_blocked(chosen) then raise exception 'This name contains a restricted word. Please choose another.'; end if;
  if canonical ~ '^(membre[0-9a-f]{12}|member[0-9a-f]{12}|writer[0-9a-f]{12}|arpree.*|admin(istrator)?[0-9]*|moderator[0-9]*|support[0-9]*|official|staff[0-9]*|teamarpree)
   or exists(select 1 from arpree_internal.reserved_names r where r.name_key=canonical and r.owner_id is distinct from uid)
  then raise exception 'This name is reserved. Please choose another.'; end if;
 end if;
 insert into public.journal_profiles(id,display_name,level,public_profile,show_journals,show_calendar)
 values(uid,public_alias,null,false,false,false) on conflict(id) do nothing;
 begin
  insert into public.journal_private_names(user_id,full_name,name_key) values(uid,chosen,canonical)
  on conflict(user_id) do update set full_name=excluded.full_name,name_key=excluded.name_key;
 exception when unique_violation then raise exception 'This name is already in use. Please choose another.'; end;
 insert into public.journal_preferences(user_id,level,bio,default_privacy,private_account,public_profile,show_level,show_bio,show_journals,show_calendar,show_joined)
 values(uid,nullif(p_level,''),coalesce(p_bio,''),p_default,p_private,p_allow,p_show_level,p_show_bio,p_show_journals,p_show_calendar,p_show_joined)
 on conflict(user_id) do update set level=excluded.level,bio=excluded.bio,default_privacy=excluded.default_privacy,private_account=excluded.private_account,public_profile=excluded.public_profile,show_level=excluded.show_level,show_bio=excluded.show_bio,show_journals=excluded.show_journals,show_calendar=excluded.show_calendar,show_joined=excluded.show_joined returning joined into joined_at;
 update public.journal_profiles set display_name=public_alias,
 level=case when not enabled or p_show_level then nullif(p_level,'') else null end,
 bio=case when not enabled or p_show_bio then coalesce(p_bio,'') else null end,
 public_profile=enabled,show_journals=enabled and p_show_journals,show_calendar=enabled and p_show_calendar,
 joined=case when enabled and p_show_joined then joined_at else null end where id=uid;
end;
$$;
revoke all on function arpree_internal.save_settings(text,text,text,text,boolean,boolean,boolean,boolean,boolean,boolean,boolean) from public,anon,authenticated;
grant execute on function arpree_internal.save_settings(text,text,text,text,boolean,boolean,boolean,boolean,boolean,boolean,boolean) to authenticated;
create or replace function public.save_journal_settings(p_name text,p_level text,p_bio text,p_default text,p_private boolean,p_allow boolean,p_show_level boolean,p_show_bio boolean,p_show_journals boolean,p_show_calendar boolean,p_show_joined boolean)
returns void language sql security invoker set search_path='' as $$
 select arpree_internal.save_settings(p_name,p_level,p_bio,p_default,p_private,p_allow,p_show_level,p_show_bio,p_show_journals,p_show_calendar,p_show_joined)
$$;
revoke all on function public.save_journal_settings(text,text,text,text,boolean,boolean,boolean,boolean,boolean,boolean,boolean) from public,anon;
grant execute on function public.save_journal_settings(text,text,text,text,boolean,boolean,boolean,boolean,boolean,boolean,boolean) to authenticated;

-- Reserve the existing owner's public account handle permanently.
-- Additional personal-name variants are inserted privately by the operator.
insert into arpree_internal.reserved_names(name_key,owner_id)
select name_key,user_id from public.journal_private_names
where name_key='aaloopraantha';

notify pgrst,'reload schema';

   or exists(select 1 from arpree_internal.reserved_names r where r.name_key=canonical and r.owner_id is distinct from uid)
  then raise exception 'This name is reserved. Please choose another.'; end if;
 end if;
 insert into public.journal_profiles(id,display_name,level,public_profile,show_journals,show_calendar)
 values(uid,public_alias,null,false,false,false) on conflict(id) do nothing;
 begin
  insert into public.journal_private_names(user_id,full_name,name_key) values(uid,chosen,canonical)
  on conflict(user_id) do update set full_name=excluded.full_name,name_key=excluded.name_key;
 exception when unique_violation then raise exception 'This name is already in use. Please choose another.'; end;
 insert into public.journal_preferences(user_id,level,bio,default_privacy,private_account,public_profile,show_level,show_bio,show_journals,show_calendar,show_joined)
 values(uid,nullif(p_level,''),coalesce(p_bio,''),p_default,p_private,p_allow,p_show_level,p_show_bio,p_show_journals,p_show_calendar,p_show_joined)
 on conflict(user_id) do update set level=excluded.level,bio=excluded.bio,default_privacy=excluded.default_privacy,private_account=excluded.private_account,public_profile=excluded.public_profile,show_level=excluded.show_level,show_bio=excluded.show_bio,show_journals=excluded.show_journals,show_calendar=excluded.show_calendar,show_joined=excluded.show_joined returning joined into joined_at;
 update public.journal_profiles set display_name=public_alias,
 level=case when not enabled or p_show_level then nullif(p_level,'') else null end,
 bio=case when not enabled or p_show_bio then coalesce(p_bio,'') else null end,
 public_profile=enabled,show_journals=enabled and p_show_journals,show_calendar=enabled and p_show_calendar,
 joined=case when enabled and p_show_joined then joined_at else null end where id=uid;
end;
$$;
revoke all on function arpree_internal.save_settings(text,text,text,text,boolean,boolean,boolean,boolean,boolean,boolean,boolean) from public,anon,authenticated;
grant execute on function arpree_internal.save_settings(text,text,text,text,boolean,boolean,boolean,boolean,boolean,boolean,boolean) to authenticated;
create or replace function public.save_journal_settings(p_name text,p_level text,p_bio text,p_default text,p_private boolean,p_allow boolean,p_show_level boolean,p_show_bio boolean,p_show_journals boolean,p_show_calendar boolean,p_show_joined boolean)
returns void language sql security invoker set search_path='' as $$
 select arpree_internal.save_settings(p_name,p_level,p_bio,p_default,p_private,p_allow,p_show_level,p_show_bio,p_show_journals,p_show_calendar,p_show_joined)
$$;
revoke all on function public.save_journal_settings(text,text,text,text,boolean,boolean,boolean,boolean,boolean,boolean,boolean) from public,anon;
grant execute on function public.save_journal_settings(text,text,text,text,boolean,boolean,boolean,boolean,boolean,boolean,boolean) to authenticated;
-- Site-specific owner reservations are populated privately during deployment.
notify pgrst,'reload schema';
