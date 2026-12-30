# FGV Infra Deploy

Docker Compose setup for the infrastructure that FGV's applications share on a single host: Keycloak (realm `fgv`), which every FGV application logs in through, its MySQL, Umami for visitor
statistics, the shared Docker network and, on staging, Mailpit. Each application has its own deploy repository:

| Repository               | Runs                                                           |
|--------------------------|----------------------------------------------------------------|
| `fgv-infra-deploy`       | Keycloak, Umami, their databases, the shared network, Mailpit on staging |
| [spexregister-deploy][1] | Spexregister server, web and database                          |
| [fgv-revival-deploy][2]  | Nyuppsättning server, web and database                         |
| [fgv-spexipedia-deploy][6] | Spexipedia server, web, database and media server            |
| [fgv-archive-deploy][7]  | Spexarkivet server, worker, web and database                   |
| [fgv-spexify-deploy][8]  | Spexify server, web, database and Navidrome                    |
| [fgv-spexflix-deploy][9] | Spexflix server, worker, web, database and media server        |
| [fgv-spexgram-deploy][10] | Spexgram server, web, database, media server and Immich       |

Cloudflare is used on staging only. Staging is published through a Cloudflare Tunnel, as below; production uses no
Cloudflare Tunnel, DNS or Access and sits behind its own reverse proxy instead (see *Edge proxy*). The one Cloudflare
service both use is the Turnstile CAPTCHA on Medlemskap's registration page.

```
Staging:
Browser ──https──▶ Cloudflare ──tunnel──▶ cloudflared ─┬─▶ keycloak-server:8080  (KEYCLOAK_HOST)
                                                       ├─▶ umami-server:3000     (ANALYTICS_HOST, dashboard only)
                                                       └─▶ mailpit:8025          (MAIL_HOST, staging only)

                                   network fgv-<DEPLOY_ENV>
spexregister-deploy: spexregister-api ──┐
                                        ├──▶ keycloak-server:8080 ──▶ keycloak-mysql
fgv-revival-deploy:  revival-api ───────┘
                     revival-api ───────▶ spexregister-api:8080
spexregister-deploy: spexregister-web ──┐
                                        ├──▶ umami-server:3000 ──▶ umami-postgres
fgv-revival-deploy:  revival-web ───────┘
```

This repository creates the Docker network `fgv-<DEPLOY_ENV>`. The applications' API containers join it to reach
Keycloak as `keycloak-server:8080` (signing keys, admin API) and, on staging, Mailpit as `mailpit:1025`.
Nyuppsättning also reaches Spexregister's API on it as `spexregister-api:8080`, and both applications' web containers
forward their visitor statistics to Umami as `umami-server:3000`. Browsers and the web containers use
Keycloak's public address, `https://KEYCLOAK_HOST/auth`. Start this repository first. The applications refuse to start
while the network is missing.

Every service is named after what it runs and its role (`keycloak-server`, `spexregister-api`, `revival-api`), so
names on the shared network say where they come from. Mailpit catches every application's mail on staging and is
just `mailpit`. The Compose projects are `fgv-infra-<DEPLOY_ENV>`, `fgv-spexregister-<DEPLOY_ENV>` and
`fgv-revival-<DEPLOY_ENV>`, so that they stand apart from other projects on the host, and Compose prefixes volumes
and the project's own network with them, e.g. `fgv-infra-staging_keycloak_mysql_data`. Services don't repeat
`fgv-`.

## Files

| File                          | Purpose                                                                    |
|-------------------------------|----------------------------------------------------------------------------|
| `compose.yaml`                | Keycloak and MySQL, Umami and PostgreSQL, configured entirely from `.env`  |
| `compose.tunnel.yaml`         | `cloudflared` connector for the Cloudflare Tunnel, staging only            |
| `compose.staging.yaml`        | Staging additions: Mailpit catches all outgoing mail                       |
| `compose.tailnet.yaml`, `tailnet/` | Spexify's API and Spexflix's and Spexgram's media servers published with Tailscale Funnel, staging only (see *Tailnet*) |
| `compose.edge.yaml`, `edge/`  | The edge proxy for every production hostname, production only (see *Edge proxy*) |
| `staging.env.example`         | Template for `.env` on the staging host                                    |
| `production.env.example`      | Template for `.env` on the production host                                 |
| `bin/init-secrets.sh`         | Generates random secrets into `secrets/` (never overwrites existing ones)  |
| `bin/configure-keycloak.sh`   | Sets client secrets, theme and mail settings in the realm                  |
| `bin/configure-umami.sh`      | Sets Umami's admin password and adds the applications' websites            |
| `bin/seed-users.sh`, `sample-users.tsv` | Creates or resets the sample users of every application (staging and local only, see *Sample users*) |
| `bin/backup-db.sh`            | Backs up the databases with restic, encrypted, keeping 14 days              |
| `local/`                      | The local development stack, see *Local development*                       |
| `docs/data-ownership.md`      | Which application is the master of which information, the copies and how the applications talk |
| `docs/var-ligger-vad.md`      | The same for editors, in Swedish: where each kind of information is entered |

`COMPOSE_FILE` in `.env` selects the overlays, so plain `docker compose ...` commands work on each host.

| `.env` variable  | Image                   | Source repo       |
|------------------|-------------------------|-------------------|
| `KEYCLOAK_IMAGE` | `bloomper/fgv-keycloak` | [fgv-keycloak][3] |
| `UMAMI_IMAGE`    | `ghcr.io/umami-software/umami` | [Umami][4] |

The image contains the SPI providers, the FGV theme and the realm import file `fgv.json`.

## 1. Host

Ubuntu Server 26.04 LTS (or Debian 13) on the server. Install without a desktop, enable OpenSSH, then:

```shell
curl -fsSL https://get.docker.com | sudo sh
sudo usermod -aG docker "$USER"            # log out and in again
sudo apt install -y unattended-upgrades git
```

