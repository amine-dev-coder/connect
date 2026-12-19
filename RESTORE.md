# StoreFlow ERP — Guide de Sauvegarde & Restauration (Google Drive + Supabase)

Ce document décrit la mise en place unique des sauvegardes automatisées (`0$/mois`) vers **Google Drive** (format double : **dump PostgreSQL chiffré AES-256** + **snapshot Excel multi-onglets**) ainsi que la procédure officielle de **restauration sans risque** pour PostgreSQL / Supabase.

---

## 1. Architecture des Sauvegardes

Chaque nuit à **`02:00` (`Africa/Algiers` / `01:00 UTC`)**, le workflow GitHub Actions [`.github/workflows/supabase_backup.yml`](.github/workflows/supabase_backup.yml) exécute :
1. **`db_YYYYMMDD_HHMM.dump.enc`** : dump complet (`pg_dump --format=custom`) des schémas `public` et `auth` (`auth.users`, `auth.identities`, tables métier, triggers, RPCs, vues, politiques RLS), chiffré en **AES-256-CBC + PBKDF2**.
2. **`erp_snapshot_YYYYMMDD_HHMM.xlsx`** : snapshot Excel multi-onglets lisible immédiatement sur PC/mobile (téléphones, codes-barres, NIF/RC, UUID conservés en format texte `@`).
3. **Upload Google Drive (`StoreFlow_Backups/`)** + **Rétention GFS** :
   - `StoreFlow_Backups/daily/YYYY-MM/` → conservé **30 jours**
   - `StoreFlow_Backups/weekly/` (dimanche) → conservé **90 jours**
   - `StoreFlow_Backups/monthly/` (1er du mois) → conservé **365 jours (12 mois)**
   - `StoreFlow_Backups/assets/company_logo.png` → copie de secours du logo hébergé dans Supabase Storage (`company-assets`).

> **Important :** Le fichier Excel `.xlsx` sert uniquement à la **continuité métier lisible** (consultation urgente des dettes clients, soldes fournisseurs, stock et factures). **Seul le fichier `.dump.enc` permet une restauration complète du système** (`auth.users`, triggers, contraintes, fonctions RPC).

---

## 2. Configuration Unique (GitHub Actions + Google Drive OAuth2 `Production`)

### Étape A — Google Cloud Console (Important : mode `Production`)
> ⚠️ Les comptes de service Google (`Service Account`) ont **`0 Go`** de quota sur un Drive Gmail personnel. Pour un compte `@gmail.com`, utilisez un **OAuth2 Desktop Client** dont l'écran de consentement est **publié en mode `Production`** (sinon les tokens OAuth expirent tous les **7 jours** !).

