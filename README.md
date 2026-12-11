# Les Camélias – Suivi technique

Application de signalement et de suivi technique de la résidence Les Camélias.
Site statique (un fichier `index.html`) branché sur une base Supabase partagée.

## Contenu

| Fichier | Rôle |
|---|---|
| `index.html` | L'application (interface, plans cliquables, imports, export CSV). |
| `config.js` | Adresse du projet Supabase et clé publique. Aucun secret. |
| `vendor/supabase.js` | Bibliothèque cliente Supabase (supabase-js 2.119.0, empaquetée). |
| `supabase/schema.sql` | Tables, droits par profil et fonctions. À exécuter une seule fois. |
| `supabase/tests/` | Tests des règles d'accès sur un Postgres local. |

Les plans de l'immeuble ne sont pas dans ce dépôt : ils sont rangés dans un
espace de stockage privé de Supabase et ne sont servis qu'aux utilisateurs connectés.

## Mise en service (une seule fois)

1. **Base de données.** Dans Supabase, ouvrir *SQL Editor*, coller tout le contenu de
   `supabase/schema.sql`, cliquer sur *Run*.
2. **Adresse du site.** Dans *Authentication > URL Configuration*, mettre l'adresse du site
   (par exemple `https://<compte>.github.io/<depot>/`) dans *Site URL* et dans *Redirect URLs*.
3. **Envoi des e-mails.** Le service d'e-mail intégré de Supabase n'écrit qu'aux membres de
   l'équipe du projet. Pour que les voisins reçoivent leur lien, brancher un service d'envoi
   dans *Authentication > Emails > SMTP Settings* (par exemple Brevo, offre gratuite).
4. **Modèle d'e-mail (facultatif).** Dans *Authentication > Emails > Magic Link*, ajouter
   `Votre code : {{ .Token }}` pour que le code à saisir figure aussi dans le message.
5. **Réglages.** Renseigner `url`, `key` et `contact` dans `config.js`.
6. **Premier compte.** Le tout premier inscrit devient automatiquement membre du Conseil
   syndical. Se connecter soi-même aussitôt après l'étape 1.
7. **Plans.** Dans l'application : *Administration > Plans*, sélectionner les 9 images
   (noms commençant par `01` à `09`).
8. **Code d'invitation.** Il est tiré au hasard à l'installation. Le lire ou le changer dans
   *Administration*, puis le communiquer aux résidents.

## Droits appliqués par la base

| Profil | Voit | Peut |
|---|---|---|
| Conseil syndical | tout, y compris l'auteur de chaque signalement | tout, y compris valider les comptes et supprimer |
| Syndic | tout, y compris l'auteur | déclarer, importer, exporter, statut, ordre de service |
| Résident | tous les signalements, sans l'auteur (sauf les siens). Pour le logement d'un autre : catégorie, gravité, statut, date et étage seulement | déclarer (en privatif : son logement seulement) |
| Prestataire | les signalements de sa spécialité, sans l'auteur | changer le statut |
| En attente | rien (écran flouté) | rien |

Ces règles sont dans `schema.sql` (row level security). L'interface les reflète, mais c'est
la base qui les impose : un navigateur ne reçoit jamais un signalement masqué.

## Mise à jour des règles de visibilité (11/11/2026)

Sur une base déjà installée, ne pas relancer `schema.sql` : coller le contenu de
`supabase/patches/2026-11-11_visibilite.sql` dans *SQL Editor*, puis *Run* (une seule fois, sans danger si répété).
Le site lit désormais les signalements par la vue `tickets_feed`, qui masque l'auteur et le détail des logements des autres.

## Corbeille et journal (11/11/2026)

Deuxième patch, à lancer après le premier : `supabase/patches/2026-11-11_corbeille_journal.sql`
(*SQL Editor*, *Run*, une seule fois ; sans danger si répété).
« Supprimer » place l'incident dans une corbeille que seul le Conseil syndical voit
(bouton *Historique*) : il peut le restaurer ou le supprimer définitivement. Un journal
(`ticket_log`) garde les créations, changements de statut, ordres de service, suppressions,
restaurations et suppressions définitives. Le titre est effacé du journal à la suppression définitive.