In BIOS, set *Power → After Power Loss* to *Power On* so the box comes back after a power cut. All containers
use `restart: unless-stopped`.

## 2. Cloudflare (staging only)

Only staging uses Cloudflare; on production, skip steps 1–4 and point the hostnames in the table at production's
reverse proxy (see *Production*).

Staging's DNS must be hosted on Cloudflare. Use single-level subdomains such as
`auth-staging.example.org`. A name like `auth.staging.example.org` is two levels deep, and the free
Universal SSL certificate doesn't cover it.

1. Networking → Tunnels → *Create a tunnel* → Cloudflared. Name it e.g. `fgv-infra-staging`. Each deploy
   repository has its own tunnel.
2. Copy the token from the install command (the long string after `--token`).
3. On the tunnel's **Routes** tab, select *Add route* → *Published application* once for each row below.
   Enter the hostname as subdomain plus domain, and the service in **Service URL**. Cloudflare creates the
   DNS records itself.

   | Hostname         | Service URL                          |
   |------------------|--------------------------------------|
   | `KEYCLOAK_HOST`  | `http://keycloak-server:8080`        |
   | `ANALYTICS_HOST` | `http://umami-server:3000`           |
   | `MAIL_HOST`      | `http://mailpit:8025` (staging only) |

4. Restrict who can reach the admin console, Umami and Mailpit with Cloudflare Access. See *Cloudflare Access* below.

### Cloudflare Access

Access puts a Cloudflare login in front of a hostname or path before any request reaches the tunnel. The Free
plan covers up to 50 users. Visitors log in with a one-time PIN sent to their email, so they need no account.

**One-time setup:** open **Zero Trust** in the dashboard. On first use you're asked for a team name (becomes
`<team>.cloudflareaccess.com`) and a plan; choose Free. A payment method may be required even on Free. Check
that **One-time PIN** is listed as a login method under **Integrations → Identity providers**, and add it if
not.

**Application:** go to **Zero Trust → Access controls → Applications → Add an application → Self-hosted**.
An application with no policy denies everyone.

| Application   | Destinations                                    | Allow policy          |
|---------------|-------------------------------------------------|-----------------------|
| FGV admin     | `MAIL_HOST`, `ANALYTICS_HOST`, `KEYCLOAK_HOST` with path `auth/admin` | *Emails*: your own address |

Leave the rest of `KEYCLOAK_HOST` unprotected. The applications' web containers call Keycloak's token and userinfo
endpoints server-side through `https://KEYCLOAK_HOST`. They have no Access cookie, so login breaks if Access covers
those paths. The applications' API containers use the admin API through `keycloak-server:8080`, so Access on
`auth/admin` doesn't affect them. All of `ANALYTICS_HOST` can sit behind Access: browsers never call Umami directly,
because the applications' web containers serve the tracker and forward its events over the shared network.

## 3. Checkout and configuration

Check the deploy repositories out next to each other, e.g. in the host user's home directory. The applications'
`bin/init-secrets.sh` copy their client secrets from `../fgv-infra-deploy/secrets/clients/`.

```shell
git clone https://github.com/bloomper/fgv-infra-deploy.git
cd fgv-infra-deploy

cp staging.env.example .env               # set the hostnames and email addresses
bin/init-secrets.sh
nano secrets/cloudflared.env              # staging only: TUNNEL_TOKEN=<token from step 2>
nano secrets/tailscale.env                # staging only: TS_AUTHKEY=<auth key, see Tailnet>
```

`.env` names every application that logs in through the realm, because Keycloak needs each one's address:

| Variable                | Purpose                                                       |
|-------------------------|---------------------------------------------------------------|
| `SPEXREGISTER_NAME`     | Name of the `fgv-spexregister` client, shown on login and in the approval email |
| `SPEXREGISTER_WEB_HOST` | Spexregister's `WEB_HOST`: the only redirect target after login and logout |
| `SPEXREGISTER_API_HOST` | Spexregister's `API_HOST`: audience in tokens for `fgv-spexregister-mcp` |
| `REVIVAL_NAME`      | Name of the `fgv-revival` client                              |
| `REVIVAL_WEB_HOST`  | Nyuppsättning's `WEB_HOST`                                      |
| `REVIVAL_API_HOST`  | Nyuppsättning's `API_HOST`: audience in tokens for `fgv-revival-mcp` |
| `SPEXIFY_NAME`, `SPEXIFY_WEB_HOST` | Name and `WEB_HOST` of Spexify (`fgv-spexify`), which Keycloak sends users back to |
| `SPEXIFY_API_HOST` | Spexify's `API_HOST`: audience in tokens for `fgv-spexify-mcp`; in production also the edge proxy's |
| `SPEXFLIX_NAME`, `SPEXFLIX_WEB_HOST` | Name and `WEB_HOST` of Spexflix (`fgv-spexflix`)              |
| `SPEXFLIX_API_HOST` | Spexflix's `API_HOST`: audience in tokens for `fgv-spexflix-mcp` |
| `SPEXGRAM_NAME`, `SPEXGRAM_WEB_HOST` | Name and `WEB_HOST` of Spexgram (`fgv-spexgram`)              |
| `SPEXGRAM_API_HOST` | Spexgram's `API_HOST`: audience in tokens for `fgv-spexgram-mcp` |
| `ARCHIVE_NAME`, `ARCHIVE_WEB_HOST` | Name and `WEB_HOST` of Spexarkiv (`fgv-archive`)              |
| `ARCHIVE_API_HOST` | Spexarkiv's `API_HOST`: audience in tokens for `fgv-archive-mcp` |
| `SPEXIPEDIA_NAME`, `SPEXIPEDIA_WEB_HOST` | Name and `WEB_HOST` of Spexipedia (`fgv-spexipedia`)    |
| `SPEXIPEDIA_API_HOST` | Spexipedia's `API_HOST`: audience in tokens for `fgv-spexipedia-mcp` |
| `MEMBERSHIP_NAME`, `MEMBERSHIP_WEB_HOST` | Name and `WEB_HOST` of Medlemskap (`fgv-membership`); `https://MEMBERSHIP_WEB_HOST` is also where the login page's *Register* link goes |
| `MEMBERSHIP_API_HOST` | Medlemskap's `API_HOST`: audience in tokens for `fgv-membership-mcp` |
| `TAILNET_TAG`, `TAILSCALE_IMAGE` | Staging only: the Funnel machines, see *Tailnet*           |
| `SPEXFLIX_MEDIA_HOST`, `SPEXGRAM_MEDIA_HOST`, `ACME_EMAIL` | Production only: the edge proxy, see *Edge proxy* |