1. Ouvrez [Google Cloud Console](https://console.cloud.google.com/) et créez un projet (ex. `StoreFlow-Backups`).
2. Activez l'API **Google Drive API**.
3. Allez dans **APIs & Services → OAuth consent screen** :
   - Type : **External**.
   - Remplissez le nom (`StoreFlow Backup`) et votre email.
   - Cliquez sur **Publish App** (**In production**) *(aucune vérification Google publique n'est nécessaire tant que vous n'ajoutez que votre propre compte dans les utilisateurs autorisés et acceptez l'avertissement "App isn't verified" lors de votre propre connexion)*.
4. Allez dans **APIs & Services → Credentials → Create Credentials → OAuth client ID** :
   - Application type : **Desktop app** (ex. `rclone-storeflow`).
   - Copiez le **`Client ID`** et le **`Client Secret`**.

### Étape B — Générer le Token `rclone` sur votre PC Windows
Installez [`rclone`](https://rclone.org/downloads/) puis lancez dans PowerShell :
```powershell
rclone authorize "drive" "<VOTRE_CLIENT_ID>" "<VOTRE_CLIENT_SECRET>"
```
1. Connectez-vous avec votre compte Google (`@gmail.com`) → cliquez *Continuer* (écran "Non vérifié" normal pour usage privé) → autorisez l'accès Drive.
2. Copiez le bloc JSON affiché entre `--->` et `<---` (commençant par `{"access_token":...,"refresh_token":...}`).

### Étape C — Secrets à enregistrer sur GitHub
Dans votre dépôt GitHub (**Settings → Secrets and variables → Actions → New repository secret**), créez :

| Nom du Secret | Valeur attendue |
|---|---|
| `SUPABASE_DB_URL` | URI **Session Pooler IPv4** (`postgresql://postgres.gbwychrfkqseribdffzl:<MOT_DE_PASSE_DB>@aws-0-eu-west-3.pooler.supabase.com:5432/postgres?sslmode=require`) |
| `BACKUP_ENCRYPTION_KEY` | Phrase secrète forte (32+ caractères) pour chiffrer/déchiffrer `.dump.enc` — **conservez-la hors ligne (gestionnaire de mots de passe / papier coffre) !** |
| `GDRIVE_CLIENT_ID` | Client ID OAuth2 Google |
| `GDRIVE_CLIENT_SECRET` | Client Secret OAuth2 Google |
| `GDRIVE_TOKEN_JSON` | JSON complet retourné par `rclone authorize` |
| `GDRIVE_ROOT_FOLDER_ID` | *(Optionnel)* ID d'un dossier Drive existant si vous voulez confiner les sauvegardes dedans |

Testez immédiatement depuis GitHub → **Actions → Nightly Supabase Backup to Google Drive → Run workflow**.

---

## 3. Sauvegarde Manuelle depuis le Bureau (`StoreFlow.Desktop`)

1. Ouvrez **Configuration** dans `StoreFlow.Desktop`.
2. Renseignez votre dossier synchronisé **Google Drive for Desktop** (ex. `G:\Mon Drive\StoreFlow_Backups\`) puis cliquez **💾 Enregistrer**.
3. Avant toute opération sensible (import massif, clôture annuelle, migration), cliquez **📊 Exporter Snapshot Excel Complet** :
   - Utilise uniquement votre **session Admin authentifiée** (`get_admin_excel_backup_snapshot`) sans jamais stocker de clé `service_role` ou mot de passe DB sur le poste client.
   - Crée `YYYY-MM\StoreFlow_Backup_YYYYMMDD_HHmm.xlsx` dans le dossier configuré.

---

## 4. Procédure de Restauration Sécurisée (Disaster Recovery)

> ⚠️ **RÈGLE CRITIQUE :** Ne réimportez JAMAIS des lignes dans `transactions`, `transaction_items` ou `cash_transactions` avec les triggers actifs (`trg_transactions_debt_update`, `trg_z_auto_cash_*`, `fifo_trigger_*`) : cela recalculerait en double les dettes, soldes de caisses et lots FIFO !

### Étape 1 — Télécharger & Déchiffrer le Dump
```bash
# Linux / macOS / Git Bash / WSL
openssl enc -d -aes-256-cbc -pbkdf2 -iter 100000 \
  -in db_20261217_0200.dump.enc \
  -out db_restored.dump
# Saisissez la passphrase BACKUP_ENCRYPTION_KEY
```

### Étape 2 — Tester d'abord sur une base Staging / Locale (Recommandé)
```bash
pg_restore \
  --clean --if-exists \
  --no-owner --no-acl \
  --disable-triggers \
  --dbname="postgresql://postgres:postgres@127.0.0.1:54322/postgres" \
  db_restored.dump
```

### Étape 3 — Restauration Complète vers Supabase (Maintenance)
1. Mettez les clients Desktop/Mobile hors ligne pendant l'opération.
2. Depuis un poste disposant de PostgreSQL 17 (`pg_restore`) :
   ```bash
   # Désactiver les triggers utilisateur durant l'import et restaurer le schéma public + auth
   pg_restore \
     --clean --if-exists \
     --no-owner --no-acl \
     --disable-triggers \
     --schema=public \
     --dbname="$TARGET_SUPABASE_DB_URL" \
     db_restored.dump
   ```
   *(Si `auth.users` doit également être restauré vers un tout nouveau projet Supabase, restaurez d'abord `--schema=auth --data-only --disable-triggers` après création du projet cible, puis `--schema=public`.)*

### Étape 4 — Contrôle de Réconciliation Post-Restauration
Exécutez ces vérifications en lecture seule après restauration :
```sql
-- 1. Cohérence Dettes Clients/Fournisseurs vs Factures ouvertes
WITH party_open AS (
    SELECT p.id, p.name, p.role,
           ROUND(COALESCE(p.total_debt, 0), 2) AS profile_debt,
           ROUND(COALESCE(SUM(GREATEST(0, t.total_amount - t.amount_paid))
             FILTER (WHERE t.is_cancelled = false
                       AND ((p.role = 'customer' AND t.category = 'sale')
                         OR (p.role = 'supplier' AND t.category = 'purchase'))), 0), 2) AS sum_open
    FROM public.profiles p
    LEFT JOIN public.transactions t ON t.party_id = p.id
    WHERE p.role IN ('customer', 'supplier')
    GROUP BY p.id, p.name, p.role, p.total_debt
)
SELECT * FROM party_open WHERE ABS(profile_debt - sum_open) >= 0.01;

-- 2. Valorisation Stock FIFO & Caisses actives
SELECT COUNT(*) AS produits, SUM(stock_actuel) AS unites_totales FROM public.products;
SELECT id, type, is_closed, ROUND(current_balance, 2) AS balance FROM public.cash_registers ORDER BY type, created_at;
```

### Étape 5 — Exercice Trimestriel
Une fois par trimestre, restaurez le dernier `.dump.enc` sur une instance Docker / projet Supabase temporaire et exécutez les requêtes ci-dessus pour confirmer que vos sauvegardes sont exploitables à 100 %.