## Tester les règles en local

```sh
psql -f supabase/tests/00_faux_supabase_local.sql      # crée la base ftest et un faux schéma auth
psql -d ftest -v ON_ERROR_STOP=1 -f supabase/schema.sql
psql -d ftest -f supabase/tests/01_regles_acces.sql    # règles d'origine (lecture des signalements : voir 02)
# (pour 02 et 03 : relancer d'abord les deux premières commandes, sur une base neuve)
psql -d ftest -f supabase/tests/02_visibilite.sql      # visibilité du 11/11/2026 ; les ERROR affichées sont les refus attendus
psql -d ftest -f supabase/tests/03_corbeille_journal.sql  # corbeille, restauration, journal
```

## Import sans doublons (12/11/2026)

Patch : `supabase/patches/2026-11-12_import_doublons.sql` (à lancer une fois dans le SQL Editor, déjà inclus dans `schema.sql`).

* Chaque message importé reçoit une empreinte (`import_key`, unique). Réimporter le même texte n'ajoute rien :
  les messages déjà importés sont repérés, y compris ceux partis à la corbeille.
* Les incidents qui ressemblent à un incident déjà ouvert (même endroit, même catégorie) sont décochés par défaut.
* Un message de suivi (« réparé », « le technicien passe demain ») met à jour l'incident précédent au lieu d'en créer un nouveau.
* L'empreinte n'est lisible que par le Conseil syndical et le syndic (fonction `known_imports`). Test : `supabase/tests/04_import_doublons.sql`.

## Déplacer un incident (13/11/2026)

Dans la fiche d'un incident, le Conseil syndical et le syndic ont un bouton **Déplacer** : choisir l'étage, cliquer sur le plan,
vérifier le logement / parking / cave détecté, puis valider. Le lieu est mis à jour et le changement figure dans l'Historique (« Modifié »).
Aucun patch SQL : les droits de modification existaient déjà.

## Rôle administrateur (13/11/2026)

Patch : `supabase/patches/2026-11-13_administrateur.sql` (inclus dans `schema.sql`). Test : `supabase/tests/05_administrateur.sql`.

L'administrateur est un membre du Conseil syndical marqué `is_admin`. Lui seul peut importer (WhatsApp, JSON IA),
changer les plans, voir la corbeille et le journal, restaurer et supprimer définitivement. Ces règles sont imposées par la base.
Le Conseil syndical met un incident à la corbeille par la fonction `trash_ticket`, mais ne le voit plus ensuite.
Le compte administrateur ne peut être modifié ni retiré que par un administrateur, et il en reste toujours au moins un.
Le premier membre du Conseil syndical inscrit devient administrateur ; pour en nommer un autre, passer par le SQL Editor :
`update public.profiles set is_admin = true where email = '...';`

## Tutoriel de première connexion (13/11/2026)

