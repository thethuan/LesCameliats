-- Patch 2026-12-11 : modifier un signalement déjà envoyé.
-- • L'auteur peut corriger le sien tant qu'il est « Signalé » (pas encore pris en charge).
-- • Le Conseil syndical et le syndic peuvent corriger tous les signalements.
-- • Champs modifiables : titre, description, type, urgence, lieux en plus.
-- • Chaque modification est notée dans l'historique (« Modifié »).
-- À exécuter une fois dans Supabase > SQL Editor. Résultat attendu : « prêt ».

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

select 'prêt' as modifier_signalement;