## 4. First start

```shell
docker compose up -d keycloak-server umami-server   # with their databases; not yet the tunnel or the edge proxy
docker compose ps keycloak-server         # wait for "healthy"
bin/configure-keycloak.sh                 # replaces the public client secrets: before anything is reachable
bin/configure-umami.sh                    # prints UMAMI_WEBSITE_ID for each application's deploy repository
docker compose up -d                      # the rest: the tunnel and Mailpit on staging, the edge proxy on production
bin/seed-users.sh                         # staging only: the sample users (see Sample users)
```

Keep that order. The client secrets in `fgv.json` are in a public repository, `fgv-admin`'s among them, and Umami
starts with a known password, so both scripts must have run before the tunnel, the edge proxy or production's own
reverse proxy lets anyone reach Keycloak or Umami. On production, point the reverse proxy at `keycloak-server` and
`umami-server` only afterwards. The same holds after *Resetting staging data*.

Keycloak imports `fgv.json` only when the realm doesn't exist yet. Then `configure-keycloak.sh` makes these
changes:

- sets the secret of each client in `secrets/clients/`: `fgv-admin`, every application's web client
  (`fgv-spexregister`, `fgv-revival`, `fgv-spexify` and so on), every service account (`fgv-revival-service`,
  `fgv-spexipedia-service` and so on), `fgv-external-payment-service`, `fgv-content-migration`,
  `fgv-revival-migration` and `fgv-spexregister-migration`. The secrets in `fgv.json` are public
- gives the service account of `fgv-admin` the `realm-management` roles the applications need, including
  `manage-events` so that migrating can turn off the event listener `fgv-admin-notification`
- gives the clients that call Keycloak's admin API (`fgv-admin`, `fgv-spexify-service`, `fgv-spexgram-service`,
  `fgv-archive-service`) the default client scope `kc-admin-api`. From Keycloak 26.8.2 the admin API only accepts
  tokens with the audience that scope adds. A realm imported before that version gets it from here
- creates the role `MEDIA` on `fgv-spexregister` and gives it, with a scope mapping, to `fgv-spexgram-service`,
  `fgv-spexflix-service` and `fgv-spexify-service`, which ask Spexregister which spex a user was active in and read
  published spexare to credit them on videos and tracks. A realm imported before the role existed, or before Spexify
  had it, gets it from here
- creates the role `ARCHIVE` on `fgv-spexify` and gives it, with a scope mapping, to `fgv-archive-service`, which asks
  Spexify which published tracks are recordings of its arrangements' numbers. A realm imported before the role existed
  gets it from here
- maps each web client (`fgv-spexregister`, `fgv-revival`, `fgv-spexify`, `fgv-spexflix`, `fgv-spexgram`, `fgv-archive`,
  `fgv-spexipedia`, `fgv-membership`)
  to the `USER` role of the others, so each web's application switcher lists the applications the user can open. A realm imported before
  that mapping existed gets it from here
- selects `KEYCLOAK_THEME` as the realm's login, account and email theme
- sets the realm's mail settings from the `SMTP_*` variables, `MAIL_FROM` and `secrets/SMTP_PASSWORD`
- adds the image's blacklist of common passwords to the realm's password policy
- replaces 2048-bit RSA keys, in a realm made by an older image, with 3072-bit ones, in the master realm too. Access
  tokens signed with the old key, which last five minutes, stop working. When the keys already have that size, nothing
  happens

You can run it again safely. Everything else comes from `fgv.json`, which reads the names and addresses of the
applications from the variables above.

Then start the applications with their deploy repositories.

### Sample users

`bin/seed-users.sh` creates the sample users of every FGV application from `sample-users.tsv`: `admin@`, `editor@`,
`author@`, `user@` and `no-access@fgv.nu`, Nyuppsättning's users with one purpose each (`observer@`, `directeur@`,
`steering-group-finance@fgv.nu` and so on) and Spexregister's members `member01@` to `member50@fgv.nu` (the last five
disabled). Each has a **fixed id** and its roles on every client. The applications' sample data refers to the users by
those ids and never asks Keycloak, so no application needs `fgv-admin` for sample data, and their imports don't depend
on each other's.