À la première connexion (ou dès qu'un compte en attente est validé), un tutoriel court s'ouvre, adapté au profil :
résident (4 écrans), prestataire (3), syndic (4), Conseil syndical (5), administrateur (6).
Il ne s'affiche qu'une fois par navigateur (mémorisé dans `localStorage`, aucune donnée envoyée) et se rouvre par le lien **Aide** en bas à droite.
Pour le montrer de nouveau à tout le monde après une refonte, augmenter `TUTO_V` dans `index.html`.

## Parcours sur téléphone (13/11/2026)

* **Signaler sans plan** : le bouton « Signaler un problème » ouvre deux étapes, le lieu (logement, ascenseur, hall, palier, parking, cave, local technique, extérieur) puis le problème (type, une phrase, case « C'est urgent »). L'application prévient si un incident ouvert existe déjà au même endroit, puis affiche une confirmation.
* **Liste d'abord** : sous 760 px de large, l'accueil montre la liste ; le plan est dans l'onglet « Plan de l'immeuble », affiché sur toute la hauteur et centré sur la cage de l'utilisateur.
* Un résident qui touche le plan passe par le même formulaire court. Le Conseil syndical et le syndic gardent le formulaire détaillé en touchant le plan.
* Boutons et filtres à 44 px minimum sur téléphone, bandeau d'information repliable, liens Aide et Données personnelles en bas de page.
* Non fait : l'e-mail de suivi au résident (demande un envoi côté serveur).

## Photos jointes aux signalements (14/11/2026)

Patch : `supabase/patches/2026-11-14_photos.sql` (inclus dans `schema.sql`). Test : `supabase/tests/06_photos.sql`.

* Six photos au maximum par signalement, rangées dans un espace de stockage privé (`photos`), un dossier par numéro.
* La visibilité suit celle du signalement : la photo d'un logement privé n'est servie qu'à ce logement, au Conseil syndical et au syndic. Les liens sont signés et valables une heure.
* Le navigateur n'écrit jamais la colonne `tickets.photos` : il envoie le fichier puis appelle `add_ticket_photos`, qui vérifie le droit et le nom du fichier. `remove_ticket_photo` retire une photo (auteur ou Conseil syndical).
* Avant l'envoi, la photo est redessinée sur une toile (1600 px au maximum, WebP) : cela réduit le poids et supprime les données cachées de l'appareil, dont la position GPS.
* La suppression définitive d'un signalement efface aussi ses fichiers.
* Un résident peut de nouveau lire **ses** lignes dans la table `tickets` (colonnes autorisées uniquement) : l'application a besoin du numéro du signalement qu'elle vient de créer pour y rattacher les photos.

## Inscription sans code d'invitation (14/11/2026)

Patch : `supabase/patches/2026-11-14_sans_code_invitation.sql` (inclus dans `schema.sql`).
Toute personne connectée (e-mail vérifié ou Google) peut déposer une demande d'accès ; elle reste « en attente », sans rien voir,
jusqu'à validation par le Conseil syndical. Garde-fou : 40 demandes en attente au maximum. La table `settings` reste en place mais ne sert plus.

## Guides illustrés dans l'application (17/11/2026)

Le lien **Aide** ouvre un menu : revoir le tutoriel, guide résident (tous les comptes validés), guide du Conseil syndical
(Conseil syndical et syndic). Les guides sont des fichiers HTML rangés dans l'espace privé `plans` (`guides/residents.html`,
`guides/conseil.html`) : ils montrent les plans de l'immeuble, donc ils ne sont jamais publiés sur le site public.
L'administrateur les dépose dans *Administration > Guides illustrés* ; ils s'affichent dans un cadre isolé (iframe `sandbox`, sans script).

## Notifications sur téléphone (21/11/2026)

* Patch : `supabase/patches/2026-11-21_notifications.sql` (inclus dans `schema.sql`). Test : `supabase/tests/07_notifications.sql`
  (lancer d'abord `00b_faux_pg_net.sql`, qui simule `pg_net` et `service_role`, puis `schema.sql` sans la ligne `create extension … pg_net`).
* Fonction Supabase : `supabase/functions/notify/index.ts`, à déployer sous le nom **notify** (Edge Functions > Deploy a new function > Via Editor).
  Aucun secret à saisir : elle crée elle-même ses clés VAPID dans `push_config`, table inaccessible depuis le navigateur.
  Chiffrement des messages selon la RFC 8291 (aes128gcm), vérifié avec le vecteur de test officiel de la RFC.
* Qui : Conseil syndical et syndic, sur chaque appareil où ils activent les notifications (bouton cloche). Chacun choisit :
  nouveau signalement, signalement urgent, demande d'accès (Conseil syndical seulement), changement de statut.
  Jamais pour ses propres actions ; jamais pour les imports WhatsApp/JSON.
* Comment : un déclencheur appelle la fonction via `pg_net` avec un secret partagé ; une erreur d'envoi ne bloque jamais l'enregistrement.
  Un appareil désinscrit (réponse 404/410 du service de notification) est oublié automatiquement.
* Le site est installable (manifeste, icônes, `sw.js`). Sur iPhone, les notifications exigent d'ajouter le site à l'écran d'accueil (iOS 16.4+).
  `sw.js` ne met rien en cache : il sert uniquement à afficher les notifications et à ouvrir le bon signalement (`#t12`, `#admin`).

## Plan sur téléphone (21/11/2026)

* L'onglet « Plan de l'immeuble » ouvre le plan en plein écran : barre du haut (retour à la liste, étage, légende « ? »), étages en bas sous le pouce, boutons + / −.
* **Portrait** : le plan est tourné d'un quart de tour (`transform` sur `#planWrap`, dans le cadre `#planRot`) et occupe toute la largeur ; « − » montre l'étage entier.
  **Paysage** : plan dans son sens normal, étage entier. Les grandes marges blanches des images sont retirées (`PLAN_BAND`, mesuré sur chaque plan).
* Les pastilles restent droites (contre-rotation autour de leur pointe) ; `planPoint()` convertit le point touché dans les deux sens, pour signaler et pour déplacer.
* Toucher une pastille ouvre une petite carte en bas (état, titre, « Voir la fiche ») au lieu de recouvrir le plan.
* Le mode « téléphone » s'applique sous 760 px de large, et aussi aux téléphones tenus en paysage (hauteur ≤ 500 px, écran tactile).

## Recensement du local vélos (06/12/2026)

* Patch : `supabase/patches/2026-12-06_recensement_velos.sql` (inclus dans `schema.sql`). Test : `supabase/tests/08_recensement_velos.sql`
  (base neuve : `00`, `00b`, `schema.sql` sans la ligne `create extension … pg_net`, puis ce fichier ; les ERROR affichées sont les refus attendus).
* Bouton **Local vélos** (et lien direct `#velos`, à partager aux voisins) : chaque résident ou membre du Conseil syndical indique pour son foyer
  le nombre de vélos adultes (dont électriques), le local préféré pour ses autres vélos adultes (local de son hall, 2e sous-sol, peu importe),
  les vélos enfants, les trottinettes, s'il a besoin d'une place poussette, et une remarque libre (300 caractères).
  Les vélos électriques vont au local du 2e sous-sol, au sol (pas de recharge dans le local).
  Une réponse par compte, modifiable ou retirable à tout moment. Un bandeau invite à répondre tant que ce n'est pas fait.
* Visibilité imposée par la base (table `bike_census` sans accès direct, tout passe par des fonctions) :
  chacun ne lit que sa réponse ; résidents, Conseil syndical et syndic voient les **totaux par local** (hall A pour la cage A, hall B-C pour les cages B et C ; 2e sous-sol pour tous les vélos électriques
  et les vélos des foyers qui l'ont choisi) ;
  seul le Conseil syndical voit le **détail par foyer** (nom, logement) et peut l'exporter en CSV. Le syndic et les prestataires ne répondent pas.
* Les places prévues (hall B-C ; 2e sous-sol : 24 places dont 10 au sol) sont dans la constante `BIKE_CAP` de `index.html`, à ajuster si l'aménagement change.
* Le patch peut être relancé sans danger, même si une version précédente (sans vélos électriques) a déjà été passée : il ajoute les colonnes manquantes.

## Page d'accueil (07/12/2026)

* Résidents, Conseil syndical et syndic arrivent sur une **page d'accueil** : « Bonjour … », bloc **À faire**
  (recensement du local vélos tant que le foyer n'a pas répondu), grande tuile **Signaler un problème**,
  tuiles **Suivi des signalements** (nombre de signalés et en cours ; ouvre la liste et le plan) et **Local vélos**,
  puis **Mon dernier signalement** avec son statut.
* Retour à l'accueil : bouton « Accueil » dans le menu, et « ‹ Accueil » en haut de la liste sur téléphone.
  Les prestataires arrivent toujours directement sur la liste des incidents. Un lien `#t12` ouvre directement le signalement.
* Aucun changement dans la base de données.

## Suppression de compte (10/12/2026)

Patch : `supabase/patches/2026-12-10_suppression_compte.sql` (à lancer une fois dans le SQL Editor,
**avant** de publier le nouvel `index.html` ; déjà inclus dans `schema.sql`).

* *Menu › Mon compte* affiche ses informations et un bouton « Supprimer mon compte »
  (double appui pour confirmer). L'administrateur ne peut pas supprimer son propre compte.
* *Administration › Retirer* (et « Refuser » une demande) fait désormais le même effacement complet.
* Effacés : la fiche, le compte de connexion (e-mail, identité Google), les notifications,
  les préférences et la réponse au recensement vélos. Conservés : les signalements, avec leurs photos,
  signés « Ancien résident » ; dans le journal, le nom devient « Ancien résident ».

Test : `psql -d ftest -f supabase/tests/09_suppression_compte.sql` (base neuve : 00, 00b, puis
`schema.sql` sans la ligne `create extension … pg_net`).

## Plusieurs lieux par signalement (11/12/2026)

Un même problème peut toucher plusieurs endroits (exemple : panne d'électricité au −1 et au −2).
- À l'étape « Que se passe-t-il ? », le bouton « + Ajouter un autre lieu » ajoute un endroit (8 au maximum). Le × sur un lieu le retire.
- Les lieux en plus sont des parties communes, des parkings ou des caves. Un logement ne peut être que le lieu principal.
- Une épingle apparaît à chaque étage concerné. Les compteurs d'étage et le filtre « Ce niveau » comptent aussi les lieux en plus.
- La fiche (« Autres lieux »), la liste, le partage et l'export CSV affichent tous les lieux.
- Base : colonne `tickets.extra_locations` (jsonb), vérifiée par `valid_extra_locations` ; la vue `tickets_feed` la masque comme le détail d'un lot privé. Patch : `supabase/patches/2026-12-11_plusieurs_lieux.sql`. Test : `supabase/tests/10_plusieurs_lieux.sql`.

## Modifier un signalement (11/12/2026)

Le bouton « Modifier » de la fiche permet de corriger le titre, la description, le type de problème, l'urgence et les lieux en plus.
- L'auteur peut modifier son signalement tant qu'il est « Signalé ». Ensuite, il faut demander au Conseil syndical.
- Le Conseil syndical et le syndic peuvent modifier tous les signalements. Le lieu principal se corrige avec « Déplacer ».
- Chaque modification est notée « Modifié » dans l'historique.
- Base : fonction `edit_ticket` (vérifie les droits) et colonne `mine` dans `tickets_feed` (indique seulement à chacun ses propres signalements). Patch : `supabase/patches/2026-12-11_modifier_signalement.sql`. Test : `supabase/tests/11_modifier_signalement.sql`.

## Supervision (12/12/2026)

Page réservée à l'administrateur : Menu › Supervision. Trois onglets.
- **Aperçu** : signalements ouverts, en retard (« Signalé » depuis plus de 7 j, « En cours » depuis plus de 30 j), délais moyens de prise en charge et de résolution sur 3 mois, inscriptions à valider. Répartition par étage et par type, repliée.
- **Journal** : toutes les actions, filtrables par type, personne ou numéro ; export CSV (contient des noms : à garder pour soi). Chaque ligne est effacée au bout de 12 mois (`admin_purge_old_log`, lancée à l'ouverture de la page).
- **Notifications** : état général, téléphones abonnés comptés par rôle, derniers envois, bouton de test. La fonction `notify` note chaque envoi dans `push_log` (date, type, nombres envoyés / échecs / retirés ; ni contenu ni destinataire), effacé après 30 jours. Lecture par `admin_push_summary`.
- Patch : `supabase/patches/2026-12-12_supervision.sql`. Test : `supabase/tests/12_supervision.sql`. La fonction `supabase/functions/notify/index.ts` doit être redéployée (elle pointe aussi vers le nouveau domaine les-camelias.fr).

## Voir comme un résident (12/12/2026)

Menu › Voir comme un résident (administrateur seul). Pendant 2 heures au plus, ou jusqu'à « Quitter » :
- les lectures (requêtes GET) sont faites par la base avec les droits d'un résident de son propre logement : `my_role()` renvoie `resident`. On voit donc exactement ce qu'un résident voit : logements privés masqués, auteurs cachés, pas de liste des comptes ;
- l'application bloque toute écriture (lecture seule) ; côté base, les écritures gardent les vrais droits, donc l'aperçu n'ouvre aucun accès nouveau ;
- un bandeau en haut de l'écran rappelle l'aperçu et permet d'en sortir.
- Patch : `supabase/patches/2026-12-12_apercu_resident.sql` (table `admin_view_as`, fonctions `set_view_as` et `view_as_state`). Test : `supabase/tests/13_apercu_resident.sql`.
