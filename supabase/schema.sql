-- =====================================================================
-- Les Camélias – Suivi technique : schéma de la base Supabase
-- À coller UNE SEULE FOIS dans Supabase > SQL Editor > New query > Run.
-- Les droits (RG-SEC-02 / RG-SEC-03) sont appliqués ici, côté serveur :
-- un navigateur ne reçoit jamais un signalement qu'il n'a pas le droit de voir.
-- =====================================================================

-- ---------- Tables ----------
create table public.profiles (
  id            uuid primary key references auth.users(id) on delete cascade,
  email         text,
  name          text not null check (char_length(name) between 1 and 80),
  role          text not null default 'pending'
                check (role in ('cs_admin','syndic','resident','contractor','pending')),
  lot           int  check (lot between 1 and 39),
  cage          text check (cage in ('A','B','C')),
  floor         int  check (floor between 0 and 6),
  resident_type text check (char_length(resident_type) <= 40),
  category      text check (category in ('plumbing','electricity','door','elevator','cleanliness','damage')),
  requested_at  timestamptz not null default now()
);

create table public.settings (
  id          boolean primary key default true check (id),
  invite_code text not null check (char_length(invite_code) between 4 and 40)
);
-- Code d'invitation initial tiré au hasard ; le CS le lit et le change dans l'écran Administration.
insert into public.settings (invite_code)
values (upper(substr(md5(random()::text || clock_timestamp()::text), 1, 8)));

create table public.code_attempts (
  user_id uuid primary key references auth.users(id) on delete cascade,
  n       int not null default 0,
  last_at timestamptz not null default now()
);

create table public.tickets (
  num                 int generated always as identity primary key,
  floor               int not null check (floor between -2 and 6),
  x                   numeric(5,2) not null check (x between 0 and 100),
  y                   numeric(5,2) not null check (y between 0 and 100),
  target_type         text not null check (target_type in ('COMMON','LOT','PARKING','CAVE')),
  target_id           text not null default '' check (char_length(target_id) <= 40),
  lot_number          int check (lot_number between 1 and 39),
  room                text not null default 'NONE' check (char_length(room) <= 20),
  location            text not null check (char_length(location) between 1 and 120),
  title               text not null check (char_length(title) between 1 and 50),
  category            text not null check (category in ('plumbing','electricity','door','elevator','cleanliness','damage')),
  urgency             text not null check (urgency in ('low','medium','high')),
  status              text not null default 'reported' check (status in ('reported','in_progress','resolved')),
  date                date not null default current_date,
  author_id           uuid references auth.users(id) on delete set null,
  author              text not null default '' check (char_length(author) <= 80),
  description         text not null default '' check (char_length(description) <= 4000),
  os_number           text not null default '' check (char_length(os_number) <= 40),
  assigned_contractor text not null default '' check (char_length(assigned_contractor) <= 80),
  source              text not null default 'app' check (source in ('app','whatsapp','json')),
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  check (target_type <> 'LOT' or lot_number is not null)
);
create index tickets_floor_idx on public.tickets (floor);

-- ---------- Fonctions d'identité (lues par les règles d'accès) ----------
create function public.my_role() returns text
language sql stable security definer set search_path = '' as
$$ select role from public.profiles where id = auth.uid() $$;

create function public.my_lot() returns int
language sql stable security definer set search_path = '' as
$$ select lot from public.profiles where id = auth.uid() $$;

create function public.my_category() returns text
language sql stable security definer set search_path = '' as
$$ select category from public.profiles where id = auth.uid() $$;

-- ---------- Règles d'accès (row level security) ----------
alter table public.profiles      enable row level security;
alter table public.settings      enable row level security;
alter table public.code_attempts enable row level security;   -- aucune règle : inaccessible depuis le navigateur
alter table public.tickets       enable row level security;

-- Profils : chacun lit le sien ; le Conseil syndical lit, modifie et supprime tous les profils.
create policy profiles_select on public.profiles for select to authenticated
  using (id = auth.uid() or public.my_role() = 'cs_admin');
create policy profiles_update on public.profiles for update to authenticated
  using (public.my_role() = 'cs_admin') with check (public.my_role() = 'cs_admin');
create policy profiles_delete on public.profiles for delete to authenticated
  using (public.my_role() = 'cs_admin');
-- Pas de règle d'insertion : un profil ne se crée que par request_access().

-- Code d'invitation : Conseil syndical uniquement.
create policy settings_select on public.settings for select to authenticated
  using (public.my_role() = 'cs_admin');
create policy settings_update on public.settings for update to authenticated
  using (public.my_role() = 'cs_admin') with check (public.my_role() = 'cs_admin');

-- Signalements, lecture (RG-SEC-03), table : CS et syndic (tout) ; prestataire (sa catégorie).
-- Résidents et comptes en attente passent par la vue tickets_feed (plus bas), qui masque
-- l'auteur et le détail des logements des autres.
create policy tickets_select on public.tickets for select to authenticated using (
  case public.my_role()
    when 'cs_admin'   then true
    when 'syndic'     then true
    when 'contractor' then category = public.my_category()
    else false
  end);

-- Création : CS, syndic, résident (un résident ne déclare en privatif que pour son logement).
create policy tickets_insert on public.tickets for insert to authenticated with check (
  case public.my_role()
    when 'cs_admin' then true
    when 'syndic'   then true
    when 'resident' then target_type <> 'LOT' or lot_number = public.my_lot()
    else false
  end);

-- Modification : CS et syndic (tout) ; prestataire (statut de sa catégorie, voir le déclencheur).
create policy tickets_update on public.tickets for update to authenticated
  using (public.my_role() in ('cs_admin','syndic')
         or (public.my_role() = 'contractor' and category = public.my_category()))
  with check (public.my_role() in ('cs_admin','syndic')
         or (public.my_role() = 'contractor' and category = public.my_category()));

-- Suppression : Conseil syndical uniquement.
create policy tickets_delete on public.tickets for delete to authenticated
  using (public.my_role() = 'cs_admin');

-- ---------- Déclencheurs ----------
create function public.tickets_before_insert() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r text; n text;
begin
  if auth.uid() is null then return new; end if;            -- éditeur SQL / maintenance
  select role, name into r, n from public.profiles where id = auth.uid();
  new.author_id  := auth.uid();
  new.created_at := now();
  new.updated_at := now();
  if new.target_type <> 'LOT' then new.lot_number := null; end if;
  if r = 'resident' then                                     -- un résident ne fixe ni statut, ni OS, ni auteur
    new.status := 'reported'; new.os_number := ''; new.assigned_contractor := '';
    new.source := 'app'; new.date := current_date; new.author := n;
  elsif new.source = 'app' or new.author = '' then
    new.author := n;                                         -- les imports gardent l'auteur d'origine
  end if;
  return new;
end $$;
create trigger tickets_bi before insert on public.tickets
  for each row execute function public.tickets_before_insert();

create function public.tickets_before_update() returns trigger
language plpgsql security definer set search_path = '' as $$
declare s text;
begin
  if auth.uid() is null then return new; end if;
  if public.my_role() = 'contractor' then                   -- un prestataire ne change que le statut
    s := new.status; new := old; new.status := s;
  end if;
  new.author_id  := old.author_id;
  new.created_at := old.created_at;
  new.updated_at := now();
  if new.target_type <> 'LOT' then new.lot_number := null; end if;
  return new;
end $$;
create trigger tickets_bu before update on public.tickets
  for each row execute function public.tickets_before_update();

-- Il doit toujours rester au moins un membre du Conseil syndical.
create function public.profiles_keep_admin() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if old.role = 'cs_admin' and (tg_op = 'DELETE' or new.role <> 'cs_admin')
     and not exists (select 1 from public.profiles where role = 'cs_admin' and id <> old.id) then
    raise exception 'Il doit rester au moins un membre du Conseil syndical.';
  end if;
  if tg_op = 'UPDATE' then
    new.id := old.id; new.email := old.email; new.requested_at := old.requested_at;
    if new.role <> 'contractor' then new.category := null; end if;
    return new;
  end if;
  return old;
end $$;
create trigger profiles_guard before update or delete on public.profiles
  for each row execute function public.profiles_keep_admin();

-- ---------- Fonctions appelées par l'application ----------
-- Demande d'accès après connexion (RG-SSO-02/03). Renvoie :
--   'cs_admin' (tout premier inscrit : il devient le Conseil syndical), 'pending',
--   'bad_code', 'locked' (trop d'essais), ou le rôle existant si le profil existe déjà.
create function public.request_access(p_name text, p_type text, p_cage text, p_floor int, p_lot int, p_code text)
returns text language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); r text; mail text := auth.jwt() ->> 'email'; a public.code_attempts;
begin
  if uid is null then raise exception 'Connexion requise.'; end if;
  select role into r from public.profiles where id = uid;
  if r is not null then return r; end if;
  lock table public.profiles in share row exclusive mode;
  if not exists (select 1 from public.profiles) then
    insert into public.profiles (id, email, name, role, lot, cage, floor, resident_type)
    values (uid, mail, btrim(p_name), 'cs_admin', p_lot, p_cage, p_floor, p_type);
    return 'cs_admin';
  end if;
  select * into a from public.code_attempts where user_id = uid;
  if a.n >= 8 and a.last_at > now() - interval '1 hour' then return 'locked'; end if;
  if upper(btrim(coalesce(p_code, ''))) <> (select upper(invite_code) from public.settings) then
    insert into public.code_attempts (user_id, n, last_at) values (uid, 1, now())
    on conflict (user_id) do update
      set n = case when public.code_attempts.last_at > now() - interval '1 hour'
                   then public.code_attempts.n + 1 else 1 end,
          last_at = now();
    return 'bad_code';
  end if;
  delete from public.code_attempts where user_id = uid;
  insert into public.profiles (id, email, name, role, lot, cage, floor, resident_type)
  values (uid, mail, btrim(p_name), 'pending', p_lot, p_cage, p_floor, p_type);
  return 'pending';
