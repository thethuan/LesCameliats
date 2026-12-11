-- Test : plusieurs lieux par signalement (11/12/2026). Base neuve : 00, 00b, schema.sql (sans la ligne pg_net), puis ce fichier.
-- Les ERROR affichées sont des refus attendus.
\set ON_ERROR_STOP 0
insert into auth.users values ('00000000-0000-0000-0000-000000000001','a@x.fr'),('00000000-0000-0000-0000-000000000002','r@x.fr'),('00000000-0000-0000-0000-000000000003','l@x.fr');
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false); select request_access('Thuan','x','B',1,5,'') a;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false); select request_access('Karim','x','C',2,22,'') a;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false); select request_access('Lea','x','B',1,6,'') a;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
update profiles set role='resident' where id<>'00000000-0000-0000-0000-000000000001';
\echo == 1 resident : panne aux deux sous-sols (accepte)
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
insert into tickets(floor,x,y,target_type,target_id,location,title,category,urgency,extra_locations)
values (-1,40,50,'COMMON','zone-B','Parking · 1er sous-sol','Panne éclairage parking','electricity','medium',
 '[{"floor":-2,"x":42.5,"y":51,"target_type":"COMMON","target_id":"zone-B","location":"Parking · 2e sous-sol"}]');
select num, floor, jsonb_array_length(extra_locations) as lieux_en_plus_attendu_1 from tickets_feed where title like 'Panne%';
\echo == 2 un logement comme lieu en plus : refuse
insert into tickets(floor,x,y,target_type,location,title,category,urgency,extra_locations)
values (0,1,1,'COMMON','Hall','Essai logement','damage','low','[{"floor":2,"x":1,"y":1,"target_type":"LOT","target_id":"22","location":"Appartement C22"}]');
\echo == 3 donnees invalides : refusees (etage 9, x texte, 9 lieux)
insert into tickets(floor,x,y,target_type,location,title,category,urgency,extra_locations) values (0,1,1,'COMMON','Hall','E1','damage','low','[{"floor":9,"x":1,"y":1,"target_type":"COMMON","location":"x"}]');
insert into tickets(floor,x,y,target_type,location,title,category,urgency,extra_locations) values (0,1,1,'COMMON','Hall','E2','damage','low','[{"floor":1,"x":"1","y":1,"target_type":"COMMON","location":"x"}]');
insert into tickets(floor,x,y,target_type,location,title,category,urgency,extra_locations) values (0,1,1,'COMMON','Hall','E3','damage','low',(select jsonb_agg(jsonb_build_object('floor',1,'x',1,'y',1,'target_type','COMMON','location','x')) from generate_series(1,9)));
\echo == 4 incident prive de Karim avec un lieu en plus : Lea ne voit pas les lieux
insert into tickets(floor,x,y,target_type,target_id,lot_number,location,title,category,urgency,extra_locations)
values (2,30,40,'LOT','22',22,'Appartement C22','Fuite','plumbing','medium','[{"floor":1,"x":30,"y":40,"target_type":"COMMON","target_id":"zone-C","location":"Palier C · 1er étage"}]');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
select title, extra_locations as lea_attendu_vide from tickets_feed where target_type='LOT';
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
select title, jsonb_array_length(extra_locations) as cs_attendu_1 from tickets_feed where target_type='LOT';
\echo == 5 signalement sans lieu en plus : liste vide par defaut
insert into tickets(floor,x,y,target_type,location,title,category,urgency) values (0,1,1,'COMMON','Hall A','Sans lieu en plus','door','low');
select extra_locations as attendu_vide from tickets_feed where title='Sans lieu en plus';
