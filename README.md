# swinux-Linux

Dépôt de distribution des logiciels Linux de [SWINUX](https://www.swinux.ch/installer/#linux).
Il ne contient aucun code source : seulement les paquets `.deb` publiés, une release par
application, et l’index qui les décrit.

## Installer des applications

```bash
curl -fsSL https://www.swinux.ch/install-linux.sh | bash -s -- noteor findor
curl -fsSL https://www.swinux.ch/install-linux.sh | bash -s -- --all
```

La page [www.swinux.ch/installer/#linux](https://www.swinux.ch/installer/#linux) compose la
commande à partir des applications choisies. Le script lit `index.tsv`, télécharge chaque
paquet depuis les releases de ce dépôt, vérifie son empreinte SHA-256 et l’installe avec apt.

Fonctionne sur Debian, Ubuntu, Linux Mint et dérivées, en 64 bits (amd64).

## Fonctionnement

1. Le site publie la liste des applications candidates :
   [www.swinux.ch/linux/candidates.json](https://www.swinux.ch/linux/candidates.json),
   générée au build à partir du catalogue.
2. L’action [Synchroniser les paquets Linux](.github/workflows/sync.yml) s’exécute chaque nuit
   (et à la demande, depuis l’onglet Actions). Pour chaque candidate, `scripts/sync.sh` lit la
   dernière release du dépôt d’origine, souvent privé, choisit le `.deb` (amd64 ou all) et, s’il
   a changé, le copie dans la release de ce dépôt qui porte l’identifiant de l’application.
3. L’action réécrit `index.json` (lu par la page) et `index.tsv` (lu par le script), puis les
   commite.

Une application sans release ou sans `.deb` est simplement ignorée. Si la lecture d’une
application échoue, son entrée précédente est conservée.

## Configuration (une seule fois)

L’action a besoin d’un jeton capable de lire les releases des dépôts privés :

1. Sur GitHub : **Settings › Developer settings › Personal access tokens › Fine-grained tokens ›
   Generate new token**.
2. Propriétaire : `nouhailler`. Accès aux dépôts : **All repositories** (ou les dépôts des
   applications Linux). Permission : **Contents : Read-only**, rien d’autre.
3. Dans ce dépôt : **Settings › Secrets and variables › Actions › New repository secret**,
   nom `SOURCE_TOKEN`, valeur : le jeton.
4. **Actions › Synchroniser les paquets Linux › Run workflow** pour la première synchronisation.

Le jeton a une date d’expiration : pensez à le renouveler. Quand il expire, l’action échoue et
l’index reste dans son dernier état ; les installations continuent de fonctionner.

## Tester la synchronisation en local

```bash
SOURCE_TOKEN=$(gh auth token) DRY_RUN=1 ONLY="noteor findor" bash scripts/sync.sh
```

`DRY_RUN=1` télécharge et indexe sans rien publier ; les paquets restent dans `dry-run/`.
