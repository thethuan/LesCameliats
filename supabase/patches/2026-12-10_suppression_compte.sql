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
