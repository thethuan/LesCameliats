-- Test de la suppression de compte (10/12/2026). Base neuve : 00, 00b, schema.sql, puis ce fichier.
-- Les ERROR affichées sont des refus attendus.
\set ON_ERROR_STOP 0
insert into auth.users values
 ('00000000-0000-0000-0000-000000000001','admin@x.fr'),('00000000-0000-0000-0000-000000000002','karim@x.fr'),
 ('00000000-0000-0000-0000-000000000003','lea@x.fr'),('00000000-0000-0000-0000-000000000004','cs2@x.fr');
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false); select request_access('Thuan','x','B',1,5,'');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false); select request_access('Karim','x','C',2,22,'');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false); select request_access('Lea','x','A',3,1,'');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000004',false); select request_access('Conseil2','x','A',0,2,'');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
update profiles set role='resident' where id in ('00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000003');
update profiles set role='cs_admin' where id='00000000-0000-0000-0000-000000000004';
-- L'administrateur importe un message WhatsApp d'un autre voisin (auteur d'origine conservé)
insert into tickets(floor,x,y,target_type,location,title,category,urgency,source,author,import_key)
 values (0,10,10,'COMMON','Hall','Import WhatsApp','door','low','whatsapp','Mme Martin','K1');

\echo == 1 Karim declare un signalement avec photos et repond au recensement
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
insert into tickets(floor,x,y,target_type,location,title,category,urgency)
 values (-1,30,40,'COMMON','Parking','Fuite parking','plumbing','medium');
select add_ticket_photos(num, array[num||'/aaaaaa11.jpg']) from tickets where title='Fuite parking';
select set_bike_census(1,0,0,0,false,'any','');
select author as attendu_karim from tickets_feed where title='Fuite parking';

\echo == 2 la fonction interne n est pas appelable depuis le navigateur (ERROR attendue)
select erase_account('00000000-0000-0000-0000-000000000003');

\echo == 3 Karim supprime son compte
select delete_my_account();
reset role;
select count(*) as profil_attendu_0 from public.profiles where id='00000000-0000-0000-0000-000000000002';
select count(*) as connexion_attendu_0 from auth.users where id='00000000-0000-0000-0000-000000000002';
select count(*) as velos_attendu_0 from public.bike_census where user_id='00000000-0000-0000-0000-000000000002';
select author as attendu_ancien_resident, author_id as attendu_vide, array_length(photos,1) as photos_attendu_1
  from public.tickets where title='Fuite parking';
select count(*) as nom_dans_journal_attendu_0 from public.ticket_log where actor_name='Karim';
select author as import_attendu_mme_martin from public.tickets where title='Import WhatsApp';
set role authenticated;

\echo == 4 le conseil (non administrateur) retire Lea depuis l administration
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000004',false);
select remove_member('00000000-0000-0000-0000-000000000003');
reset role;
select count(*) as lea_connexion_attendu_0 from auth.users where id='00000000-0000-0000-0000-000000000003';
set role authenticated;

\echo == 5 refus : retirer l administrateur, se retirer soi-meme, l administrateur se supprime (3 ERROR attendues)
select remove_member('00000000-0000-0000-0000-000000000001');
select remove_member('00000000-0000-0000-0000-000000000004');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
select delete_my_account();
reset role;
select count(*) as admin_toujours_la_attendu_1 from public.profiles where id='00000000-0000-0000-0000-000000000001';
