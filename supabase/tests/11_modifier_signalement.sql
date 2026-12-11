-- Test : modifier un signalement (11/12/2026). Base neuve : 00, 00b, schema.sql (sans la ligne pg_net), puis ce fichier.
-- Les ERROR affichées sont des refus attendus.
\set ON_ERROR_STOP 0
insert into auth.users values ('00000000-0000-0000-0000-000000000001','a@x.fr'),('00000000-0000-0000-0000-000000000002','r@x.fr'),('00000000-0000-0000-0000-000000000003','l@x.fr');
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false); select request_access('Thuan','x','B',1,5,'') a;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false); select request_access('Karim','x','C',2,22,'') a;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false); select request_access('Lea','x','B',1,6,'') a;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
update profiles set role='resident' where id<>'00000000-0000-0000-0000-000000000001';
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
insert into tickets(floor,x,y,target_type,location,title,category,urgency) values (-1,40,50,'COMMON','Parking · 1er sous-sol','Panne lumiere','electricity','low');
\echo == 1 Karim voit que c est le sien, Lea non
select title, mine as karim_attendu_t from tickets_feed;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
select title, mine as lea_attendu_f from tickets_feed;
\echo == 2 Lea ne peut pas modifier le signalement de Karim (refus)
select edit_ticket(1,'Pirate','','door','low','[]');
\echo == 3 Karim corrige le sien et ajoute le -2 (accepte)
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
select edit_ticket(1,'Panne lumiere parkings','Plus rien au -1 et -2','electricity','high','[{"floor":-2,"x":40,"y":50,"target_type":"COMMON","target_id":"","location":"Parking · 2e sous-sol"}]');
select title, urgency, jsonb_array_length(extra_locations) as attendu_1 from tickets_feed;
\echo == 4 donnees invalides refusees (type inconnu, titre vide)
select edit_ticket(1,'x','','inconnu','low','[]');
select edit_ticket(1,'  ','','door','low','[]');
\echo == 5 pris en charge par le CS : Karim ne peut plus modifier, le CS si
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
update tickets set status='in_progress' where num=1;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
select edit_ticket(1,'Trop tard','','electricity','low','[]');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
select edit_ticket(1,'Panne eclairage parkings -1 et -2','Plus rien au -1 et -2','electricity','high','[{"floor":-2,"x":40,"y":50,"target_type":"COMMON","target_id":"","location":"Parking · 2e sous-sol"}]');
select title as titre_cs from tickets_feed;
\echo == 6 historique : deux lignes Modifie
select count(*) as modifie_attendu_2 from ticket_log where action='edited';
