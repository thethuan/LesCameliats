-- Patch 2026-12-12 : page « Supervision » (administrateur seul).
-- • Suivi des notifications : pour chaque envoi, on garde seulement la date, le type d'événement
--   et trois nombres (envoyés, échecs, appareils retirés). Pas de contenu, pas de nom. Effacé après 30 jours.
-- • Résumé des notifications pour l'administrateur (abonnés comptés par rôle, sans nom).
-- • Journal des actions : conservé 12 mois, puis effacé.
-- À exécuter une fois dans Supabase > SQL Editor. Résultat attendu : « prêt ».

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

select 'prêt' as supervision;
