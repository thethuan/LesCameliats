-- Test : page Supervision (12/12/2026). Base neuve : 00, 00b, schema.sql (sans la ligne pg_net), puis ce fichier.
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
reset role;
insert into push_subscriptions(user_id,endpoint,p256dh,auth) values
 ('00000000-0000-0000-0000-000000000001','https://p/1',repeat('k',87),repeat('a',22)),('00000000-0000-0000-0000-000000000002','https://p/2',repeat('k',87),repeat('a',22)),('00000000-0000-0000-0000-000000000002','https://p/3',repeat('k',87),repeat('a',22));
\echo == 1 la fonction notify note un envoi (service_role)
set role service_role;
select push_log_add('new',3,1,0); select push_log_add('status',2,0,1);
reset role;
insert into push_log(at,event,sent) values (now()-interval '40 days','new',5);
insert into ticket_log(at,ticket_num,action) values (now()-interval '13 months',99,'created'),(now()-interval '2 months',98,'created');
set role authenticated;
\echo == 2 un voisin ou un membre du CS non administrateur : refuse (2 ERROR), et pas de lecture directe (1 ERROR)
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false); select admin_push_summary();
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false); select admin_push_summary();
select count(*) from push_log;
\echo == 3 le navigateur ne peut pas ecrire dans la trace (ERROR)
select push_log_add('new',1,0,0);
\echo == 4 administrateur : resume (subs 3, admin 1, cs_admin 2, envoyes 5, echecs 1, retires 1, 2 lignes recentes)
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
select s->'subs' subs, s->'by_role' roles, s->'sent7' sent, s->'failed7' failed, s->'gone7' gone, jsonb_array_length(s->'recent') recents from admin_push_summary() s;
\echo == 5 purge du journal : 1 ligne de plus de 12 mois effacee, celle de 2 mois gardee
select admin_purge_old_log() as efface_attendu_1;
select count(*) filter (where ticket_num=98) garde_1, count(*) filter (where ticket_num=99) efface_0 from ticket_log;
