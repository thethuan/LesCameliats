-- =====================================================================
-- Patch du 06/12/2026 : recensement des besoins du local vélos / poussettes.
-- À coller UNE SEULE FOIS dans Supabase > SQL Editor > New query > Run
-- (après les patchs précédents ; sans danger si répété).
--
-- Chaque compte (résident ou Conseil syndical) déclare pour son foyer :
-- vélos adultes, vélos enfants, trottinettes, besoin d'une place poussette, et une remarque libre.
-- Une seule réponse par compte, modifiable à tout moment.
--
-- Qui voit quoi (imposé par la base) :
--   * chacun lit et modifie seulement SA réponse ;
--   * résidents, Conseil syndical et syndic voient les TOTAUX par local (cage A / cages B-C),
--     jamais le détail d'un autre foyer ;
--   * le Conseil syndical voit le détail par foyer (nom, logement), pour préparer l'aménagement.
-- La table n'a aucune règle d'accès directe : tout passe par les fonctions ci-dessous.
-- =====================================================================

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

-- 1. Ma réponse (null si je n'ai pas encore répondu)
create or replace function public.my_bike_census()
returns table (adult_bikes int, kid_bikes int, scooters int, stroller boolean, other text, updated_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select c.adult_bikes, c.kid_bikes, c.scooters, c.stroller, c.other, c.updated_at
  from public.bike_census c
  where c.user_id = auth.uid() and public.my_role() in ('resident','cs_admin')
$$;

-- 2. Enregistrer ou modifier ma réponse
create or replace function public.set_bike_census(p_adult int, p_kid int, p_scooter int, p_stroller boolean, p_other text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or coalesce(public.my_role(), '') not in ('resident','cs_admin') then
    raise exception 'Seuls les résidents peuvent répondre au recensement.';
  end if;
  insert into public.bike_census as c (user_id, adult_bikes, kid_bikes, scooters, stroller, other, updated_at)
  values (auth.uid(), coalesce(p_adult,0), coalesce(p_kid,0), coalesce(p_scooter,0), coalesce(p_stroller,false),
          left(btrim(coalesce(p_other,'')), 300), now())
  on conflict (user_id) do update set
    adult_bikes = excluded.adult_bikes, kid_bikes = excluded.kid_bikes, scooters = excluded.scooters,
    stroller = excluded.stroller, other = excluded.other, updated_at = now();
end $$;

-- 3. Retirer ma réponse
create or replace function public.delete_my_bike_census()
returns void language sql security definer set search_path = '' as $$
  delete from public.bike_census where user_id = auth.uid()
$$;

-- 4. Totaux par local : 'A' (local du hall A) ou 'BC' (local du hall B-C), d'après la cage du profil.
create or replace function public.bike_census_totals()
returns table (local text, households bigint, adult_bikes bigint, kid_bikes bigint, scooters bigint, strollers bigint)
language sql stable security definer set search_path = '' as $$
  select case when p.cage = 'A' then 'A' when p.cage in ('B','C') then 'BC' else '?' end as local,
         count(*), coalesce(sum(c.adult_bikes),0), coalesce(sum(c.kid_bikes),0), coalesce(sum(c.scooters),0),
         count(*) filter (where c.stroller)
  from public.bike_census c join public.profiles p on p.id = c.user_id
  where public.my_role() in ('resident','cs_admin','syndic')
  group by 1 order by 1
$$;

-- 5. Détail par foyer : Conseil syndical uniquement
create or replace function public.bike_census_list()
returns table (name text, cage text, floor int, lot int, adult_bikes int, kid_bikes int, scooters int, stroller boolean, other text, updated_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select p.name, p.cage, p.floor, p.lot, c.adult_bikes, c.kid_bikes, c.scooters, c.stroller, c.other, c.updated_at
  from public.bike_census c join public.profiles p on p.id = c.user_id
  where public.my_role() = 'cs_admin'
  order by p.cage nulls last, p.floor nulls last, p.lot nulls last, p.name
$$;

revoke execute on function public.my_bike_census(), public.set_bike_census(int,int,int,boolean,text),
  public.delete_my_bike_census(), public.bike_census_totals(), public.bike_census_list() from public, anon;
grant execute on function public.my_bike_census(), public.set_bike_census(int,int,int,boolean,text),
  public.delete_my_bike_census(), public.bike_census_totals(), public.bike_census_list() to authenticated;