end $$;

-- Nombre de signalements privatifs masqués à l'utilisateur (pour le bandeau d'information).
create function public.hidden_private_count() returns int
language sql stable security definer set search_path = '' as $$
  select count(*)::int from public.tickets t
  where t.target_type = 'LOT' and case public.my_role()
    when 'resident' then t.lot_number is distinct from public.my_lot()
    when 'pending'  then true
    else false end
$$;

-- ---------- Privilèges ----------
revoke all on public.profiles, public.settings, public.code_attempts, public.tickets from anon;
revoke all on public.code_attempts from authenticated;
grant select, update, delete on public.profiles to authenticated;
grant select, update on public.settings to authenticated;
revoke select on public.tickets from authenticated;
grant insert, update, delete on public.tickets to authenticated;
-- Le nom de l'auteur ne se lit pas directement dans la table (voir la vue tickets_feed).
grant select (num, floor, x, y, target_type, target_id, lot_number, room, location,
              title, category, urgency, status, date, description, os_number,
              assigned_contractor, source, created_at, updated_at)
  on public.tickets to authenticated;

-- 3. Vue de lecture : applique le masquage selon le profil de l'utilisateur.
drop view if exists public.tickets_feed;
create view public.tickets_feed as
select s.num, s.floor,
  case when s.detail then s.x end                                     as x,
  case when s.detail then s.y end                                     as y,
  s.target_type,
  case when s.detail then s.target_id else '' end                     as target_id,
  case when s.detail then s.lot_number end                            as lot_number,
  case when s.detail then s.room else 'NONE' end                      as room,
  case when s.detail then s.location else 'Logement privé' end        as location,
  case when s.detail then s.title else 'Incident dans un logement privé' end as title,
  s.category, s.urgency, s.status, s.date,
  case when s.show_author then s.author else '' end                   as author,
  case when s.detail then s.description else '' end                   as description,
  case when s.detail then s.os_number else '' end                     as os_number,
  case when s.detail then s.assigned_contractor else '' end           as assigned_contractor,
  case when s.detail then s.source else 'app' end                     as source,
  s.created_at, s.updated_at,
  s.detail                                                            as detail
from (
  select t.*,
    (public.my_role() in ('cs_admin','syndic','contractor')
       or t.target_type <> 'LOT'
       or t.lot_number = public.my_lot())                             as detail,
    (public.my_role() in ('cs_admin','syndic')
       or t.author_id = auth.uid())                                   as show_author
  from public.tickets t
  where case public.my_role()
          when 'cs_admin'   then true
          when 'syndic'     then true
          when 'contractor' then t.category = public.my_category()
          when 'resident'   then true
          else false
        end
) s;
revoke all on public.tickets_feed from public, anon;
grant select on public.tickets_feed to authenticated;

revoke execute on function public.request_access(text,text,text,int,int,text) from public, anon;
revoke execute on function public.hidden_private_count() from public, anon;
grant execute on function public.request_access(text,text,text,int,int,text) to authenticated;
grant execute on function public.hidden_private_count() to authenticated;
grant execute on function public.my_role(), public.my_lot(), public.my_category() to authenticated;

-- ---------- Plans : espace de stockage privé ----------
insert into storage.buckets (id, name, public) values ('plans', 'plans', false)
on conflict (id) do nothing;
create policy plans_read on storage.objects for select to authenticated
  using (bucket_id = 'plans' and public.my_role() is not null and public.my_role() <> 'pending');
create policy plans_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'plans' and public.my_role() = 'cs_admin');
create policy plans_update on storage.objects for update to authenticated
  using (bucket_id = 'plans' and public.my_role() = 'cs_admin')
  with check (bucket_id = 'plans' and public.my_role() = 'cs_admin');
create policy plans_delete on storage.objects for delete to authenticated
  using (bucket_id = 'plans' and public.my_role() = 'cs_admin');

-- =====================================================================
-- Corbeille, restauration et journal des modifications (patch du 11/11/2026, intégré)
-- =====================================================================
-- 1. Colonnes de la corbeille
alter table public.tickets add column if not exists deleted_at timestamptz;
alter table public.tickets add column if not exists deleted_by uuid references auth.users(id) on delete set null;
create index if not exists tickets_deleted_idx on public.tickets (deleted_at);

-- 2. Règles d'accès : seul le Conseil syndical voit et modifie un incident supprimé
drop policy if exists tickets_select on public.tickets;
create policy tickets_select on public.tickets for select to authenticated using (
  case public.my_role()
    when 'cs_admin'   then true
    when 'syndic'     then deleted_at is null
    when 'contractor' then deleted_at is null and category = public.my_category()
    else false
  end);
drop policy if exists tickets_update on public.tickets;
create policy tickets_update on public.tickets for update to authenticated
  using (public.my_role() = 'cs_admin'
         or (deleted_at is null and (public.my_role() = 'syndic'
              or (public.my_role() = 'contractor' and category = public.my_category()))))
  with check (public.my_role() = 'cs_admin'
         or (deleted_at is null and (public.my_role() = 'syndic'
              or (public.my_role() = 'contractor' and category = public.my_category()))));

-- 3. Déclencheurs : seul le Conseil syndical peut supprimer / restaurer
create or replace function public.tickets_before_insert() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r text; n text;
begin
  if auth.uid() is null then return new; end if;            -- éditeur SQL / maintenance
  select role, name into r, n from public.profiles where id = auth.uid();
  new.author_id  := auth.uid();
  new.created_at := now();
  new.updated_at := now();
  new.deleted_at := null; new.deleted_by := null;
  if new.target_type <> 'LOT' then new.lot_number := null; end if;
  if r = 'resident' then                                     -- un résident ne fixe ni statut, ni OS, ni auteur
    new.status := 'reported'; new.os_number := ''; new.assigned_contractor := '';
    new.source := 'app'; new.date := current_date; new.author := n;
  elsif new.source = 'app' or new.author = '' then
    new.author := n;                                         -- les imports gardent l'auteur d'origine
  end if;
  return new;
end $$;

create or replace function public.tickets_before_update() returns trigger
language plpgsql security definer set search_path = '' as $$
declare s text;
begin
  if auth.uid() is null then return new; end if;
  if public.my_role() = 'contractor' then                   -- un prestataire ne change que le statut
    s := new.status; new := old; new.status := s;
  end if;
  new.author_id  := old.author_id;
  new.created_at := old.created_at;
  new.updated_at := now();
  if new.target_type <> 'LOT' then new.lot_number := null; end if;
  if public.my_role() <> 'cs_admin' then                     -- corbeille : Conseil syndical seul
    new.deleted_at := old.deleted_at; new.deleted_by := old.deleted_by;
  elsif new.deleted_at is distinct from old.deleted_at then
    new.deleted_by := case when new.deleted_at is null then null else auth.uid() end;
    new.deleted_at := case when new.deleted_at is null then null else now() end;
  end if;
  return new;
end $$;

-- 4. Journal des modifications (écrit par déclencheur, lu par le Conseil syndical seul)
create table if not exists public.ticket_log (
  id           bigint generated always as identity primary key,
  at           timestamptz not null default now(),
  ticket_num   int not null,
  ticket_title text,
  actor_id     uuid,
  actor_name   text not null default 'Système',
  action       text not null check (action in ('created','status','os','edited','deleted','restored','purged')),
  detail       text not null default ''
);
create index if not exists ticket_log_at_idx on public.ticket_log (at desc);
alter table public.ticket_log enable row level security;
drop policy if exists log_select on public.ticket_log;
create policy log_select on public.ticket_log for select to authenticated
  using (public.my_role() = 'cs_admin');
revoke all on public.ticket_log from public, anon, authenticated;
grant select on public.ticket_log to authenticated;