- Run it once after *First start*, and again whenever you want the sample users reset: an existing sample user is
  replaced (Keycloak's partial import with `OVERWRITE`), so their roles are exactly the table's afterwards. No other
  user is touched.
- The password is `secrets/SAMPLE_USER_PASSWORD` (made by `bin/init-secrets.sh`; the realm wants at least 12
  characters), and `s3cr3t-s3cr3t` with `--local`. The event listener `fgv-admin-notification` is off meanwhile, so
  no one is emailed.
- It refuses to run when `DEPLOY_ENV=production`: production has no sample users.
- Changing an id or a role in `sample-users.tsv` means changing it in the application that relies on it: the
  constants in its `SampleDataImporter`.

### Umami

Umami creates the user `admin` with password `umami` and has no setting to change that. `bin/configure-umami.sh`
therefore runs inside the container, before the route is published:

- changes `admin`'s password to `secrets/UMAMI_ADMIN_PASSWORD`, which `bin/init-secrets.sh` generates
- adds a website per application, unless it exists, and prints their IDs: `SPEXREGISTER_NAME` for
  `SPEXREGISTER_WEB_HOST`, `REVIVAL_NAME` for `REVIVAL_WEB_HOST`, `SPEXIFY_NAME` for `SPEXIFY_WEB_HOST`,
  `SPEXFLIX_NAME` for `SPEXFLIX_WEB_HOST`, `SPEXGRAM_NAME` for `SPEXGRAM_WEB_HOST`, `ARCHIVE_NAME` for
  `ARCHIVE_WEB_HOST`, `SPEXIPEDIA_NAME` for `SPEXIPEDIA_WEB_HOST` and `MEMBERSHIP_NAME` for `MEMBERSHIP_WEB_HOST`

Put each ID in its deploy repository's `.env` as `UMAMI_WEBSITE_ID` and recreate its web container. Without the ID the
application sends nothing. You can run the script again safely. Once `admin` has two-factor authentication (under
*Profile* in the dashboard), it can't log in from the script any more and skips the websites. Create personal users
under *Settings → Users* if others should see the statistics.

Umami dashboard: `https://ANALYTICS_HOST`, user `admin`, password in `secrets/UMAMI_ADMIN_PASSWORD`.

Umami sets no cookies and stores no IP addresses: a visitor is a hash of IP, browser and website with a salt that
changes every month. The applications also drop query strings, since Spexregister's searches can hold names and
personnummer.

Keycloak admin console: `https://KEYCLOAK_HOST/auth/admin`, user `KEYCLOAK_ADMIN`, password in
`secrets/KEYCLOAK_ADMIN_PASSWORD`.

### Passkeys

Users add a passkey under *Signing in* in the account console (`https://KEYCLOAK_HOST/auth/realms/fgv/account`) and
can then sign in with it instead of a password. Passkeys are bound to `KEYCLOAK_HOST`, so changing that hostname
makes every registered passkey unusable.

### Registration

Registration is Medlemskap's, not Keycloak's: the login page's *Register* link goes to
`https://MEMBERSHIP_WEB_HOST/register`, where new users solve a Cloudflare Turnstile challenge, and Medlemskap
creates the user in Keycloak and sends the emails around approval. The Turnstile keys and the recipients of the
*new user* email are set in `fgv-membership-deploy` (`TURNSTILE_SITE_KEY`, `secrets/TURNSTILE_SECRET_KEY`,
`REGISTRATION_NOTIFY_RECIPIENTS`), and Keycloak no longer reads `TURNSTILE_*` or `ADMIN_NOTIFICATION_RECIPIENTS`.
Keycloak's own registration is switched off in the realm; an environment whose realm was imported before that
change needs the realm's changes applied (see `fgv-keycloak`) before the *Register* link points to Medlemskap.

## Updating

```shell
git pull
docker compose pull
docker compose up -d
```

Containers whose image changed are recreated. A new `fgv.json` in the Keycloak image doesn't change an existing
realm, because Keycloak imports it only when the realm doesn't exist yet. Until the applications go live, apply a
realm change by resetting the realm (see *Resetting staging data*), so that it is imported again.

When an update adds a secret or a variable, compare `.env` with the example file, then run `bin/init-secrets.sh`
and `bin/configure-keycloak.sh` again. Neither overwrites an existing secret.

## Mail

Keycloak sends email verification, password reset and the approval notifications. Staging sends all mail, also the
applications', to Mailpit. For a real relay, set these in `.env` and run `bin/configure-keycloak.sh`:

| Variable        | Purpose                                                                  |
|-----------------|--------------------------------------------------------------------------|
| `SMTP_HOST`     | SMTP server                                                              |
| `SMTP_PORT`     | Usually `587` with STARTTLS, `465` with implicit TLS, `25` without       |
| `SMTP_AUTH`     | `true` to log in with `SMTP_USER` and the password in `secrets/SMTP_PASSWORD` |
| `SMTP_USER`     | SMTP user                                                                |
| `SMTP_STARTTLS` | `true` to upgrade the connection with STARTTLS                           |
| `SMTP_SSL`      | `true` to connect with implicit TLS                                      |
| `MAIL_FROM`     | Sender address                                                           |

`bin/init-secrets.sh` creates `secrets/SMTP_PASSWORD` empty. Write the password into it without a trailing
newline, e.g. `printf '%s' '<password>' > secrets/SMTP_PASSWORD`. Check the result with *Test connection* under
*Realm settings → Email* in the admin console.

## Data and backups

| Location                     | Contents                         | Backup                 |
|------------------------------|----------------------------------|------------------------|
| volume `keycloak_mysql_data` | Keycloak database (realm, users) | `bin/backup-db.sh`     |
| volume `umami_postgres_data` | Umami database (statistics)      | `bin/backup-db.sh`     |
| volume `mailpit_data`        | Caught mail (staging only)       | not needed             |
| `secrets/`                   | Passwords and client secrets     | copy off the host once |

`bin/backup-db.sh` uses `mysqldump --single-transaction` and `pg_dump`, both consistent without stopping anything. The
dumps hold personal data, password hashes and Keycloak's private signing keys, so they go straight into restic, which
encrypts them, and are never on disk in readable form.

### Backups with restic

Every FGV application's backup scripts use the same restic repository. Once per host:

1. Install restic 0.17 or later (`restic version`). Older distributions have older versions: Debian 12 and Ubuntu 24.04
   do, so take the binary from [restic's releases](https://github.com/restic/restic/releases) there.
2. Make the repository's password, and **keep a copy somewhere else**, e.g. in a password manager: without it no backup
   can be read.

   ```shell
   (umask 077; openssl rand -base64 32 > ~/.restic-password)
   ```

3. Create the repository, which must not be on this host, e.g. over SFTP:

   ```shell
   export RESTIC_REPOSITORY=sftp:<user>@<backup host>:/fgv RESTIC_PASSWORD_FILE=~/.restic-password
   restic init
   ```

4. Schedule the scripts in the host user's crontab (`crontab -e`), with the two variables at the top. Each application's
   repository has a `bin/backup-db.sh`, and those with files also `bin/backup-media.sh` or `bin/backup-files.sh`:

   ```
   RESTIC_REPOSITORY=sftp:<user>@<backup host>:/fgv
   RESTIC_PASSWORD_FILE=/home/<user>/.restic-password
   20 2 * * * /home/<user>/fgv-infra-deploy/bin/backup-db.sh >> /home/<user>/backup.log 2>&1
   30 2 * * * /home/<user>/spexregister-deploy/bin/backup-db.sh >> /home/<user>/backup.log 2>&1
   ```

   restic must be on cron's `PATH`, which is usually only `/usr/bin:/bin`; otherwise set `PATH` there too. A script
   waits up to 30 minutes for another one that has locked the repository.

`BACKUP_KEEP_DAYS` sets how many days of database backups to keep (default 14). `restic snapshots` lists them, and
`restic check` verifies the repository. Try a restore now and then.

`secrets/` isn't in these backups. Copy each repository's `secrets/` off the host once, and again when a secret changes,
encrypted and apart from the restic repository.

To restore the latest dump (or put a snapshot's id instead of `latest`):

```shell
restic dump --tag fgv-infra-db --path /keycloak-mysql.sql latest keycloak-mysql.sql | docker compose exec -T keycloak-mysql \
  sh -c 'MYSQL_PWD=$(cat /run/secrets/KEYCLOAK_MYSQL_ROOT_PASSWORD) mysql -uroot "$MYSQL_DATABASE"'
restic dump --tag fgv-infra-db --path /umami-postgres.sql latest umami-postgres.sql | docker compose exec -T umami-postgres \
  sh -c 'psql -q -U "$POSTGRES_USER" "$POSTGRES_DB"'
```

Every service logs to the console only; read it with `docker compose logs -f <service>`. Each service keeps at
most 5 × 10 MB of console output (`x-logging` in the compose files), so logs can't fill the disk.

## Resetting staging data

```shell
docker compose down -v                    # removes the volumes: Keycloak realm and users, statistics, mail
```

Stop the applications first, since their containers are attached to the shared network. Then repeat *First start*.
Run `bin/seed-users.sh` again for the sample users. The secrets in `secrets/` are kept.

## Memory

Every application shares the host, so the Java processes have memory limits and MySQL is kept small. Keycloak keeps the
heap it picks when no limit is set (64–512 MB, `JAVA_OPTS_KC_HEAP`); with a limit and no setting of its own it would
take 70% of the limit. MySQL runs without the Performance Schema and the binary log (backups use `mysqldump`), which
halves its memory. The applications' deploy repositories do the same.

| Variable | Default | Purpose |
|---|---|---|
| `KEYCLOAK_MEMORY` | `1g` | Keycloak's memory limit |
| `MYSQL_BUFFER_POOL_SIZE` | `128M` | InnoDB's buffer pool of Keycloak's database |

## Production

A production host differs in these ways:

- `.env` copied from `production.env.example`, with a real SMTP relay instead of Mailpit (see *Mail*; the values in
  the example are placeholders)
- no sample users: the realm in the Keycloak image contains none
- `bin/backup-db.sh` scheduled in cron, to a restic repository on another host (see *Backups with restic*)
- `KEYCLOAK_IMAGE` pinned to a release, e.g. `bloomper/fgv-keycloak:1.1.0`, instead of `develop`, `UMAMI_IMAGE` to
  an exact version such as `ghcr.io/umami-software/umami:3.5.0` (it migrates its database on start), so that an
  update happens only when `.env` changes
- no Cloudflare: `COMPOSE_FILE` leaves out `compose.tunnel.yaml`, `secrets/cloudflared.env` stays empty, and there
  is no Cloudflare Access. Production's reverse proxy is `edge-caddy` (`compose.edge.yaml`, see *Edge proxy*). It
  terminates TLS for every hostname, Keycloak's and Umami's included, and only lets `ADMIN_ALLOWED_IPS` reach
  Keycloak's admin console (`/auth/admin`), its `master` realm and Umami, instead of Access. Turnstile is used as on staging.
- after the one-time content migration, the client `fgv-content-migration` is disabled (see `fgv-content-migration`,
  *When the migration is done*): it may write through five applications' import APIs and nothing needs it afterwards
- after the guide is migrated into Nyuppsättning, the client `fgv-revival-migration` is disabled (see
  `fgv-revival-migration`, *When the migration is done*): it is a super admin of Nyuppsättning

## Local development

`local/` runs the same infrastructure on a developer's machine, so that each application's repository only runs its
own database and API locally:

| Service           | Local address                                                              |
|-------------------|----------------------------------------------------------------------------|
| `keycloak-server` | `https://auth.fgv.local.nu:8443/auth`, `keycloak-server:8080` on `fgv-local` |
| `mailpit`         | `https://mail.fgv.local.nu:8443` or `http://localhost:8025`, SMTP on `mailpit:1025` and `localhost:1025` |
| `umami-server`    | `https://analytics.fgv.local.nu:8443`, `umami-server:3000` on `fgv-local`  |
| `caddy`           | Port 8443 with a local certificate, also for the applications' APIs and Spexflix's, Spexgram's and Spexipedia's media servers |

The project is `fgv-infra-local` and the shared network is `fgv-local`, which the `docker-compose.yaml` of
`spexregister-server`, `fgv-revival-server`, `fgv-spexify-server`, `fgv-spexflix-server`, `fgv-spexgram-server` and
`fgv-archive-server` and `fgv-spexipedia-server` join. Running only one
application is fine: start this stack and that application. Nyuppsättning shows spex as unavailable until Spexregister
runs as well; Spexify's and Spexflix's sample data need Spexregister's.

Add to `/etc/hosts` (or the Windows equivalent):

```
127.0.0.1 auth.fgv.local.nu mail.fgv.local.nu analytics.fgv.local.nu api.register.fgv.local.nu register.fgv.local.nu api.revival.fgv.local.nu revival.fgv.local.nu api.membership.fgv.local.nu membership.fgv.local.nu
127.0.0.1 api.spexify.fgv.local.nu spexify.fgv.local.nu api.spexflix.fgv.local.nu spexflix.fgv.local.nu media.spexflix.fgv.local.nu
127.0.0.1 api.spexgram.fgv.local.nu spexgram.fgv.local.nu media.spexgram.fgv.local.nu api.archive.fgv.local.nu archive.fgv.local.nu
127.0.0.1 api.spexipedia.fgv.local.nu spexipedia.fgv.local.nu media.spexipedia.fgv.local.nu
```

The secrets are files in `local/.docker/secrets/`, in git with the placeholder `CHANGE_ME`. Replace each one without
a trailing newline and tell git to leave your values alone:

```shell
cd local
printf '%s' 'verysecret' > .docker/secrets/KEYCLOAK_MYSQL_ROOT_PASSWORD
printf '%s' 'secret' > .docker/secrets/KEYCLOAK_MYSQL_USER_PASSWORD
printf '%s' 'password' > .docker/secrets/KEYCLOAK_ADMIN_PASSWORD   # user KEYCLOAK_ADMIN in local/.env
git update-index --skip-worktree .docker/secrets/*
docker compose up -d && docker compose ps
cd .. && bin/seed-users.sh --local      # the sample users, password s3cr3t-s3cr3t (see Sample users)
```

- Keycloak imports the realm from `fgv.json` with the client secrets in it, which the applications' local
  configuration already uses, so `bin/configure-keycloak.sh` isn't needed locally. To get a changed `fgv.json`, run
  `docker compose down`, empty `local/.docker/keycloak-mysql/data` and start again.
- `local/.env` sets the applications' local addresses, which the realm's redirect URIs and MCP audiences are made
  from: Spexregister's web on `http://localhost:3000`, Nyuppsättning's on `http://localhost:3001`, Spexify's on
  `http://localhost:3002`, Spexflix's on `http://localhost:3003`, Spexgram's on `http://localhost:3004`, Spexarkiv's on
  `http://localhost:3005`, Spexipedia's on `http://localhost:3006`, Medlemskap's on `http://localhost:3007`, and the MCP endpoints of Spexregister,
  Nyuppsättning, Spexipedia, Spexify, Spexflix, Spexgram and Spexarkiv.
- Registration is Medlemskap's: `MEMBERSHIP_URL` (`http://localhost:3007`) is where the login page's *Register*
  link goes. Medlemskap's `local` profile skips Turnstile, or use Cloudflare's test keys there.
- Umami keeps user `admin` and password `umami` locally. `local/bin/configure-umami.sh` adds a website for the hosts
  of `SPEXREGISTER_URL`, `REVIVAL_URL`, `SPEXIFY_URL`, `SPEXFLIX_URL`, `SPEXGRAM_URL`, `ARCHIVE_URL`, `SPEXIPEDIA_URL` and `MEMBERSHIP_URL` (all `localhost`, told apart by name) and
  prints their IDs for
  `UMAMI_WEBSITE_ID` in each web's `.env.local`. Its
  database is in `local/.docker/umami-postgres/data`; empty that directory to start over. Browsers with *Do Not
  Track* switched on send nothing, since the applications honour it.
- Caddy's root certificate is `local/.docker/caddy/data/caddy/pki/authorities/local/root.crt`. Import it into the
  operating system's trust store, and give it to tools that don't use that store, such as Node's
  `NODE_EXTRA_CA_CERTS`.
- The deploy repos' `bin/init-secrets.sh` look for this repo next to their checkout (`../fgv-infra-deploy`, as on the
  hosts) or, when the repos are grouped per application (`fgv/fgv-infra-deploy`, `fgv/spexify/fgv-spexify-deploy`,
  ...), one level further up. `INFRA_DEPLOY` overrides both.
- Caddy forwards `api.register.fgv.local.nu` to the `spexregister-api` container, or, when that isn't running, to
  port 8080 on the host. Likewise `api.revival.fgv.local.nu` goes to `revival-api` or port 8081,
  `api.spexify.fgv.local.nu` to `spexify-api` or port 8082, `api.spexflix.fgv.local.nu` to `spexflix-api` or port
  8083, `media.spexflix.fgv.local.nu` to `spexflix-media` or port 8084, `api.spexgram.fgv.local.nu` to `spexgram-api`
  or port 8085, `media.spexgram.fgv.local.nu` to `spexgram-media` or port 8086, and `api.archive.fgv.local.nu` to
  `archive-api` or port 8087, `api.spexipedia.fgv.local.nu` to `spexipedia-api` or port 8088, and
  `media.spexipedia.fgv.local.nu` to `spexipedia-media` or port 8089, and `api.membership.fgv.local.nu` to
  `membership-api` or port 8090.

## Image tags

CI in `fgv-keycloak` publishes the image with these tags:

| Trigger              | Tags                                   |
|----------------------|----------------------------------------|
| push to `develop`    | `develop`, `sha-<commit>`              |
| push of tag `vX.Y.Z` | `X.Y.Z`, `latest`, `sha-<commit>`      |

`fgv-keycloak` has no version file: its tag is the version. The build fails if `X.Y.Z` is already on Docker Hub, so
release tags are never overwritten.

[1]: https://github.com/bloomper/spexregister-deploy
[2]: https://github.com/bloomper/fgv-revival-deploy
[3]: https://github.com/bloomper/fgv-keycloak
[4]: https://github.com/umami-software/umami
[5]: https://tailscale.com/docs/features/tailscale-funnel
[6]: https://github.com/bloomper/fgv-spexipedia-deploy
[7]: https://github.com/bloomper/fgv-archive-deploy
[8]: https://github.com/bloomper/fgv-spexify-deploy
[9]: https://github.com/bloomper/fgv-spexflix-deploy
[10]: https://github.com/bloomper/fgv-spexgram-deploy

## Tailnet (staging)

Spexify, Spexflix and Spexgram serve audio and video, which Cloudflare's CDN terms restrict on the free plans, so it
does not go through the Cloudflare Tunnel. The staging host is not reachable from the internet either, so Spexify's
API and Spexflix's and Spexgram's media servers are published with [Tailscale Funnel][5] instead.
`compose.tailnet.yaml` adds three Tailscale containers on the shared network. Each joins the tailnet as its own tagged machine, gets a certificate for
`<name>.<tailnet>.ts.net`, and Funnel publishes that name on port 443 and proxies to its container
(`tailnet/*/serve.json`). Visitors, and Subsonic apps, need no Tailscale, and testers are not tailnet users: tagged
machines take no user seats.

| Container                | Machine name             | Proxies to                                                          |
|--------------------------|--------------------------|---------------------------------------------------------------------|
| `tailnet-spexify-api`    | `spexify-api-staging`    | `spexify-api:8080`: Subsonic apps, signed links to audio and downloads, `/docs` |
| `tailnet-spexflix-media` | `spexflix-media-staging` | `spexflix-media:80`; nginx checks the signed addresses              |
| `tailnet-spexgram-media` | `spexgram-media-staging` | `spexgram-media:80`; nginx checks the signed addresses              |

```
Browser ──https──▶ Cloudflare ──tunnel──▶ spexify-web, spexflix-web, archive-web (Cloudflare Access; Spexarkiv's share links open)
Browser ──https──▶ Cloudflare ──tunnel──▶ spexgram-web (no Access: Spexgram has a public side)
Browser ──https──▶ Cloudflare (CDN) ──tunnel──▶ spexipedia-web, and spexipedia-media for /media/* (no Access: Spexipedia is public)
Browser, Subsonic apps ──https──▶ Tailscale Funnel ──▶ tailnet-spexify-api ──▶ spexify-api:8080
Browser ──https──▶ Tailscale Funnel ──▶ tailnet-spexflix-media ──▶ spexflix-media:80
Browser ──https──▶ Tailscale Funnel ──▶ tailnet-spexgram-media ──▶ spexgram-media:80
```

Set it up once in the Tailscale admin console:

1. **DNS:** enable MagicDNS and *HTTPS Certificates*.
2. **Access controls** (the visual editor):
   - *Tags*: add `fgv-staging`, owned by admins (`autogroup:admin`).
   - *Node attributes*: add the attribute `funnel` with the target `tag:fgv-staging`. *Add Funnel to policy* alone is
     not enough: it covers tailnet members, not tagged machines.

   In the JSON editor, the same is `"tagOwners": {"tag:fgv-staging": ["autogroup:admin"]}` and
   `"nodeAttrs": [{"target": ["tag:fgv-staging"], "attr": ["funnel"]}]`.
3. **Keys:** generate an auth key (*Settings → Keys*), **reusable** (all containers use it), with the tag
   `tag:fgv-staging`. Tagged machines don't expire. Put it in `secrets/tailscale.env` as `TS_AUTHKEY=tskey-auth-…`,
   without quotes. It is needed only for the first start; the machines keep their identity in the volumes
   `tailnet_*_state`.
4. `docker compose up -d tailnet-spexify-api tailnet-spexflix-media tailnet-spexgram-media`, then check with
   `docker compose logs tailnet-spexify-api` that it logged in. The names answer 502 until the applications run.
5. Note the full names, e.g. `spexify-api-staging.tail1234.ts.net`. They are `API_HOST` in `fgv-spexify-deploy`'s
   `.env` and `MEDIA_HOST` in `fgv-spexflix-deploy`'s and `fgv-spexgram-deploy`'s.

Funnel's traffic has bandwidth limits that Tailscale does not publish or let you change: enough for audio and a few
testers watching video, not for an audience. Funnel names are public, like DNS-only records, so the API still requires
a Keycloak token or an app password, and media links are signed and expire. If a container fails to log in, it
restarts; its log names the cause, usually a key that is not reusable or lacks the tag, or a tag missing from
`tagOwners`. After fixing it, remove the container's state volume so it logs in afresh. Removing a machine in the
admin console makes it join again under a new name (`-1` appended) if the old one is still taken.

## Edge proxy

On production, `compose.edge.yaml` adds `edge-caddy`, the one reverse proxy for every application on the host. It owns
ports 80 and 443, gets certificates from Let's Encrypt (`ACME_EMAIL`) and reaches each container on the shared
network. Cloudflare is not used there, so audio and video stay out of any CDN.

| Hostname                           | Routes                                                                                 |
|------------------------------------|----------------------------------------------------------------------------------------|
| `KEYCLOAK_HOST`                    | `keycloak-server:8080`: `/auth/realms/*` (except `master`), `/auth/resources/*` and `/auth/robots.txt` for everyone, the rest only from `ADMIN_ALLOWED_IPS` (see *Admin access*) |
| `ANALYTICS_HOST`                   | `umami-server:3000`, only from `ADMIN_ALLOWED_IPS`                                     |
| `<APP>_WEB_HOST`, `<APP>_API_HOST` | `<app>-web:3000` and `<app>-api:8080` for Spexregister (`spexregister-`), Nyuppsättning (`revival-`), Medlemskap (`membership-`), Spexipedia, Spexify, Spexflix, Spexgram and Spexarkivet (`archive-`) |
| `SPEXIPEDIA_WEB_HOST`              | also `/media/*` to `spexipedia-media:80`, GET, HEAD and OPTIONS only (public images, cached long) |
| `SPEXIFY_API_HOST`                 | Subsonic apps (`/rest/*`, requests up to 1 MB), signed links to audio and downloads, streamed unbuffered |
| `SPEXFLIX_MEDIA_HOST`, `SPEXGRAM_MEDIA_HOST` | `spexflix-media:80` and `spexgram-media:80`, GET, HEAD and OPTIONS only; nginx checks the signed addresses |

Requests may be up to 60 MB (tus chunks are at most 50 MB) on the webs of Spexify, Spexflix, Spexgram and Spexarkivet
and on the APIs of Spexify, Spexgram and Spexarkivet. Caddy writes no access log, so Spexarkivet's share link tokens and
Spexgram's signed addresses are never logged. Read `fgv-archive-deploy`, *Share link tokens in access logs*, before
adding one.

On the production host:

1. Point every hostname at the host's public address, and forward only ports 80 and 443 to it (TCP, and UDP 443 for
   HTTP/3). MySQL and every other container publish no ports.
2. Add `compose.edge.yaml` to `COMPOSE_FILE`, and set `ACME_EMAIL`, `ADMIN_ALLOWED_IPS` and the hostnames in `.env`.
   Keycloak uses the same hostnames. A hostname left unset is served only as `<name>.localhost` with Caddy's internal
   certificate, which nothing outside reaches. A host without e.g. Spexgram leaves Spexgram's hostnames out.
3. Run `docker compose up -d edge-caddy` only after `bin/configure-keycloak.sh` and `bin/configure-umami.sh` (see
   *First start*). It answers 502 for an application until that application runs.

### Admin access

Keycloak's admin console and Umami's dashboard answer only addresses in `ADMIN_ALLOWED_IPS`, and everyone else gets
403. On `KEYCLOAK_HOST`, everyone reaches only what logging in to the applications needs: the `fgv` realm's endpoints
(login pages, tokens, keys, the account console) under `/auth/realms/`, and the themes' files under `/auth/resources/`.
The `master` realm, whose users are Keycloak's super admins, the admin console (`/auth/admin`) and everything else,
such as the welcome page at `/auth/`, are admins-only. Requests with `;` in the path are refused, so that `..;` can't
get past these rules. The variable takes addresses or CIDR ranges, separated by spaces, and lets nobody in when unset. The applications
are not affected, because they reach Keycloak and Umami on the shared network. Admins come in one of two ways:

- **Tailscale (recommended):** the host joins the tailnet, and admins' devices reach it there. Put `100.64.0.0/10`,
  Tailscale's address range, in the list. The tailnet's access rules then decide who is an admin.
- **A fixed address:** an admin whose internet connection has a fixed IP address puts that address in the list.

For example, `ADMIN_ALLOWED_IPS="100.64.0.0/10 203.0.113.10"`. Run `docker compose up -d edge-caddy` after changing it.

The check relies on Caddy seeing visitors' real addresses. A port forward on the router and the tailnet both keep
them. Don't add LAN ranges or Docker's ranges (`172.16.0.0/12`). Also publish only `A` records unless Docker's IPv6 is
set up. Without it, Docker's userland proxy forwards IPv6 visitors from the bridge's gateway, a `172.x` address.

#### Tailscale

Use the tailnet that staging already uses (see *Tailnet (staging)*). Set it up once:

1. **Access controls:** add a tag `fgv-production` owned by `autogroup:admin`, and a group `fgv-admins` with the
   admins' logins. Allow only that group to reach the host on port 443, plus 22 if SSH goes over the tailnet too:

   ```json
   "groups":    {"group:fgv-admins": ["alice@example.org"]},
   "tagOwners": {"tag:fgv-production": ["autogroup:admin"]},
   "grants": [
     {"src": ["group:fgv-admins"], "dst": ["tag:fgv-production"], "ip": ["tcp:443", "tcp:22"]}
   ]
   ```

   The policy must not also contain the default rule that allows everything. Otherwise every machine in the tailnet
   reaches the host, staging's Funnel containers included, and `100.64.0.0/10` lets them in.
2. **On the host** (not in a container, so that the tailnet reaches the ports Docker publishes with the visitor's
   address intact):

   ```shell
   curl -fsSL https://tailscale.com/install.sh | sh
   sudo tailscale up --advertise-tags=tag:fgv-production --hostname=fgv-production
   tailscale ip -4                 # the host's tailnet address, e.g. 100.101.102.103
   ```

   A tagged machine doesn't expire, so it stays logged in.
3. **On each admin's computer:** install Tailscale, log in, and make the two admin hostnames resolve to the host's
   tailnet address. Their DNS records point at the public address, so traffic for them would otherwise not use the
   tailnet. In `/etc/hosts`, or `C:\Windows\System32\drivers\etc\hosts`:

   ```
   100.101.102.103 auth.example.org analytics.example.org
   ```

   The certificates are the same, so the browser notices no difference. The admin's ordinary logins to the applications
   also go through the tailnet then, which does no harm. While Tailscale is off, these names don't answer at all, so
   remove the lines on a computer that leaves the group.

The router forwards ports 80 and 443 to this host alone, so every public hostname has to be served here. If other
servers behind the same address ever need those ports too, put a proxy in front that passes TLS through by SNI and
speaks the PROXY protocol, and have Caddy read it (`proxy_protocol` listener wrapper). Without the PROXY protocol,
every visitor would seem to come from that proxy, and `ADMIN_ALLOWED_IPS` would no longer work.

Every application with an MCP server (Spexregister, Nyuppsättning, Spexipedia, Spexify, Spexflix, Spexgram,
Spexarkiv and Medlemskap) needs its `*_API_HOST` to reach `/api/mcp` and `/.well-known/oauth-protected-resource/*` on its API, since
MCP clients run on the user's machine; Keycloak puts `https://<API_HOST>/api/mcp` in their tokens as audience.
