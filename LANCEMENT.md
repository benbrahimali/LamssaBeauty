# Préparer le lancement de LAMSSA

État vérifié le 14/09/2026, sans modification du code.

**Déjà prêt :** signature Android configurée (`key.properties`), identifiant
`tn.lamssa.app`, version `1.0.0+1`, API en ligne sur
`https://lamssabeauty.onrender.com`, base `lamssa` sur Atlas, rappels J‑1 / H‑2
déclenchés par cron-job.org.

**Ordre conseillé :** 7 → 5 → 6 (sécurité, environ une heure) · 4 (nettoyage) ·
1 → 2 (SMS puis production) · 3 (paiement sur place) · 12 · 13. Le reste peut
suivre le lancement.

---

## 🔴 Bloquants — impossible de lancer sans

### 1. Envoyer de vrais SMS

- [ ] Ouvrir un compte chez un fournisseur SMS (Twilio ou fournisseur tunisien)
- [ ] Renseigner sur Render `SMS_PROVIDER`, `TWILIO_SID`, `TWILIO_TOKEN`, `TWILIO_FROM`
- [ ] Tester la réception d'un code sur un vrai numéro

**Déjà fait le 31/12 — la phase de test ne coûte rien et ne fuit plus :**

- [x] L'API ne renvoie plus jamais le code OTP dans sa réponse, quel que soit `ENV`
- [x] Le code fixe `000000` exige un `ENV` de travail **et** une base locale :
      sur une instance déployée il n'ouvre aucun compte
- [x] Sans fournisseur SMS capable d'envoyer, `/auth/otp/request` répond 503 et
      n'écrit aucun code — au lieu de répondre « sent: true » dans le vide
- [x] Un `ENV` inattendu (`production`, `staging`, vide) vaut production : avant,
      seul le littéral `prod` armait les protections
- [x] Brancher un fournisseur tunisien = une classe dans `app/services/sms.py`
      plus une ligne dans `SMS_PROVIDERS`, sans toucher à l'OTP
- [x] Un SMS manquant ne coupe plus l'API : il dégrade la connexion et le hurle
      au démarrage. Aucune valeur d'`ENV` ne peut provoquer de panne.

**Pendant la phase de test, sur Render :**

- [ ] `ENV` doit valoir `dev`, `test` ou `local` — sinon plus aucune connexion
      n'est possible, `/auth/otp/request` répondant 503
- [ ] Le code OTP se lit dans Render → Logs :
      `[DEV SMS] +216... -> LAMSSA : votre code de connexion est 418203`
- [ ] Aucun contournement OTP n'existe sur l'URL publique : le code fixe
      `000000` exige une base locale, et celle de Render est distante

**Pourquoi :** avec `SMS_PROVIDER=console`, le code OTP s'écrit dans les logs et
n'arrive jamais sur le téléphone. Un vrai client ne peut pas se connecter.

### 2. Passer le serveur en production

- [ ] Sur Render : `ENV=prod`
- [ ] Vérifier que `JWT_SECRET` et `PSP_WEBHOOK_SECRET` ne sont plus des valeurs par défaut
- [ ] Contrôler que la connexion avec `000000` échoue en **401**

**Pourquoi :** `ENV=dev` laisse ouverte la porte `OTP_DEV_CODE`. En production,
le serveur refuse de démarrer tant que le SMS réel (point 1) et les secrets ne
sont pas configurés — c'est voulu.

### 3. Décider du paiement

- [ ] **Lancer en paiement sur place** et masquer le paiement en ligne
- [ ] *Ou* ouvrir un compte marchand Konnect ou Flouci (KYC : prévoir du délai)
      puis renseigner `PSP_PROVIDER`, `KONNECT_API_KEY` ou `FLOUCI_APP_TOKEN`

**Pourquoi :** `PSP_PROVIDER=mock` — le paiement en ligne actuel est factice.

### 4. Retirer les données de démo de la production

- [ ] Décider quels salons garder (Berber King ? Xbfbb ?)
- [ ] Retirer les salons de démonstration : Barbier El Menzah, Rania Beauty
      Lounge, Studio Mariées Carthage
- [ ] Retirer les 20 faux coiffeurs « Chaise walk-in »
- [ ] Retirer les comptes clients fictifs (`+21698000000` à `+21698000004`)
      et leurs rendez-vous

