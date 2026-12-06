-- Test du recensement du local vélos (06/12/2026). Base neuve : 00, 00b, schema.sql, puis ce fichier.
-- Les ERROR affichées sont des refus attendus.
\set ON_ERROR_STOP 0
insert into auth.users values
 ('00000000-0000-0000-0000-000000000001','admin@x.fr'),('00000000-0000-0000-0000-000000000002','resb@x.fr'),
 ('00000000-0000-0000-0000-000000000003','resa@x.fr'),('00000000-0000-0000-0000-000000000004','syndic@x.fr'),
 ('00000000-0000-0000-0000-000000000005','attente@x.fr');
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false); select request_access('Thuan','x','B',1,5,'');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false); select request_access('Karim','x','C',2,22,'');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false); select request_access('Lea','x','A',3,1,'');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000004',false); select request_access('Syndic','x',null,null,null,'');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000005',false); select request_access('Attente','x','B',2,8,'');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
update profiles set role='resident' where id in ('00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000003');
update profiles set role='syndic' where id='00000000-0000-0000-0000-000000000004';

\echo == 1 la table est inaccessible directement (ERROR attendue)
select count(*) from bike_census;

\echo == 2 chacun enregistre sa reponse, puis la modifie
select set_bike_census(2,1,0,0,false,'any','VAE');                               -- conseil, cage B : 1 electrique
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
select set_bike_census(1,0,2,1,true,'any','');                                   -- resident, cage C
select set_bike_census(1,0,2,2,true,'ss2','Double poussette');                   -- modification : prefere le 2e sous-sol
select adult_bikes, e_bikes, kid_bikes, scooters, stroller, park_pref, other as attendu_1_0_2_2_t_ss2 from my_bike_census();
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
select set_bike_census(1,0,0,0,false,'any','');                                  -- resident, cage A

\echo == 3 valeurs hors limites refusees (ERROR attendue)
select set_bike_census(11,0,0,0,false,'any','');
select set_bike_census(-1,0,0,0,false,'any','');
\echo == 3b plus d electriques que de velos adultes, local inconnu (ERROR attendues)
select set_bike_census(1,2,0,0,false,'any','');
select set_bike_census(1,0,0,0,false,'cave','');

\echo == 4 compte en attente et syndic ne peuvent pas repondre (ERROR attendues)
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000005',false);
select set_bike_census(1,0,0,0,false,'any','');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000004',false);
select set_bike_census(1,0,0,0,false,'any','');

\echo == 5 totaux : A = 1 foyer 1 velo ; BC = 2 foyers, 1 adulte, 2 enfants, 2 trott., 1 poussette ; SS2 = 2 foyers, 2 velos dont 1 electrique
select * from bike_census_totals();
\echo == 5b le compte en attente ne voit aucun total (0 ligne)
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000005',false);
select count(*) as attente_attendu_0 from bike_census_totals();

\echo == 6 detail par foyer : resident et syndic 0 ligne, conseil 3 lignes
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000002',false);
select count(*) as resident_attendu_0 from bike_census_list();
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000004',false);
select count(*) as syndic_attendu_0 from bike_census_list();
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000001',false);
select name, cage, adult_bikes, e_bikes, kid_bikes, scooters, stroller, park_pref, other from bike_census_list();

\echo == 7 un resident retire sa reponse ; il ne peut pas lire celle d un autre
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000003',false);
select delete_my_bike_census();
select count(*) as reponse_retiree_attendu_0 from my_bike_census();
select households as bc_toujours_2 from bike_census_totals() where local='BC';