create or replace function public.tickets_log() returns trigger
language plpgsql security definer set search_path = '' as $$
declare an text := coalesce((select name from public.profiles where id = auth.uid()), 'Système');
begin
  if tg_op = 'INSERT' then
    insert into public.ticket_log(ticket_num, ticket_title, actor_id, actor_name, action, detail)
    values (new.num, new.title, auth.uid(), an, 'created', new.status);
  elsif tg_op = 'UPDATE' then
    if new.deleted_at is distinct from old.deleted_at then
      insert into public.ticket_log(ticket_num, ticket_title, actor_id, actor_name, action)
      values (new.num, new.title, auth.uid(), an, case when new.deleted_at is null then 'restored' else 'deleted' end);
    end if;
    if new.status is distinct from old.status then
      insert into public.ticket_log(ticket_num, ticket_title, actor_id, actor_name, action, detail)
      values (new.num, new.title, auth.uid(), an, 'status', old.status || ' > ' || new.status);
    end if;
    if new.os_number is distinct from old.os_number or new.assigned_contractor is distinct from old.assigned_contractor then
      insert into public.ticket_log(ticket_num, ticket_title, actor_id, actor_name, action, detail)
      values (new.num, new.title, auth.uid(), an, 'os',
              coalesce(nullif(new.os_number, ''), '-') || ' / ' || coalesce(nullif(new.assigned_contractor, ''), '-'));
    end if;
    if (new.title, new.description, new.category, new.urgency, new.location)
       is distinct from (old.title, old.description, old.category, old.urgency, old.location) then
      insert into public.ticket_log(ticket_num, ticket_title, actor_id, actor_name, action)
      values (new.num, new.title, auth.uid(), an, 'edited');
    end if;
  else  -- suppression définitive : on garde la trace, mais plus le titre (donnée personnelle potentielle)
    insert into public.ticket_log(ticket_num, actor_id, actor_name, action)
    values (old.num, auth.uid(), an, 'purged');
    update public.ticket_log set ticket_title = null where ticket_num = old.num and ticket_title is not null;
  end if;
  return null;
end $$;
drop trigger if exists tickets_log_t on public.tickets;
create trigger tickets_log_t after insert or update or delete on public.tickets
  for each row execute function public.tickets_log();

-- 5. Vues : la vue de lecture ignore la corbeille ; une vue réservée au Conseil syndical la liste
drop view if exists public.tickets_feed;
create view public.tickets_feed as
select s.num, s.floor,
  case when s.detail then s.x end                                     as x,
  case when s.detail then s.y end                                     as y,
  s.target_type,
  case when s.detail then s.target_id else '' end                     as target_id,
  case when s.detail then s.lot_number end                            as lot_number,
  case when s.detail then s.room else 'NONE' end                      as room,
  case when s.detail then s.location else 'Logement privé' end        as location,
  case when s.detail then s.title else 'Incident dans un logement privé' end as title,
  s.category, s.urgency, s.status, s.date,
  case when s.show_author then s.author else '' end                   as author,
  case when s.detail then s.description else '' end                   as description,
  case when s.detail then s.os_number else '' end                     as os_number,
  case when s.detail then s.assigned_contractor else '' end           as assigned_contractor,
  case when s.detail then s.source else 'app' end                     as source,
  s.created_at, s.updated_at,
  s.detail                                                            as detail
from (
  select t.*,
    (public.my_role() in ('cs_admin','syndic','contractor')
       or t.target_type <> 'LOT'
       or t.lot_number = public.my_lot())                             as detail,
    (public.my_role() in ('cs_admin','syndic')
       or t.author_id = auth.uid())                                   as show_author
  from public.tickets t
  where t.deleted_at is null
    and case public.my_role()
          when 'cs_admin'   then true
          when 'syndic'     then true
          when 'contractor' then t.category = public.my_category()
          when 'resident'   then true
          else false
        end
) s;
revoke all on public.tickets_feed from public, anon;
grant select on public.tickets_feed to authenticated;

drop view if exists public.tickets_trash;
create view public.tickets_trash as
select t.num, t.floor, t.target_type, t.target_id, t.location, t.title, t.category, t.urgency,
       t.status, t.date, t.author, t.description, t.deleted_at,
       coalesce(p.name, '-') as deleted_by_name
from public.tickets t
left join public.profiles p on p.id = t.deleted_by
where public.my_role() = 'cs_admin' and t.deleted_at is not null;
revoke all on public.tickets_trash from public, anon;
grant select on public.tickets_trash to authenticated;

-- ---------- Import sans doublons (patch 2026-11-12_import_doublons.sql) ----------
alter table public.tickets add column if not exists import_key text;

-- Une empreinte ne peut exister qu'une fois (les signalements saisis à la main n'en ont pas).
create unique index if not exists tickets_import_key_uq on public.tickets (import_key);

-- Le navigateur n'a pas besoin de lire l'empreinte directement (voir known_imports ci-dessous).
-- Les droits de lecture sont déjà limités colonne par colonne : import_key n'en fait pas partie.

-- Seuls les imports (CS, syndic) portent une empreinte ; elle ne change jamais ensuite.
create or replace function public.tickets_import_key_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if auth.uid() is not null and (new.source = 'app' or public.my_role() not in ('cs_admin','syndic')) then
      new.import_key := null;
    end if;
    if new.import_key is not null then new.import_key := left(new.import_key, 80); end if;
  else
    new.import_key := old.import_key;
  end if;
  return new;
end $$;

drop trigger if exists tickets_key_t on public.tickets;
create trigger tickets_key_t before insert or update on public.tickets
  for each row execute function public.tickets_import_key_guard();

-- Liste des empreintes déjà importées (corbeille comprise), réservée au CS et au syndic.
create or replace function public.known_imports()
returns table (import_key text, num int, deleted boolean)
language sql stable security definer set search_path = '' as $$
  select t.import_key, t.num, t.deleted_at is not null
  from public.tickets t
  where t.import_key is not null and public.my_role() in ('cs_admin','syndic')
$$;
revoke execute on function public.known_imports() from public, anon;
grant execute on function public.known_imports() to authenticated;

-- ---------- Administrateur (patch 2026-11-13_administrateur.sql) ----------
-- 1. Marque « administrateur » sur le profil
alter table public.profiles add column if not exists is_admin boolean not null default false;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = '' as
$$ select coalesce((select p.is_admin and p.role = 'cs_admin' from public.profiles p where p.id = auth.uid()), false) $$;
revoke execute on function public.is_admin() from public, anon;
grant execute on function public.is_admin() to authenticated;

-- Le premier membre du Conseil syndical inscrit devient administrateur (s'il n'y en a pas encore).
update public.profiles set is_admin = true
where not exists (select 1 from public.profiles where is_admin)
  and id = (select id from public.profiles where role = 'cs_admin' order by requested_at limit 1);

-- 2. Protection du compte administrateur
create or replace function public.profiles_keep_admin() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is not null and old.is_admin and not public.is_admin() then
    raise exception 'Seul l''administrateur peut modifier ou retirer ce compte.';
  end if;
  if old.is_admin and (tg_op = 'DELETE' or not new.is_admin or new.role <> 'cs_admin')
     and not exists (select 1 from public.profiles where is_admin and id <> old.id) then
    raise exception 'Il doit rester au moins un administrateur.';
  end if;
  if old.role = 'cs_admin' and (tg_op = 'DELETE' or new.role <> 'cs_admin')
     and not exists (select 1 from public.profiles where role = 'cs_admin' and id <> old.id) then
    raise exception 'Il doit rester au moins un membre du Conseil syndical.';
  end if;
  if tg_op = 'UPDATE' then
    new.id := old.id; new.email := old.email; new.requested_at := old.requested_at;
    if auth.uid() is not null and not public.is_admin() then new.is_admin := old.is_admin; end if;
    if new.is_admin and new.role <> 'cs_admin' then
      raise exception 'Un administrateur doit être membre du Conseil syndical.';
    end if;
    if new.role <> 'contractor' then new.category := null; end if;
    return new;
  end if;
  return old;
end $$;

-- Le tout premier inscrit devient Conseil syndical et administrateur.
create or replace function public.request_access(p_name text, p_type text, p_cage text, p_floor int, p_lot int, p_code text)
returns text language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); r text; mail text := auth.jwt() ->> 'email'; a public.code_attempts;
begin
  if uid is null then raise exception 'Connexion requise.'; end if;
  select role into r from public.profiles where id = uid;
  if r is not null then return r; end if;
  lock table public.profiles in share row exclusive mode;
  if not exists (select 1 from public.profiles) then
    insert into public.profiles (id, email, name, role, is_admin, lot, cage, floor, resident_type)
    values (uid, mail, btrim(p_name), 'cs_admin', true, p_lot, p_cage, p_floor, p_type);
    return 'cs_admin';
  end if;
  select * into a from public.code_attempts where user_id = uid;
  if a.n >= 8 and a.last_at > now() - interval '1 hour' then return 'locked'; end if;
  if upper(btrim(coalesce(p_code, ''))) <> (select upper(invite_code) from public.settings) then
    insert into public.code_attempts (user_id, n, last_at) values (uid, 1, now())
    on conflict (user_id) do update
      set n = case when public.code_attempts.last_at > now() - interval '1 hour'
                   then public.code_attempts.n + 1 else 1 end,
          last_at = now();
    return 'bad_code';
  end if;
  delete from public.code_attempts where user_id = uid;
  insert into public.profiles (id, email, name, role, lot, cage, floor, resident_type)
  values (uid, mail, btrim(p_name), 'pending', p_lot, p_cage, p_floor, p_type);
  return 'pending';
end $$;

-- 3. Incidents supprimés : visibles et modifiables par l'administrateur seul
drop policy if exists tickets_select on public.tickets;
create policy tickets_select on public.tickets for select to authenticated using (
  case public.my_role()
    when 'cs_admin'   then deleted_at is null or public.is_admin()
    when 'syndic'     then deleted_at is null
    when 'contractor' then deleted_at is null and category = public.my_category()
    else false
  end);
