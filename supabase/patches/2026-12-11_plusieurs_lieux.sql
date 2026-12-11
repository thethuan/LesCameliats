-- =====================================================================
-- Patch du 11/12/2026 : un signalement peut concerner plusieurs lieux
-- (ex. une panne électrique au 1er et au 2e sous-sol).
-- À coller UNE SEULE FOIS dans Supabase > SQL Editor > New query > Run.
-- Sans danger si relancé. Ne supprime rien.
--
-- Le lieu principal reste dans les colonnes habituelles. Les lieux en plus
-- sont dans extra_locations (8 au maximum) : parties communes, parkings ou
-- caves seulement, jamais un logement privé.
-- =====================================================================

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

-- Contrôle : doit afficher « prêt ».
select case when exists (select 1 from information_schema.columns
  where table_schema = 'public' and table_name = 'tickets' and column_name = 'extra_locations') then 'prêt' end as plusieurs_lieux;
