-- Public display names remain visible. Validate all inserts and renames.
create schema arpree_name_rules;
revoke all on schema arpree_name_rules from public,anon,authenticated;
grant usage on schema arpree_name_rules to authenticated;
create function arpree_name_rules.name_key(value text) returns text
language sql immutable strict set search_path='' as $$
 select regexp_replace(translate(lower(normalize(value,NFKC)),
 'àáâãäåçèéêëìíîïñòóôõöùúûüýÿ','aaaaaaceeeeiiiinooooouuuuyy'),'[^[:alnum:]]','','g')
$$;
revoke all on function arpree_name_rules.name_key(text) from public,anon,authenticated;
grant execute on function arpree_name_rules.name_key(text) to authenticated;
create table arpree_name_rules.reserved_names (
 name_key text primary key,
 owner_id uuid references auth.users(id) on delete set null
);
alter table arpree_name_rules.reserved_names enable row level security;
revoke all on arpree_name_rules.reserved_names from public,anon,authenticated;
insert into arpree_name_rules.reserved_names(name_key,owner_id)
select 'aaloopraantha',id from public.journal_profiles where arpree_name_rules.name_key(display_name)='aaloopraantha';
create unique index journal_profiles_unique_name_key on public.journal_profiles(arpree_name_rules.name_key(display_name));
create function arpree_name_rules.name_is_blocked(value text) returns boolean
language sql immutable strict set search_path='' as $$
 select lower(normalize(value,NFKC)) ~ '(^|[^[:alnum:]])(ass|arse|bitch|slut|whore|dick|piss|pute|putain|merde|con|connard|connasse|salope|encule|enculé|bordel|chutiya|bhosdi|gandu|gaand|randi|harami|kutta|kamina)([^[:alnum:]]|$)'
 or translate(arpree_name_rules.name_key(value),'013457','oleast') ~ '(fuck|fuk|fck|motherf|shit|shlt|bitch|bltch|asshole|bastard|cocksucker|dickhead|porn|nigger|nigga|faggot|rapist|killyourself|connard|connasse|salope|encule|putain|fdp|madarchod|maderchod|behenchod|bhenchod|bahenchod|banchod|chutiya|chootiya|bhosdike|bhosdi|gandu|gaandu|haramzada)'
$$;
revoke all on function arpree_name_rules.name_is_blocked(text) from public,anon,authenticated;
create function arpree_name_rules.validate_display_name() returns trigger
language plpgsql security definer set search_path='' as $$
declare chosen text; canonical text; previous_name text;
begin
 if TG_OP='UPDATE' then
  if NEW.display_name is not distinct from OLD.display_name then return NEW; end if;
 else
  -- Existing RPC first attempts an insert with ON CONFLICT DO NOTHING.
  select display_name into previous_name from public.journal_profiles where id=NEW.id;
  if previous_name is not null and NEW.display_name=previous_name then return NEW; end if;
 end if;
 chosen:=trim(normalize(NEW.display_name,NFKC));
 canonical:=arpree_name_rules.name_key(chosen);
 if chosen is null or char_length(chosen) not between 2 and 50 or chosen !~ '^[[:alnum:] ._''’-]+$' or chosen !~ '[[:alpha:]]' or length(canonical)<2 then
  raise exception 'Choose a name of 2–50 characters using letters, numbers, spaces or simple punctuation.';
 end if;
 if arpree_name_rules.name_is_blocked(chosen) then raise exception 'This name contains a restricted word. Please choose another.'; end if;
 if canonical ~ '^(arpree.*|admin(istrator)?[0-9]*|moderator[0-9]*|support[0-9]*|official|staff[0-9]*|teamarpree)$'
 or exists(select 1 from arpree_name_rules.reserved_names r where r.name_key=canonical and r.owner_id is distinct from NEW.id)
 then raise exception 'This name is reserved. Please choose another.'; end if;
 if exists(select 1 from public.journal_profiles p where p.id<>NEW.id and arpree_name_rules.name_key(p.display_name)=canonical)
 then raise exception 'This name is already in use. Please choose another.'; end if;
 NEW.display_name:=chosen;
 return NEW;
end;
$$;
revoke all on function arpree_name_rules.validate_display_name() from public,anon,authenticated;
create trigger journal_validate_display_name before insert or update of display_name on public.journal_profiles for each row execute function arpree_name_rules.validate_display_name();
-- Additional founder name variants are reserved privately, not in source control.