drop policy if exists tickets_update on public.tickets;
create policy tickets_update on public.tickets for update to authenticated
  using (public.is_admin()
         or (deleted_at is null and (public.my_role() in ('cs_admin','syndic')
              or (public.my_role() = 'contractor' and category = public.my_category()))))
  with check (public.my_role() = 'cs_admin'
         or (deleted_at is null and (public.my_role() = 'syndic'
              or (public.my_role() = 'contractor' and category = public.my_category()))));
drop policy if exists tickets_delete on public.tickets;
create policy tickets_delete on public.tickets for delete to authenticated
  using (public.is_admin());

-- Le Conseil syndical peut mettre à la corbeille ; seul l'administrateur restaure.
create or replace function public.tickets_before_update() returns trigger
language plpgsql security definer set search_path = '' as $$
declare s text;
begin
  if auth.uid() is null then return new; end if;
  if public.my_role() = 'contractor' then
    s := new.status; new := old; new.status := s;
  end if;
  new.author_id  := old.author_id;
  new.created_at := old.created_at;
  new.updated_at := now();
  if new.target_type <> 'LOT' then new.lot_number := null; end if;
  if public.my_role() <> 'cs_admin' then
    new.deleted_at := old.deleted_at; new.deleted_by := old.deleted_by;
  elsif new.deleted_at is distinct from old.deleted_at then
    if new.deleted_at is null and not public.is_admin() then   -- restaurer : administrateur seul
      new.deleted_at := old.deleted_at; new.deleted_by := old.deleted_by;
    else
      new.deleted_by := case when new.deleted_at is null then null else auth.uid() end;
      new.deleted_at := case when new.deleted_at is null then null else now() end;
    end if;
  end if;
  return new;
end $$;

-- Mise à la corbeille : passe par une fonction (les règles de lecture ne laissent plus le Conseil syndical
-- voir une ligne supprimée, donc une modification directe serait refusée).
create or replace function public.trash_ticket(p_num int) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.my_role() <> 'cs_admin' then raise exception 'Réservé au Conseil syndical.'; end if;
  update public.tickets set deleted_at = now() where num = p_num and deleted_at is null;
end $$;
revoke execute on function public.trash_ticket(int) from public, anon;
grant execute on function public.trash_ticket(int) to authenticated;

-- 4. Journal et corbeille : administrateur seul
drop policy if exists log_select on public.ticket_log;
create policy log_select on public.ticket_log for select to authenticated
  using (public.is_admin());

create or replace view public.tickets_trash as
select t.num, t.floor, t.target_type, t.target_id, t.location, t.title, t.category, t.urgency,
       t.status, t.date, t.author, t.description, t.deleted_at,
       coalesce(p.name, '-') as deleted_by_name
from public.tickets t
left join public.profiles p on p.id = t.deleted_by
where public.is_admin() and t.deleted_at is not null;

-- 5. Import : administrateur seul (appliqué aussi côté base)
create or replace function public.tickets_import_key_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if auth.uid() is not null and new.source <> 'app' and not public.is_admin() then
      raise exception 'L''import est réservé à l''administrateur.';
    end if;
    if auth.uid() is not null and new.source = 'app' then new.import_key := null; end if;
    if new.import_key is not null then new.import_key := left(new.import_key, 80); end if;
  else
    new.import_key := old.import_key;
  end if;
  return new;
end $$;

create or replace function public.known_imports()
returns table (import_key text, num int, deleted boolean)
language sql stable security definer set search_path = '' as $$
  select t.import_key, t.num, t.deleted_at is not null
  from public.tickets t
  where t.import_key is not null and public.is_admin()
$$;

-- 6. Plans : l'administrateur seul les ajoute, remplace ou supprime
drop policy if exists plans_insert on storage.objects;
create policy plans_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'plans' and public.is_admin());
drop policy if exists plans_update on storage.objects;
create policy plans_update on storage.objects for update to authenticated
  using (bucket_id = 'plans' and public.is_admin())
  with check (bucket_id = 'plans' and public.is_admin());
drop policy if exists plans_delete on storage.objects;
create policy plans_delete on storage.objects for delete to authenticated
  using (bucket_id = 'plans' and public.is_admin());


-- ---------- Photos des signalements (patch 2026-11-14_photos.sql) ----------
-- 1. Liste des photos d'un signalement (chemins dans l'espace de stockage)
alter table public.tickets add column if not exists photos text[] not null default '{}';

do $$ begin
  alter table public.tickets add constraint tickets_photos_max
    check (coalesce(array_length(photos, 1), 0) <= 6);
exception when duplicate_object then null; end $$;

-- 1 bis. Un résident doit pouvoir relire LE signalement qu'il vient de créer
-- (l'application a besoin de son numéro pour y rattacher les photos).
-- Il ne lit toujours que les colonnes autorisées, et seulement ses propres lignes :
-- tout le reste passe par la vue tickets_feed.
drop policy if exists tickets_select on public.tickets;
create policy tickets_select on public.tickets for select to authenticated using (
  case public.my_role()
    when 'cs_admin'   then deleted_at is null or public.is_admin()
    when 'syndic'     then deleted_at is null
    when 'contractor' then deleted_at is null and category = public.my_category()
    when 'resident'   then deleted_at is null and author_id = auth.uid()
    else false
  end);

-- 2. Qui a le droit de voir / d'ajouter les photos d'un signalement
create or replace function public.photo_ticket_num(p_name text) returns int
language sql immutable set search_path = '' as
$$ select case when p_name ~ '^[0-9]{1,9}/' then split_part(p_name, '/', 1)::int end $$;

create or replace function public.can_see_ticket_photos(p_num int) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.tickets t
    where t.num = p_num
      and (t.deleted_at is null or public.is_admin())
      and case public.my_role()
            when 'cs_admin'   then true
            when 'syndic'     then true
            when 'contractor' then t.category = public.my_category()
            when 'resident'   then t.target_type <> 'LOT' or t.lot_number = public.my_lot()
            else false
          end)
$$;

create or replace function public.can_add_ticket_photos(p_num int) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.tickets t
    where t.num = p_num and t.deleted_at is null
      and (t.author_id = auth.uid()
           or public.my_role() in ('cs_admin','syndic')
           or (public.my_role() = 'contractor' and t.category = public.my_category())))
$$;

revoke execute on function public.can_see_ticket_photos(int), public.can_add_ticket_photos(int),
  public.photo_ticket_num(text) from public, anon;
grant execute on function public.can_see_ticket_photos(int), public.can_add_ticket_photos(int),
  public.photo_ticket_num(text) to authenticated;

create or replace function public.can_delete_ticket_photo(p_num int) returns boolean
language sql stable security definer set search_path = '' as $$
  select public.my_role() = 'cs_admin' or exists (
    select 1 from public.tickets t
    where t.num = p_num and t.deleted_at is null and t.author_id = auth.uid())
$$;
revoke execute on function public.can_delete_ticket_photo(int) from public, anon;
grant execute on function public.can_delete_ticket_photo(int) to authenticated;

-- 3. Rattacher une photo déjà envoyée (le navigateur ne modifie jamais la colonne lui-même)
create or replace function public.add_ticket_photos(p_num int, p_paths text[])
returns text[] language plpgsql security definer set search_path = '' as $$
declare cur text[]; p text;
begin
  if not public.can_add_ticket_photos(p_num) then
    raise exception 'Vous ne pouvez pas ajouter de photo à ce signalement.';
  end if;
  select photos into cur from public.tickets where num = p_num;
  foreach p in array coalesce(p_paths, '{}') loop
    if p !~ ('^' || p_num || '/[0-9a-z]{6,40}\.(jpg|jpeg|png|webp)$') then
      raise exception 'Chemin de photo invalide.';
    end if;
    if coalesce(array_length(cur, 1), 0) >= 6 then
      raise exception 'Six photos au maximum par signalement.';
    end if;
    if not (p = any(cur)) then cur := cur || p; end if;
  end loop;
  perform set_config('app.photos_ok', '1', true);
  update public.tickets set photos = cur where num = p_num;
  perform set_config('app.photos_ok', '', true);
  return cur;
end $$;

create or replace function public.remove_ticket_photo(p_num int, p_path text)
returns text[] language plpgsql security definer set search_path = '' as $$
declare cur text[];
begin
  if not (public.my_role() = 'cs_admin'
          or exists (select 1 from public.tickets t where t.num = p_num and t.author_id = auth.uid())) then
    raise exception 'Vous ne pouvez pas retirer cette photo.';
  end if;
  perform set_config('app.photos_ok', '1', true);
  update public.tickets set photos = array_remove(photos, p_path) where num = p_num
    returning photos into cur;
  perform set_config('app.photos_ok', '', true);
  return coalesce(cur, '{}');
end $$;

revoke execute on function public.add_ticket_photos(int, text[]), public.remove_ticket_photo(int, text)
  from public, anon;
grant execute on function public.add_ticket_photos(int, text[]), public.remove_ticket_photo(int, text)
  to authenticated;

-- 4. La colonne ne se modifie pas directement depuis le navigateur
create or replace function public.tickets_photos_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if auth.uid() is not null then new.photos := '{}'; end if;
  elsif coalesce(current_setting('app.photos_ok', true), '') <> '1' then
    new.photos := old.photos;                            -- seules les fonctions ci-dessus y touchent
  end if;
  return new;