**Pourquoi :** les clients verraient des salons qui n'existent pas et
pourraient y réserver.

---

## 🟠 Sécurité — avant d'ouvrir au public

### 5. Changer le mot de passe MongoDB

- [ ] Atlas → Database Access → créer un utilisateur dédié, par exemple `lamssa_user`
- [ ] Rôle : `readWrite` sur la base `lamssa` **uniquement**
- [ ] Mettre la nouvelle URI dans `MONGO_URI` sur Render
- [ ] **Ensuite seulement**, changer le mot de passe de `benbrahimali_db_user`
      et mettre à jour `chantier_pro`

**Pourquoi :** l'ancien mot de passe est apparu dans les logs Render et dans une
conversation. Un utilisateur dédié cloisonne les deux applications : une fuite
chez l'une n'expose plus l'autre.

- [x] Retirer l'URI Atlas complète de `backend/tests/test_db_logging.py`, où elle
      était en clair dans un fichier suivi par Git *(fait le 31/12)*

**L'urgence reste entière :** le mot de passe est resté dans l'historique Git
jusqu'au 31/12. Le retirer du fichier ne le retire pas des commits passés — seule
la rotation ci-dessus le rend inoffensif.

### 5 bis. Garde-fou du script de semis *(fait le 31/12)*

- [x] `python -m app.seed` refuse `ENV=prod`, sans option pour lever le refus
- [x] Il refuse aussi toute `MONGO_URI` non locale, sauf `--force` explicite
- [x] Le message de refus ne recrache pas le mot de passe de l'URI
- [x] `wipe()` revérifie, pour qu'un appel direct depuis un shell ne passe pas

**Pourquoi :** semer commence par `drop()` sur chaque collection. Un `MONGO_URI`
resté pointé sur Atlas dans le shell suffisait à détruire la production, sans
une seule question posée.

### 6. Régénérer le secret Cloudinary

- [ ] Console Cloudinary → Settings → Security → Regenerate API secret
- [ ] Mettre la nouvelle valeur dans `CLOUDINARY_API_SECRET` sur Render et en local

**Pourquoi :** la clé et le secret ont été commités dans `backend/.env.example`.
Ils ont été retirés du fichier, mais restent lisibles dans l'historique GitHub.

### 7. ⚠️ Débrancher le PC de la production

- [x] Dans `backend/.env` local, remettre `MONGO_URI=mongodb://localhost:27017` *(fait le 14/09)*

**Pourquoi :** le `.env` local pointait sur Atlas. Lancer le seed, le smoke test
ou les tests d'intégration depuis le PC **agissait sur la production** — le seed
aurait vidé la base `lamssa` en ligne. Vérifié : le backend local lit désormais
`mongodb://localhost:27017`, aucune variable système ne l'écrase. L'URI de
production reste uniquement sur Render.

⚠️ Ne jamais recopier l'URI Atlas dans le `.env` local.

### 8. Restreindre la clé Google Maps

- [ ] Google Cloud → Credentials → restreindre à l'application Android
- [ ] Package : `tn.lamssa.app`
- [ ] SHA‑1 : `0C:F3:14:CF:9E:A7:6A:3A:AB:E3:F4:C0:59:CB:9B:BF:82:88:0E:52`

---

## 🟡 Fiabilité

### 9. Sauvegarder la base

- [ ] Vérifier dans Atlas si le cluster gratuit M0 propose des sauvegardes
- [ ] Sinon, mettre en place un export régulier :
      `mongodump --uri "<MONGO_URI>" --out sauvegarde-AAAA-MM-JJ`

### 10. Conserver les PDF de clôture

- [ ] Envoyer les rapports de clôture vers un stockage durable (Cloudinary ou autre)

**Pourquoi :** ils sont écrits sur le disque du conteneur Render, effacé à chaque
redéploiement. Ce sont des pièces comptables.

### 11. Surveiller le quota gratuit Render

- [ ] Render → onglet **Usage** : vérifier les heures consommées

**Pourquoi :** l'offre gratuite accorde un quota d'heures par espace de travail.
LAMSSA, gardé éveillé en permanence par le cron, **plus** `chantierbtp-backend`
risquent de le dépasser en fin de mois.

### 12. Savoir quand l'app plante

- [ ] Ajouter Firebase Crashlytics à l'app mobile (gratuit, Firebase déjà branché)
- [ ] Optionnel : Sentry côté backend

