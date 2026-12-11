-- Test : voir comme un résident (12/12/2026). Base neuve : 00, 00b, schema.sql (sans la ligne pg_net), puis ce fichier.
-- Les ERROR affichées sont des refus attendus.
\set ON_ERROR_STOP 0
insert into auth.users values ('00000000-0000-0000-0000-000000000001','a@x.fr'),('00000000-0000-0000-0000-000000000002','c@x.fr'),('00000000-0000-0000-0000-000000000003','r@x.fr');
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false); select request_access('Thuan','x','B',1,5,'') a;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false); select request_access('Claire','x','A',1,2,'') a;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false); select request_access('Karim','x','C',2,22,'') a;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
update profiles set role='cs_admin' where id='00000000-0000-0000-0000-000000000002';
update profiles set role='resident' where id='00000000-0000-0000-0000-000000000003';
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
insert into tickets(floor,x,y,target_type,target_id,lot_number,location,title,category,urgency) values (2,30,40,'LOT','22',22,'Appartement C22','Fuite chez Karim','plumbing','medium');
insert into tickets(floor,x,y,target_type,location,title,category,urgency) values (-1,1,1,'COMMON','Parking','Panne parking','electricity','low');
select set_config('request.method','GET',false);
\echo == 1 administrateur sans apercu : voit tout, avec les auteurs, et la liste des comptes
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
select title, author from tickets_feed order by num;
select count(*) as comptes_attendu_3 from profiles;
\echo == 2 un membre du CS non administrateur ne peut pas activer l apercu (ERROR)
select set_config('request.method','POST',false);
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false); select set_view_as(true);
\echo == 3 l administrateur active l apercu
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
select set_view_as(true) > now() as actif;
select set_config('request.method','GET',false);
\echo == 4 lectures (GET) comme un resident : logement prive masque, auteurs caches, un seul compte visible
select title, author from tickets_feed order by num;
select count(*) as comptes_attendu_1 from profiles;
select view_as_state() is not null as etat_actif;
\echo == 5 ecriture (POST) : garde ses vrais droits (pas de faille, l application les bloque)
select set_config('request.method','POST',false);
select my_role() as role_reel_attendu_cs_admin;
\echo == 6 arret de l apercu : retour a la vue complete
select set_view_as(false);
select set_config('request.method','GET',false);
select count(*) as comptes_attendu_3 from profiles;
\echo == 7 apercu expire : sans effet
reset role; insert into admin_view_as values ('00000000-0000-0000-0000-000000000001', now()-interval '1 minute'); set role authenticated;
select my_role() as attendu_cs_admin;