end $$;
drop trigger if exists tickets_photos_t on public.tickets;
create trigger tickets_photos_t before insert or update on public.tickets
  for each row execute function public.tickets_photos_guard();

-- 5. La vue de lecture : les photos suivent le masquage des autres détails
drop view if exists public.tickets_feed;
create view public.tickets_feed as
select s.num, s.floor,
  case when s.detail then s.x end                                     as x,
  case when s.detail then s.y end                                     as y,
  s.target_type,
  case when s.detail then s.target_id else '' end                     as target_id,
  case when s.detail then s.lot_number end                            as lot_number,
  case when s.detail then s.room else 'NONE' end                      as room,
  case when s.detail then s.location else 'Logement privé' end        as location,
  case when s.detail then s.title else 'Incident dans un logement privé' end as title,
  s.category, s.urgency, s.status, s.date,
  case when s.show_author then s.author else '' end                   as author,
  case when s.detail then s.description else '' end                   as description,
  case when s.detail then s.os_number else '' end                     as os_number,
  case when s.detail then s.assigned_contractor else '' end           as assigned_contractor,
  case when s.detail then s.source else 'app' end                     as source,
  case when s.detail then s.photos else '{}'::text[] end              as photos,
  s.created_at, s.updated_at,
  s.detail                                                            as detail
from (
  select t.*,
    (public.my_role() in ('cs_admin','syndic','contractor')
       or t.target_type <> 'LOT'
       or t.lot_number = public.my_lot())                             as detail,
    (public.my_role() in ('cs_admin','syndic')
       or t.author_id = auth.uid())                                   as show_author
  from public.tickets t
  where t.deleted_at is null
    and case public.my_role()
          when 'cs_admin'   then true
          when 'syndic'     then true
          when 'contractor' then t.category = public.my_category()
          when 'resident'   then true
          else false
        end
) s;
revoke all on public.tickets_feed from public, anon;
grant select on public.tickets_feed to authenticated;

-- 6. Espace de stockage privé des photos
insert into storage.buckets (id, name, public) values ('photos', 'photos', false)
on conflict (id) do nothing;

drop policy if exists photos_read on storage.objects;
create policy photos_read on storage.objects for select to authenticated
  using (bucket_id = 'photos' and public.can_see_ticket_photos(public.photo_ticket_num(name)));
drop policy if exists photos_insert on storage.objects;
create policy photos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'photos' and public.can_add_ticket_photos(public.photo_ticket_num(name)));
drop policy if exists photos_delete on storage.objects;
create policy photos_delete on storage.objects for delete to authenticated
  using (bucket_id = 'photos' and public.can_delete_ticket_photo(public.photo_ticket_num(name)));


-- ---------- Inscription sans code d'invitation (patch 2026-11-14_sans_code_invitation.sql) ----------
create or replace function public.request_access(p_name text, p_type text, p_cage text, p_floor int, p_lot int, p_code text)
returns text language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); r text; mail text := auth.jwt() ->> 'email';
begin
  if uid is null then raise exception 'Connexion requise.'; end if;
  select role into r from public.profiles where id = uid;
  if r is not null then return r; end if;
  lock table public.profiles in share row exclusive mode;
  if not exists (select 1 from public.profiles) then
    insert into public.profiles (id, email, name, role, is_admin, lot, cage, floor, resident_type)
    values (uid, mail, btrim(p_name), 'cs_admin', true, p_lot, p_cage, p_floor, p_type);
    return 'cs_admin';
  end if;
  if (select count(*) from public.profiles where role = 'pending') >= 40 then return 'full'; end if;
  insert into public.profiles (id, email, name, role, lot, cage, floor, resident_type)
  values (uid, mail, btrim(p_name), 'pending', p_lot, p_cage, p_floor, p_type);
  return 'pending';                                   -- p_code est ignoré (gardé pour compatibilité)
end $$;


-- ---------- Notifications sur téléphone (patch 2026-11-21_notifications.sql) ----------
create extension if not exists pg_net with schema extensions;

-- 1. Réglages internes : secret partagé avec la fonction et clés du serveur.
--    Aucun accès depuis le navigateur.
create table if not exists public.push_config (
  id            boolean primary key default true check (id),
  secret        text not null default replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''),
  vapid_public  text,
  vapid_private text
);
insert into public.push_config default values on conflict (id) do nothing;
alter table public.push_config enable row level security;
revoke all on public.push_config from anon, authenticated;

-- 2. Appareils abonnés et préférences de chacun
create table if not exists public.push_subscriptions (
  endpoint   text primary key check (endpoint ~ '^https://' and char_length(endpoint) <= 1000),
  user_id    uuid not null references auth.users(id) on delete cascade,
  p256dh     text not null check (char_length(p256dh) between 80 and 120),
  auth       text not null check (char_length(auth) between 16 and 40),
  device     text not null default '' check (char_length(device) <= 80),
  created_at timestamptz not null default now()
);
create index if not exists push_subscriptions_user_idx on public.push_subscriptions (user_id);
alter table public.push_subscriptions enable row level security;
revoke all on public.push_subscriptions from anon, authenticated;

create table if not exists public.notify_prefs (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  new_ticket boolean not null default true,
  urgent     boolean not null default true,
  access     boolean not null default true,
  status     boolean not null default true
);
alter table public.notify_prefs enable row level security;
revoke all on public.notify_prefs from anon, authenticated;

-- 3. Fonctions appelées par l'application (personne connectée)
create or replace function public.push_public_key() returns text
language sql stable security definer set search_path = '' as
$$ select vapid_public from public.push_config where public.my_role() in ('cs_admin','syndic') $$;

create or replace function public.push_subscribe(p_endpoint text, p_p256dh text, p_auth text, p_device text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if public.my_role() not in ('cs_admin','syndic') then
    raise exception 'Les notifications sont réservées au Conseil syndical et au syndic.';
  end if;
  delete from public.push_subscriptions where endpoint = p_endpoint;
  if (select count(*) from public.push_subscriptions where user_id = auth.uid()) >= 10 then
    raise exception 'Dix appareils au maximum.';
  end if;
  insert into public.push_subscriptions (endpoint, user_id, p256dh, auth, device)
  values (p_endpoint, auth.uid(), p_p256dh, p_auth, left(coalesce(p_device, ''), 80));
end $$;

create or replace function public.push_unsubscribe(p_endpoint text) returns void
language sql security definer set search_path = '' as
$$ delete from public.push_subscriptions where endpoint = p_endpoint and user_id = auth.uid() $$;

create or replace function public.push_is_registered(p_endpoint text) returns boolean
language sql stable security definer set search_path = '' as
$$ select exists (select 1 from public.push_subscriptions where endpoint = p_endpoint and user_id = auth.uid()) $$;

create or replace function public.push_my_targets()
returns table (endpoint text, p256dh text, auth text)
language sql stable security definer set search_path = '' as
$$ select s.endpoint, s.p256dh, s.auth from public.push_subscriptions s where s.user_id = auth.uid() $$;

create or replace function public.get_notify_prefs() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'new_ticket', coalesce(n.new_ticket, true), 'urgent', coalesce(n.urgent, true),
    'access', coalesce(n.access, true), 'status', coalesce(n.status, true))
  from (select 1) x left join public.notify_prefs n on n.user_id = auth.uid()
$$;

