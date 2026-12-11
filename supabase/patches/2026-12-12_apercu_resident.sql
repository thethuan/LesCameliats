-- Patch 2026-12-12 : « Voir comme un résident » (administrateur seul).
-- Pendant l'aperçu (2 heures au plus), les LECTURES de l'administrateur (requêtes GET) sont faites
-- avec les droits d'un résident de son propre logement : mêmes signalements, mêmes masquages.
-- Les écritures (POST, PATCH, DELETE) gardent ses vrais droits ; l'application les bloque pendant l'aperçu.
-- À exécuter une fois dans Supabase > SQL Editor. Résultat attendu : « prêt ».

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

select 'prêt' as apercu_resident;