**Pourquoi :** aucun suivi d'erreurs aujourd'hui — un plantage chez un client
passe inaperçu.

---

## 🟢 Store et administratif

### 13. Publier sur Google Play

- [ ] Compte développeur Google Play (25 $, paiement unique)
- [ ] Politique de confidentialité sur une **URL publique**
- [ ] Formulaire *Data safety* : téléphone, localisation, photos, selfie Style DNA
- [ ] Classification du contenu
- [ ] Captures d'écran et fiche de l'application
- [ ] Construire l'APK / AAB : `cd mobile && flutter build appbundle --release`

### 14. Données personnelles

- [ ] Se renseigner sur la déclaration auprès de l'**INPDP**
      (téléphones, positions et selfies sont des données personnelles)
- [ ] Rédiger les conditions générales d'utilisation

### 15. Valider les salons des nouveaux gérants

Le gérant qui s'inscrit via « عندي صالون » crée son salon tout de suite et le
prépare (services, équipe, horaires, photos). Le salon reste **invisible** des
clients — ni recherche, ni carte, ni réservation — jusqu'à sa validation.

- [ ] Définir ce qu'on vérifie avant de valider (appel au gérant, adresse, photos)
- [ ] Consulter régulièrement l'onglet **Salons** de la console : les salons
      « à valider » apparaissent en premier
- [ ] Refuser avec une raison claire : elle est envoyée au gérant

**Console :** `https://lamssabeauty.onrender.com/admin` → Salons → Valider / Refuser

---

## 🧪 Lancer les tests

```bash
cd backend
pytest                    # 980 tests, aucune infrastructure requise
pytest -m integration     # contre un vrai MongoDB local
```

Les tests d'intégration sont **exclus par défaut**, comme leurs équivalents
Flutter (`flutter test --exclude-tags integration`). Ils vérifient ce qu'un
faux ne peut que supposer : qu'un filtre `{champ: None}` retrouve un document
où le champ est **absent** — le cas des salons créés avant l'ajout du champ —,
qu'une écriture soit réellement atomique entre deux requêtes simultanées, et
qu'une date écrite se relise comme on l'attend.

Sans serveur en face, ils se **sautent** au lieu d'échouer. Pour en avoir un :

```bash
cd backend && docker compose up -d mongo     # mongo:7, port 27017
pytest -m integration
docker compose stop mongo
```

Ils **ne peuvent pas** viser Atlas : la fixture refuse toute cible non locale,
en s'appuyant sur `uri_mongo_locale` — l'helper qui protège déjà le seed.
Chaque test reçoit une base tirée au hasard (`lamssa_itest_…`), supprimée
ensuite. L'intégration continue les rend obligatoires : le workflow
`.github/workflows/backend.yml` démarre un conteneur `mongo:7` gratuit.

```bash
cd mobile
flutter test --exclude-tags integration      # 562 tests
flutter analyze lib test
```

## ⚪ Qualité — non bloquant

- [ ] **Style DNA** : clés Anthropic et Gemini vides, la fonctionnalité est masquée.
      Lancer sans, ou ajouter du crédit.
- [ ] **Avatar 3D** : reporté, et annoncé indisponible par `GET /style-dna/status`.
      Décision du 31 décembre 2026, sur des faits vérifiés : Ready Player Me a fermé
      ses services publics le 31 janvier 2026, Avaturn est à ~800 $/mois, Banuba et
      Perfect Corp sont sur devis. Et un selfie de face ne contient aucune
      information sur l'arrière du crâne — aucun fournisseur ne change ça.
      Rien ne simule une rotation en attendant. Le point de branchement est
      `backend/app/services/render_service.py`, dont l'en-tête liste les quatre
      conditions à remplir avant d'y revenir (fournisseur payable, visualiseur
      Flutter, suppression des maillages Cloudinary, consentement dédié).
- [ ] **Notifications push** : tester de bout en bout sur un vrai téléphone, contre Render
- [ ] **Arabe (RTL)** : relecture visuelle écran par écran
- [ ] **iOS** : non configuré — le lancement sera Android uniquement
- [ ] **Nom de domaine** `lamssa.tn` : optionnel, l'adresse Render fonctionne
- [ ] **Tests d'intégration** : 3 tests portfolio échouent (fenêtre de 14 jours
      sur des données anciennes) ; ne jamais lancer la suite contre la production