create or replace function public.set_notify_prefs(p_new boolean, p_urgent boolean, p_access boolean, p_status boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if public.my_role() not in ('cs_admin','syndic') then raise exception 'Réservé au Conseil syndical et au syndic.'; end if;
  insert into public.notify_prefs (user_id, new_ticket, urgent, access, status)
  values (auth.uid(), p_new, p_urgent, p_access, p_status)
  on conflict (user_id) do update set new_ticket = excluded.new_ticket, urgent = excluded.urgent,
    access = excluded.access, status = excluded.status;
end $$;

revoke execute on function public.push_public_key(), public.push_subscribe(text,text,text,text),
  public.push_unsubscribe(text), public.push_is_registered(text), public.push_my_targets(),
  public.get_notify_prefs(), public.set_notify_prefs(boolean,boolean,boolean,boolean) from public, anon;
grant execute on function public.push_public_key(), public.push_subscribe(text,text,text,text),
  public.push_unsubscribe(text), public.push_is_registered(text), public.push_my_targets(),
  public.get_notify_prefs(), public.set_notify_prefs(boolean,boolean,boolean,boolean) to authenticated;

-- 4. Fonctions réservées à la fonction « notify » (clé de service)
create or replace function public.push_vapid() returns table (vapid_public text, vapid_private text)
language sql stable security definer set search_path = '' as
$$ select c.vapid_public, c.vapid_private from public.push_config c $$;

create or replace function public.push_set_vapid(p_public text, p_private text) returns void
language sql security definer set search_path = '' as
$$ update public.push_config set vapid_public = p_public, vapid_private = p_private where vapid_public is null $$;

create or replace function public.push_forget(p_endpoint text) returns void
language sql security definer set search_path = '' as
$$ delete from public.push_subscriptions where endpoint = p_endpoint $$;

-- Destinataires d'un événement : rien si le secret est faux ; jamais l'auteur de l'action.
create or replace function public.push_targets(p_secret text, p_event text, p_actor uuid)
returns table (endpoint text, p256dh text, auth text)
language sql stable security definer set search_path = '' as $$
  select s.endpoint, s.p256dh, s.auth
  from public.push_subscriptions s
  join public.profiles p on p.id = s.user_id
  left join public.notify_prefs n on n.user_id = s.user_id
  where exists (select 1 from public.push_config c where c.secret = p_secret)
    and s.user_id is distinct from p_actor
    and p.role in ('cs_admin','syndic')
    and case p_event
          when 'new'    then coalesce(n.new_ticket, true)
          when 'urgent' then coalesce(n.new_ticket, true) or coalesce(n.urgent, true)
          when 'status' then coalesce(n.status, true)
          when 'access' then p.role = 'cs_admin' and coalesce(n.access, true)
          else false
        end
$$;

revoke execute on function public.push_vapid(), public.push_set_vapid(text,text), public.push_forget(text),
  public.push_targets(text,text,uuid) from public, anon, authenticated;
grant execute on function public.push_vapid(), public.push_set_vapid(text,text), public.push_forget(text),
  public.push_targets(text,text,uuid) to service_role;

-- 5. Déclencheurs : la base prévient la fonction « notify » (sans jamais bloquer un enregistrement)
create or replace function public.notify_send(p_event text, p_data jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare c public.push_config;
begin
  select * into c from public.push_config;
  if c.vapid_public is null or not exists (select 1 from public.push_subscriptions) then return; end if;
  perform net.http_post(
    url     := 'https://xjpnlwegwlkvcfvfomwl.supabase.co/functions/v1/notify',
    body    := jsonb_build_object('action','event','secret',c.secret,'event',p_event,'actor',auth.uid(),'data',p_data),
    headers := jsonb_build_object('Content-Type','application/json',
                 'Authorization','Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InhqcG5sd2Vnd2xrdmNmdmZvbXdsIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTQzMzczNTUsImV4cCI6MjEwOTkxMzM1NX0.qSRrVhl0588G5KWZatc5ZrtzKhzfjyu6LrKU4hQlDqQ'));
exception when others then
  raise warning 'Notification non envoyée : %', sqlerrm;
end $$;
revoke execute on function public.notify_send(text,jsonb) from public, anon, authenticated;

create or replace function public.tickets_notify() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.deleted_at is not null then return null; end if;
  if tg_op = 'INSERT' then
    if new.source <> 'app' then return null; end if;          -- pas de rafale lors d'un import
    perform public.notify_send(case when new.urgency = 'high' then 'urgent' else 'new' end,
      jsonb_build_object('num', new.num, 'title', new.title, 'location', new.location));
  elsif new.status is distinct from old.status then
    perform public.notify_send('status', jsonb_build_object('num', new.num, 'title', new.title, 'status', new.status));
  end if;
  return null;
end $$;
drop trigger if exists tickets_notify_t on public.tickets;
create trigger tickets_notify_t after insert or update on public.tickets
  for each row execute function public.tickets_notify();

create or replace function public.profiles_notify() returns trigger
language plpgsql security definer set search_path = '' as $$
declare nm text := btrim(new.name);
begin
  if new.role = 'pending' then
    perform public.notify_send('access', jsonb_build_object('name',
      split_part(nm, ' ', 1) || coalesce(' ' || nullif(left(split_part(nm, ' ', 2), 1), '') || '.', '')));
  end if;
  return null;
end $$;
drop trigger if exists profiles_notify_t on public.profiles;
create trigger profiles_notify_t after insert on public.profiles
  for each row execute function public.profiles_notify();



-- ---------- Recensement du local vélos (patch 2026-12-06_recensement_velos.sql) ----------
create table if not exists public.bike_census (
  user_id     uuid primary key references auth.users(id) on delete cascade,
  adult_bikes int  not null default 0 check (adult_bikes between 0 and 10),
  kid_bikes   int  not null default 0 check (kid_bikes   between 0 and 10),
  scooters    int  not null default 0 check (scooters    between 0 and 10),
  stroller    boolean not null default false,
  other       text not null default '' check (char_length(other) <= 300),
  updated_at  timestamptz not null default now()
);
alter table public.bike_census enable row level security;   -- aucune règle : inaccessible directement depuis le navigateur
revoke all on public.bike_census from anon, authenticated;

-- Vélos électriques et local préféré (ajoutés le 06/12/2026 au soir ; sans danger si la table existait déjà)
alter table public.bike_census add column if not exists e_bikes int not null default 0;
alter table public.bike_census add column if not exists park_pref text not null default 'any';
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'bike_census_e_bikes_check') then
    alter table public.bike_census add constraint bike_census_e_bikes_check check (e_bikes between 0 and 10 and e_bikes <= adult_bikes);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'bike_census_park_pref_check') then
    alter table public.bike_census add constraint bike_census_park_pref_check check (park_pref in ('hall','ss2','any'));
  end if;
end $$;

-- Les signatures changent : on retire les anciennes versions avant de les recréer.
drop function if exists public.my_bike_census();
drop function if exists public.set_bike_census(int,int,int,boolean,text);
drop function if exists public.bike_census_totals();
drop function if exists public.bike_census_list();

-- 1. Ma réponse (null si je n'ai pas encore répondu)
create or replace function public.my_bike_census()
returns table (adult_bikes int, e_bikes int, kid_bikes int, scooters int, stroller boolean, park_pref text, other text, updated_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select c.adult_bikes, c.e_bikes, c.kid_bikes, c.scooters, c.stroller, c.park_pref, c.other, c.updated_at
  from public.bike_census c
  where c.user_id = auth.uid() and public.my_role() in ('resident','cs_admin')
$$;

-- 2. Enregistrer ou modifier ma réponse
create or replace function public.set_bike_census(p_adult int, p_e int, p_kid int, p_scooter int, p_stroller boolean, p_pref text, p_other text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or coalesce(public.my_role(), '') not in ('resident','cs_admin') then
    raise exception 'Seuls les résidents peuvent répondre au recensement.';
  end if;
  insert into public.bike_census as c (user_id, adult_bikes, e_bikes, kid_bikes, scooters, stroller, park_pref, other, updated_at)
  values (auth.uid(), coalesce(p_adult,0), coalesce(p_e,0), coalesce(p_kid,0), coalesce(p_scooter,0), coalesce(p_stroller,false),
          coalesce(p_pref,'any'), left(btrim(coalesce(p_other,'')), 300), now())
  on conflict (user_id) do update set
    adult_bikes = excluded.adult_bikes, e_bikes = excluded.e_bikes, kid_bikes = excluded.kid_bikes, scooters = excluded.scooters,
    stroller = excluded.stroller, park_pref = excluded.park_pref, other = excluded.other, updated_at = now();
end $$;

-- 3. Retirer ma réponse
create or replace function public.delete_my_bike_census()
returns void language sql security definer set search_path = '' as $$
  delete from public.bike_census where user_id = auth.uid()
$$;

-- 4. Totaux par local :
--   'A' (hall A) et 'BC' (hall B-C), d'après la cage du profil : vélos adultes NON électriques que le foyer ne
--   souhaite pas mettre au 2e sous-sol, vélos enfants, trottinettes, poussettes ;
--   'SS2' (2e sous-sol) : tous les vélos électriques, plus les vélos non électriques des foyers qui préfèrent le 2e sous-sol.
create or replace function public.bike_census_totals()
returns table (local text, households bigint, adult_bikes bigint, e_bikes bigint, kid_bikes bigint, scooters bigint, strollers bigint)
language sql stable security definer set search_path = '' as $$
  with r as (
    select case when p.cage = 'A' then 'A' when p.cage in ('B','C') then 'BC' else '?' end as hall, c.*
    from public.bike_census c join public.profiles p on p.id = c.user_id
    where public.my_role() in ('resident','cs_admin','syndic')
  )
  select hall, count(*),
         coalesce(sum(case when park_pref = 'ss2' then 0 else adult_bikes - e_bikes end),0), 0::bigint,
         coalesce(sum(kid_bikes),0), coalesce(sum(scooters),0), count(*) filter (where stroller)
  from r group by hall
  union all
  select 'SS2', count(*) filter (where e_bikes > 0 or (park_pref = 'ss2' and adult_bikes > e_bikes)),
         coalesce(sum(e_bikes + case when park_pref = 'ss2' then adult_bikes - e_bikes else 0 end),0), coalesce(sum(e_bikes),0),
         0, 0, 0
  from r having count(*) > 0
  order by 1
$$;

-- 5. Détail par foyer : Conseil syndical uniquement
create or replace function public.bike_census_list()
returns table (name text, cage text, floor int, lot int, adult_bikes int, e_bikes int, kid_bikes int, scooters int, stroller boolean, park_pref text, other text, updated_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select p.name, p.cage, p.floor, p.lot, c.adult_bikes, c.e_bikes, c.kid_bikes, c.scooters, c.stroller, c.park_pref, c.other, c.updated_at
  from public.bike_census c join public.profiles p on p.id = c.user_id
  where public.my_role() = 'cs_admin'
  order by p.cage nulls last, p.floor nulls last, p.lot nulls last, p.name
$$;

revoke execute on function public.my_bike_census(), public.set_bike_census(int,int,int,int,boolean,text,text),
  public.delete_my_bike_census(), public.bike_census_totals(), public.bike_census_list() from public, anon;
grant execute on function public.my_bike_census(), public.set_bike_census(int,int,int,int,boolean,text,text),
  public.delete_my_bike_census(), public.bike_census_totals(), public.bike_census_list() to authenticated;

-- =====================================================================
-- Patch du 10/12/2026 : suppression de compte (RGPD, droit à l'effacement).
-- À coller UNE SEULE FOIS dans Supabase > SQL Editor > New query > Run
-- (après les patchs précédents ; sans danger si répété).
--
-- * Chacun peut supprimer son propre compte depuis Menu > Mon compte (sauf l'administrateur).
-- * Le bouton « Retirer » de l'administration fait désormais le même effacement complet.
--
-- Ce qui est effacé : la fiche (nom, e-mail, logement, rôle), le compte de connexion
-- (adresse e-mail, identité Google, dates de connexion), les abonnements aux notifications,
-- les préférences de notification et la réponse au recensement du local vélos.
-- Ce qui reste : les signalements, utiles au suivi de l'immeuble, signés « Ancien résident »,
-- avec leurs photos. Dans le journal, son nom est remplacé par « Ancien résident ».
-- =====================================================================

-- 1. Le déclencheur des signalements laisse l'effacement détacher l'auteur
create or replace function public.tickets_before_update() returns trigger
language plpgsql security definer set search_path = '' as $$
declare s text;
begin
  if auth.uid() is null then return new; end if;
  if coalesce(current_setting('app.account_delete', true), '') = '1' then return new; end if;  -- effacement d'un compte
  if public.my_role() = 'contractor' then
    s := new.status; new := old; new.status := s;
  end if;
  new.author_id  := old.author_id;
  new.created_at := old.created_at;
  new.updated_at := now();
  if new.target_type <> 'LOT' then new.lot_number := null; end if;
  if public.my_role() <> 'cs_admin' then
    new.deleted_at := old.deleted_at; new.deleted_by := old.deleted_by;
  elsif new.deleted_at is distinct from old.deleted_at then
    if new.deleted_at is null and not public.is_admin() then   -- restaurer : administrateur seul
      new.deleted_at := old.deleted_at; new.deleted_by := old.deleted_by;
    else
      new.deleted_by := case when new.deleted_at is null then null else auth.uid() end;
      new.deleted_at := case when new.deleted_at is null then null else now() end;
    end if;
  end if;
  return new;
end $$;

-- 2. L'effacement lui-même (interne : appelé seulement par les deux fonctions suivantes)
create or replace function public.erase_account(p_uid uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare n text;
begin
  select name into n from public.profiles where id = p_uid;
  if n is null and not exists (select 1 from auth.users where id = p_uid) then
    raise exception 'Compte introuvable.';
  end if;
  -- La fiche d'abord : le déclencheur profiles_guard refuse s'il s'agit du dernier administrateur
  -- ou du dernier membre du Conseil syndical, et rien n'est alors effacé.
  delete from public.profiles where id = p_uid;
  perform set_config('app.account_delete', '1', true);
  -- Signalements déclarés dans l'application : l'auteur devient « Ancien résident ».
  -- (Les imports WhatsApp gardent leur auteur d'origine, sauf s'il porte le même nom.)
  update public.tickets set author = 'Ancien résident'
   where author_id = p_uid and (source = 'app' or author = n);
  update public.tickets set author_id = null where author_id = p_uid;
  update public.tickets set deleted_by = null where deleted_by = p_uid;
  perform set_config('app.account_delete', '', true);
  update public.ticket_log set actor_name = 'Ancien résident', actor_id = null where actor_id = p_uid;
  -- Fichiers déposés : ils restent (photos des signalements), mais ne sont plus rattachés au compte.
  if exists (select 1 from information_schema.columns
              where table_schema = 'storage' and table_name = 'objects' and column_name = 'owner') then
    execute 'update storage.objects set owner = null where owner = $1' using p_uid;
  end if;
  if exists (select 1 from information_schema.columns
              where table_schema = 'storage' and table_name = 'objects' and column_name = 'owner_id') then
    execute 'update storage.objects set owner_id = null where owner_id = $1' using p_uid::text;
  end if;
  -- Le compte de connexion. Notifications, préférences et recensement vélos suivent (on delete cascade).
  delete from auth.users where id = p_uid;
end $$;
revoke execute on function public.erase_account(uuid) from public, anon, authenticated;

-- 3. « Supprimer mon compte » (Menu > Mon compte)
create or replace function public.delete_my_account() returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Connexion requise.'; end if;
  if public.is_admin() then
    raise exception 'L''administrateur ne peut pas supprimer son propre compte depuis l''application.';
  end if;
  perform public.erase_account(auth.uid());
end $$;

-- 4. « Retirer » (Administration) : Conseil syndical, comme avant ; jamais soi-même
create or replace function public.remove_member(p_uid uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.my_role() is distinct from 'cs_admin' then raise exception 'Réservé au Conseil syndical.'; end if;
  if p_uid = auth.uid() then raise exception 'Utilisez Menu > Mon compte pour votre propre compte.'; end if;
  if (select is_admin from public.profiles where id = p_uid) and not public.is_admin() then
    raise exception 'Seul l''administrateur peut modifier ou retirer ce compte.';
  end if;
  perform public.erase_account(p_uid);
end $$;

revoke execute on function public.delete_my_account(), public.remove_member(uuid) from public, anon;
grant execute on function public.delete_my_account(), public.remove_member(uuid) to authenticated;

-- ---------- Plusieurs lieux par signalement (patch 2026-12-11_plusieurs_lieux.sql) ----------
create or replace function public.valid_extra_locations(j jsonb) returns boolean
language sql immutable set search_path = '' as $$
  select jsonb_typeof(j) = 'array' and jsonb_array_length(j) <= 8 and not exists (
    select 1 from jsonb_array_elements(j) e
    where not (
      jsonb_typeof(e) = 'object'
      and coalesce(e->>'floor', '') ~ '^-?[0-9]$' and (e->>'floor')::int between -2 and 6
      and jsonb_typeof(e->'x') = 'number' and (e->>'x')::numeric between 0 and 100
      and jsonb_typeof(e->'y') = 'number' and (e->>'y')::numeric between 0 and 100
      and coalesce(e->>'target_type', '') in ('COMMON','PARKING','CAVE')
      and char_length(coalesce(e->>'target_id', '')) <= 40
      and char_length(coalesce(e->>'location', '')) between 1 and 120))
$$;

alter table public.tickets add column if not exists extra_locations jsonb not null default '[]'::jsonb;
do $$ begin
  alter table public.tickets add constraint tickets_extra_locations_ok check (public.valid_extra_locations(extra_locations));
exception when duplicate_object then null; end $$;

-- La vue de lecture : les lieux en plus suivent le masquage des autres détails.
create or replace view public.tickets_feed as
select s.num, s.floor,
  case when s.detail then s.x end                                     as x,
  case when s.detail then s.y end                                     as y,
  s.target_type,
  case when s.detail then s.target_id else '' end                     as target_id,
  case when s.detail then s.lot_number end                            as lot_number,
  case when s.detail then s.room else 'NONE' end                      as room,
  case when s.detail then s.location else 'Logement privé' end        as location,
  case when s.detail then s.title else 'Incident dans un logement privé' end as title,
  s.category, s.urgency, s.status, s.date,
  case when s.show_author then s.author else '' end                   as author,
  case when s.detail then s.description else '' end                   as description,
  case when s.detail then s.os_number else '' end                     as os_number,
  case when s.detail then s.assigned_contractor else '' end           as assigned_contractor,
  case when s.detail then s.source else 'app' end                     as source,
  case when s.detail then s.photos else '{}'::text[] end              as photos,
  s.created_at, s.updated_at,
  s.detail                                                            as detail,
  case when s.detail then s.extra_locations else '[]'::jsonb end      as extra_locations
from (
  select t.*,
    (public.my_role() in ('cs_admin','syndic','contractor')
       or t.target_type <> 'LOT'
       or t.lot_number = public.my_lot())                             as detail,
    (public.my_role() in ('cs_admin','syndic')
       or t.author_id = auth.uid())                                   as show_author
  from public.tickets t
  where t.deleted_at is null
    and case public.my_role()
          when 'cs_admin'   then true
          when 'syndic'     then true
          when 'contractor' then t.category = public.my_category()
          when 'resident'   then true
          else false
        end
) s;
revoke all on public.tickets_feed from public, anon;
grant select on public.tickets_feed to authenticated;


-- ---------- Modifier un signalement (patch 2026-12-11_modifier_signalement.sql) ----------
-- 1) L'historique note aussi un changement des lieux en plus.
create or replace function public.tickets_log() returns trigger
language plpgsql security definer set search_path = '' as $$
declare an text := coalesce((select name from public.profiles where id = auth.uid()), 'Système');
begin
  if tg_op = 'INSERT' then
    insert into public.ticket_log(ticket_num, ticket_title, actor_id, actor_name, action, detail)
    values (new.num, new.title, auth.uid(), an, 'created', new.status);
  elsif tg_op = 'UPDATE' then
    if new.deleted_at is distinct from old.deleted_at then
      insert into public.ticket_log(ticket_num, ticket_title, actor_id, actor_name, action)
      values (new.num, new.title, auth.uid(), an, case when new.deleted_at is null then 'restored' else 'deleted' end);
    end if;
    if new.status is distinct from old.status then
      insert into public.ticket_log(ticket_num, ticket_title, actor_id, actor_name, action, detail)
      values (new.num, new.title, auth.uid(), an, 'status', old.status || ' > ' || new.status);
    end if;
    if new.os_number is distinct from old.os_number or new.assigned_contractor is distinct from old.assigned_contractor then
      insert into public.ticket_log(ticket_num, ticket_title, actor_id, actor_name, action, detail)
      values (new.num, new.title, auth.uid(), an, 'os',
              coalesce(nullif(new.os_number, ''), '-') || ' / ' || coalesce(nullif(new.assigned_contractor, ''), '-'));
    end if;
    if (new.title, new.description, new.category, new.urgency, new.location, new.extra_locations)
       is distinct from (old.title, old.description, old.category, old.urgency, old.location, old.extra_locations) then
      insert into public.ticket_log(ticket_num, ticket_title, actor_id, actor_name, action)
      values (new.num, new.title, auth.uid(), an, 'edited');
    end if;
  else  -- suppression définitive : on garde la trace, mais plus le titre (donnée personnelle potentielle)
    insert into public.ticket_log(ticket_num, actor_id, actor_name, action)
    values (old.num, auth.uid(), an, 'purged');
    update public.ticket_log set ticket_title = null where ticket_num = old.num and ticket_title is not null;
  end if;
  return null;
end $$;

-- 2) Fonction de modification (vérifie qui a le droit, puis met à jour).
create or replace function public.edit_ticket(p_num int, p_title text, p_description text,
  p_category text, p_urgency text, p_extra jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare t public.tickets;
begin
  select * into t from public.tickets where num = p_num and deleted_at is null;
  if not found then raise exception 'Signalement introuvable.'; end if;
  if not (public.my_role() in ('cs_admin','syndic')
          or (t.author_id = auth.uid() and t.status = 'reported'
              and public.my_role() in ('resident','cs_admin','syndic'))) then
    raise exception 'Vous ne pouvez pas modifier ce signalement.';
  end if;
  update public.tickets set
    title           = btrim(coalesce(p_title, '')),
    description     = btrim(coalesce(p_description, '')),
    category        = p_category,
    urgency         = p_urgency,
    extra_locations = coalesce(p_extra, '[]'::jsonb)
  where num = p_num;
end $$;
revoke execute on function public.edit_ticket(int, text, text, text, text, jsonb) from public, anon;
grant execute on function public.edit_ticket(int, text, text, text, text, jsonb) to authenticated;

-- 3) Le fil indique à chacun quels signalements sont les siens (sans montrer l'auteur aux autres).
create or replace view public.tickets_feed as
select s.num, s.floor,
  case when s.detail then s.x end                                     as x,
  case when s.detail then s.y end                                     as y,
  s.target_type,
  case when s.detail then s.target_id else '' end                     as target_id,
  case when s.detail then s.lot_number end                            as lot_number,
  case when s.detail then s.room else 'NONE' end                      as room,
  case when s.detail then s.location else 'Logement privé' end        as location,
  case when s.detail then s.title else 'Incident dans un logement privé' end as title,
  s.category, s.urgency, s.status, s.date,
  case when s.show_author then s.author else '' end                   as author,
  case when s.detail then s.description else '' end                   as description,
  case when s.detail then s.os_number else '' end                     as os_number,
  case when s.detail then s.assigned_contractor else '' end           as assigned_contractor,
  case when s.detail then s.source else 'app' end                     as source,
  case when s.detail then s.photos else '{}'::text[] end              as photos,
  s.created_at, s.updated_at,
  s.detail                                                            as detail,
  case when s.detail then s.extra_locations else '[]'::jsonb end      as extra_locations,
  (s.author_id is not null and s.author_id = auth.uid())             as mine
from (
  select t.*,
    (public.my_role() in ('cs_admin','syndic','contractor')
       or t.target_type <> 'LOT'
       or t.lot_number = public.my_lot())                             as detail,
    (public.my_role() in ('cs_admin','syndic')
       or t.author_id = auth.uid())                                   as show_author
  from public.tickets t
  where t.deleted_at is null
    and case public.my_role()
          when 'cs_admin'   then true
          when 'syndic'     then true
          when 'contractor' then t.category = public.my_category()
          when 'resident'   then true
          else false
        end
) s;
revoke all on public.tickets_feed from public, anon;
grant select on public.tickets_feed to authenticated;


-- ---------- Supervision (patch 2026-12-12_supervision.sql) ----------
-- 1) Trace des envois de notifications (écrite par la fonction « notify », jamais par le navigateur).
create table if not exists public.push_log (
  id      bigint generated always as identity primary key,
  at      timestamptz not null default now(),
  event   text not null check (event in ('new','urgent','status','access','test')),
  sent    int  not null default 0 check (sent   >= 0),
  failed  int  not null default 0 check (failed >= 0),
  gone    int  not null default 0 check (gone   >= 0)
);
create index if not exists push_log_at_idx on public.push_log (at desc);
alter table public.push_log enable row level security;
revoke all on public.push_log from public, anon, authenticated;

create or replace function public.push_log_add(p_event text, p_sent int, p_failed int, p_gone int)
returns void language plpgsql security definer set search_path = '' as $$
begin
  insert into public.push_log(event, sent, failed, gone)
  values (p_event, greatest(coalesce(p_sent, 0), 0), greatest(coalesce(p_failed, 0), 0), greatest(coalesce(p_gone, 0), 0));
  delete from public.push_log where at < now() - interval '30 days';
end $$;
revoke execute on function public.push_log_add(text,int,int,int) from public, anon, authenticated;
grant execute on function public.push_log_add(text,int,int,int) to service_role;

-- 2) Résumé des notifications pour l'administrateur.
create or replace function public.admin_push_summary() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'Réservé à l''administrateur.'; end if;
  delete from public.push_log where at < now() - interval '30 days';
  return jsonb_build_object(
    'subs',    (select count(*) from public.push_subscriptions),
    'by_role', (select coalesce(jsonb_object_agg(r, n), '{}'::jsonb) from (
                  select case when p.is_admin then 'admin' else p.role end as r, count(*) as n
                  from public.push_subscriptions s join public.profiles p on p.id = s.user_id
                  group by 1) x),
    'sent7',   (select coalesce(sum(sent), 0)   from public.push_log where at > now() - interval '7 days'),
    'failed7', (select coalesce(sum(failed), 0) from public.push_log where at > now() - interval '7 days'),
    'gone7',   (select coalesce(sum(gone), 0)   from public.push_log where at > now() - interval '7 days'),
    'recent',  (select coalesce(jsonb_agg(jsonb_build_object('at', at, 'event', event, 'sent', sent, 'failed', failed, 'gone', gone) order by at desc), '[]'::jsonb)
                from (select * from public.push_log order by at desc limit 15) l));
end $$;
revoke execute on function public.admin_push_summary() from public, anon;
grant execute on function public.admin_push_summary() to authenticated;

-- 3) Le journal des actions est conservé 12 mois (purge lancée à l'ouverture de la page Supervision).
create or replace function public.admin_purge_old_log() returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  if not public.is_admin() then raise exception 'Réservé à l''administrateur.'; end if;
  delete from public.ticket_log where at < now() - interval '12 months';
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.admin_purge_old_log() from public, anon;
grant execute on function public.admin_purge_old_log() to authenticated;


-- ---------- Voir comme un résident (patch 2026-12-12_apercu_resident.sql) ----------
-- 1) État de l'aperçu (inaccessible depuis le navigateur, sauf par les fonctions ci-dessous).
create table if not exists public.admin_view_as (
  user_id uuid primary key references auth.users(id) on delete cascade,
  until   timestamptz not null
);
alter table public.admin_view_as enable row level security;
revoke all on public.admin_view_as from public, anon, authenticated;

-- 2) Le rôle lu par les règles d'accès devient « resident » pour les lectures pendant l'aperçu.
create or replace function public.my_role() returns text
language sql stable security definer set search_path = '' as
$$ select case
     when p.is_admin and p.role = 'cs_admin'
      and coalesce(current_setting('request.method', true), '') = 'GET'
      and exists (select 1 from public.admin_view_as v where v.user_id = p.id and v.until > now())
     then 'resident' else p.role end
   from public.profiles p where p.id = auth.uid() $$;

-- 3) Activer / arrêter l'aperçu, et connaître son état.
create or replace function public.set_view_as(p_on boolean) returns timestamptz
language plpgsql security definer set search_path = '' as $$
declare u timestamptz;
begin
  if not public.is_admin() then raise exception 'Réservé à l''administrateur.'; end if;
  if p_on then
    insert into public.admin_view_as(user_id, until) values (auth.uid(), now() + interval '2 hours')
    on conflict (user_id) do update set until = excluded.until
    returning until into u;
    return u;
  end if;
  delete from public.admin_view_as where user_id = auth.uid();
  return null;
end $$;
create or replace function public.view_as_state() returns timestamptz
language sql stable security definer set search_path = '' as
$$ select until from public.admin_view_as where user_id = auth.uid() and until > now() and public.is_admin() $$;
revoke execute on function public.set_view_as(boolean), public.view_as_state() from public, anon;
grant execute on function public.set_view_as(boolean), public.view_as_state() to authenticated;

