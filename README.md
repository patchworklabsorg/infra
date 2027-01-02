# infra

Declarative infrastructure for Patchwork Labs: every Patchwork host, the NixOS modules for Patchwork services, the Ansible for the Windows hosts and AD, and their secrets.

## Layout

| Path | Contents |
|---|---|
| `flake.nix` | Hosts, exported modules, deploy-rs nodes, checks. |
| `hosts/<name>/` | One directory per lab host. |
| `hosts/proxmox-vm.nix` | Hardware and disk layout shared by every VM. |
| `hosts/installer.nix` | The installer ISO: NixOS minimal with the admin SSH keys on root. |
| `bin/install-host` | Plans and applies the VM, reads its address, runs nixos-anywhere. |
| `bin/new-quilt-staging-secrets` | Writes the two Quilt staging secrets with a new random password and `SECRET_KEY_BASE`. Prints no value. |
| `bin/new-krater-secrets` | Writes the two secrets of Krater staging or production with a new random database password and keys. Prints no value. |
| `hosts/central-db-schema.nix` | Apps and shared schemas of the central databases. |
| `hosts/alastor/` | Modules that `jaspermayone/infra` imports for alastor. |
| `modules/common/` | Accounts, SSH, sudo, Tailscale, Nix. Every host imports it. `keys.nix` holds the SSH keys. |
| `modules/ad-join/` | Joins the host to `patchwork.internal` with sssd. `modules/common` imports it. |
| `modules/auto-upgrade/` | Switches the host to each new commit on `main`. `modules/common` imports it. |
| `modules/central-db/` | One central PostgreSQL cluster and its access model. |
| `modules/weave/` | The Weave service module. |
| `modules/quilt/` | The Quilt service module. |
| `modules/krater/` | The Krater service module (portal, worker, screenshot storage; Krater Compute off by default). Exported as `nixosModules.krater`. |
| `modules/emojibot/` | The Emojibot package and service module. |
| `modules/stash/` | The Stash service module (web, worker, archived files on a host directory). |
| `hosts/hank/stash.nix` | Stash production and staging on hank: instance settings and secrets. |
| `bin/new-stash-secrets` | Writes the two secrets of Stash staging or production with a new random database password and `SECRET_KEY_BASE`. Prints no value. |
| `modules/selvage/` | The Selvage service module (web and worker, production and an optional staging instance). |
| `hosts/twill/selvage.nix` | Selvage production and staging on twill: instance settings and secrets. |
| `bin/new-selvage-secrets` | Writes Selvage's restricted database password and env file, for `staging` or `production`. Reads the existing central password with your age identity. Prints no value. |
| `bin/new-stash-krater-events-secret` | Writes the secret that signs Stash's events to Krater, for staging or production. Prints no value. |
| `bin/set-env-secret` | Sets keys in an agenix env file, for example a Weave client id and secret. Asks for each value with the echo off. Prints no value. |
| `hosts/weft/krater.nix` | Krater staging and production on weft: instance settings and secrets. `hosts/weft/krater-production.nix` is production's switch. |
| `tests/` | NixOS VM tests. |
| `secrets/` | agenix secrets. `secrets.nix` lists the recipients of each file. |
| `ansible/` | Ansible for the Windows hosts and AD: `windows.yml`, `ad.yml`. See `ansible/README.md`. |
| `terraform/workspace/` | Terraform for Google Workspace: org units, groups, group settings. See `terraform/workspace/README.md`. |
| `ansible/vault/` | Git submodule `patchworklabsorg/infra-vault` (private): the Ansible vault. |
| `ad/` | The AD structure: `org.json` and `converge.ps1`. See `ad/README.md`. |
| `terraform/` | Terraform roots for resources that an API manages. See `terraform/README.md`. |
| `workspace/` | GAM script that sets up Google Workspace. |
| `exchange/` | Script for the shared `patchworklabs.org` addresses in Microsoft 365. See `exchange/README.md`. |
| `terraform/github/` | Terraform for the `patchworklabsorg` GitHub org: repos, teams, members, rulesets. See `terraform/github/README.md`. |
| `terraform/proxmox/` | Terraform root for the Patchwork NixOS VMs on pve01. See `terraform/proxmox/README.md`. |

## Hosts

The lab hosts below are NixOS VMs on pve01, VLAN 90 (`patchwork.internal`). alastor is the only public edge. It terminates TLS and proxies to the lab hosts over the tailnet.

| Host | VMID | Address | Memory | Runs |
|---|---|---|---|---|
| `warp` | 356 | 10.90.3.56 | 2 GB | Misc: redirects and other shared things, and Emojibot, which has Selvage's Slack session. No Docker. nginx on `tailscale0:80` for alastor. Writes partner compute's busy times for weft (`10.90.3.56:8090`, weft only), because Krater's admins must not have that login. |
| `skein` | 355 | 10.90.3.55 | 4 GB | `patchwork_central`, prod. Tailnet only. |
| `seam` | 357 | 10.90.3.57 | 2 GB | `patchwork_central_restricted`, prod. Tailnet only. |
| `hem` | 358 | 10.90.3.58 | 2 GB | Both staging clusters: central on 5432, restricted on 5433. Quilt staging uses the restricted one. Selvage staging uses both. |
| `batting` | 360 | 10.90.3.60 | 4 GB | Quilt prod + staging. nginx on `tailscale0:80` for alastor. |
| `weft` | 361 | 10.90.3.61 | 4 GB | Krater staging, and Krater production (off until its switch). nginx on `tailscale0:80` for alastor. |
| `hank` | 362 | 10.90.3.62 | 6 GB | Stash prod + staging. 80 GB disk for the archived files. nginx on `tailscale0:80` for alastor. |
| `twill` | 363 | 10.90.3.63 | 3 GB | Selvage prod + staging. nginx on `tailscale0:80` for alastor, Selvage's public paths only. |

The Windows hosts are managed by Ansible (`ansible/`):

| Host | VMID | Address | Runs |
|---|---|---|---|
| `loom` | 310 | 10.90.3.10 | DC, PDC emulator, DNS, DHCP |
| `spindle` | 311 | 10.90.3.11 | DC, DNS |
| `bobbin` | 312 | 10.90.3.12 | Issuing CA |
| `shuttle` | 314 | 10.90.3.14 | NPS / RADIUS |

hem, batting and weft are built (2026-10-21 and 2026-10-22). weft has 4 GB and a 500 GB disk, because Krater builds its image on the host and runs SeaweedFS.

```mermaid
flowchart LR
  internet((Internet)) --> alastor["alastor (Traefik, TLS, Weave)"]
  alastor -- "tailnet, HTTP :80" --> warp["warp: misc"]
  alastor -- "tailnet, HTTP :80" --> batting["batting: Quilt"]
  alastor -- "tailnet, HTTP :80" --> weft["weft: Krater staging"]
  alastor -- "tailnet, HTTP :80" --> hank["hank: Stash"]
  batting -- "tailnet :5432" --> seam["seam: patchwork_central_restricted"]
  batting -. "staging :5433" .-> hem["hem: :5432 / :5433"]
  weft -. "staging :5432" .-> hem
  hank -- "tailnet :5432" --> skein["skein: patchwork_central"]
  hank -. "staging :5432" .-> hem
  alastor -- "tailnet, HTTP :80" --> twill["twill: Selvage"]
  twill -- "tailnet :5432" --> skein
  twill -- "tailnet :5432" --> seam
```

## Login

Every host joins the `patchwork.internal` AD forest (`modules/ad-join`), with the same rules as `roles/linux_ad_join` in the `jaspermayone/infra` Ansible:

- Members of `lnx-<host>-users` log in with an SSH key from their `altSecurityIdentities` (`SSHKey:<key>`). Passwords do not work over SSH.
- Members of `lnx-<host>-admins` get sudo with their AD password.
- The local accounts in `modules/common` are the break-glass way in.

Staff reach the lab over the thimble VPN or over Tailscale. thimble has WireGuard (one key per device) and, after the rollout in `ansible/README.md` ("VPN"), IKEv2 with AD login: NPS on shuttle checks the password and the `vpn-users` group. Use the daily account. Admin accounts in Protected Users cannot log in to the VPN.

Before a host is installed:

1. Add the host to `hosts` in `flake.nix`. Then create `lnx-<host>-users` and `lnx-<host>-admins` in AD: `cd ansible && ansible-playbook ad.yml -t host-groups`. The play reads the host names from the flake. If a group does not resolve, every AD login fails.
2. The same run adds the host's A record in AD DNS, from `patchwork.lanAddress` in its config (`ad.yml -t host-dns` runs only that part). sssd does not update DNS.
3. After the install, add the host key to `secrets/ad-join.age` and run `agenix -r`. `ad-join.service` then joins on the next boot or deploy.

loom and spindle must run. They are the DNS servers, the KDCs and the time source of every host.

## Login banners

The lab hosts show a sewing-theme banner, in the style of thimble's. One banner shows before the SSH login. One shows after it. `modules/banner` makes both.

The banner is on by default. `flake.nix` adds the module to every host in `hosts`, so a new host gets it with no change. alastor does not get it, because `modules/banner` is not in `nixosModules`.

Give a new host its role in `hosts/<host>/configuration.nix`. Without a role, the banners show only the host name.

```nix
patchwork.banner.role = "app host"; # short, lower case
```

To turn the banner off for a host, set `patchwork.banner.enable = false;`.

The host name comes from `networking.hostName`. The option `patchwork.banner.art` replaces the art after login. Check the result with `nix eval --raw .#nixosConfigurations.<host>.config.users.motd`. The check `banner` tests the seam banner and the default.

## Deploys from main

The lab hosts follow `main` of this repo. Every 5 minutes, `patchwork-upgrade.timer` reads the head of `main`. If the host runs another revision and CI (`.github/workflows/ci.yml`) passed on that commit, the host builds the commit and switches to it (`modules/auto-upgrade`). So a merged PR reaches every lab host a few minutes after CI passes. A red `main` stops every host. alastor is not a lab host. It follows `jaspermayone/infra` (see "Weave on alastor").

Krater staging also follows `main` of `patchworklabsorg/krater`. `krater-follow.timer` on weft reads the head of `main` every 5 minutes. When all of the commit's GitHub checks passed, it builds the commit and restarts Krater staging. Krater production follows the `production` branch in the same way (`krater-prod-follow.timer`). To ship, a Krater admin moves that branch to a commit of `main`.

```mermaid
flowchart LR
  pr["PR merged to infra main"] --> ici["infra CI passes"]
  ici --> up["patchwork-upgrade.timer on each lab host"]
  up -- "nixos-rebuild switch --flake github:patchworklabsorg/infra/<sha>" --> host["lab host"]
  kpr["PR merged to krater main"] --> ci["krater CI passes"]
  ci --> follow["krater-follow.timer on weft"]
  follow -- "source-rev, krater-build, restart krater-web" --> staging["krater-staging.patchworklabs.org"]
```

Both timers pull from GitHub. GitHub needs no key and no way in to the lab.

| Item | Infra | Krater staging |
|---|---|---|
| Log | `journalctl -u patchwork-upgrade` | `journalctl -u krater-follow` |
| Hold a host on another commit | `sudo touch /var/lib/patchwork-upgrade/hold` | `sudo touch /var/lib/krater/follow-hold` |
| A commit that fails | 3 tries, then it waits for a new commit (`/var/lib/patchwork-upgrade/failed-rev`) | 3 tries, then it waits for a new commit (`/var/lib/krater/follow-failed-rev`). After a failed build or start, the old version runs again. |

Remove the `failed-rev` file to try a commit again. A manual `deploy .#<host>` still works, but the next run switches the host back to `main`. Create the hold file first to keep a branch on a host. Remove the hold file when you are done.

## Install a host

The installer ISO has the admin SSH keys on root. Nobody types in the Proxmox console. The keys come from `modules/common/keys.nix`, the same file the host accounts use.

1. Build the ISO: `nix build .#installer-iso -o result-installer`. The build needs an x86_64-linux builder. On macOS, use a Linux builder in `/etc/nix/machines`, or pass `--builders 'ssh-ng://<user>@<linux-host> x86_64-linux'`. You can also run the command on a Linux host.
2. Create or update the VM: `cd terraform/proxmox && ./tf apply`. Terraform uploads the ISO and boots the VM from it. The guest agent reports the DHCP address.
3. Read the address: `./tf output ipv4_addresses`. If the list is empty, wait one minute, run `./tf refresh`, and read again.
4. Install: `nixos-anywhere --flake .#<host> --build-on remote --target-host root@<ip>`.
5. Add the host key to `secrets/ad-join.age`. See "Login".

`bin/install-host <host>` runs steps 2 to 4. It stops if the plan deletes a resource.

## Central databases

See the header of `modules/central-db/default.nix` for the full model. In short:

- Each app gets a login role and a schema with the same name. The app owns the schema and runs its own migrations there.
- A shared schema (for example `people`) has one owner app. Other apps get `<schema>_read` or `<schema>_write` through `hosts/central-db-schema.nix`.
- Nobody can create objects in `public`. Nobody can connect to a database without a grant.
- The restricted database is a separate cluster on a separate VM.

To add an app, edit `hosts/central-db-schema.nix`, add its password secrets, and deploy the DB hosts.

## How the repos connect

This repo is public. Nothing here depends on `jaspermayone/infra`, which is private, so every org admin can build this repo.

```mermaid
flowchart LR
  pinfra["patchworklabsorg/infra (this repo)"]
  jinfra["jaspermayone/infra (private)"]
  pinfra -- "nixosModules.weave-alastor, edge-alastor" --> jinfra
  jinfra -- "deploy-rs" --> alastor
  pinfra -- "deploy-rs" --> lab["warp, skein, seam, hem"]
```

| Repo | Owns |
|---|---|
| `patchworklabsorg/infra` | Every Patchwork host, Patchwork services and their secrets. |
| `patchworklabsorg/core` | Archived. It held the Core VM, which was never built; `warp` does that job. |
| `patchworklabsorg/dns` | Patchwork DNS. |
| `patchworklabsorg/infra-vault` | Private. The Ansible vault, as the submodule `ansible/vault`. |
| `jaspermayone/infra` | Jasper's hosts (alastor and others) and the lab's physical layer. It imports Patchwork services from this repo as the flake input `patchwork-infra`. |

## Weave on alastor

alastor is Jasper's VPS. `jaspermayone/infra` owns the host. This repo owns everything about Weave on it: the module, the instance settings, the CI deploy key, the Traefik routes and the secrets.

To change Weave on alastor:

1. Merge the change here.
2. In `jaspermayone/infra`, run `nix flake update patchwork-infra`.
3. Deploy alastor from `jaspermayone/infra` (`deploy .#alastor`).

alastor does not upgrade itself. It uses the revision in that repo's `flake.lock`, so a merge here does nothing on alastor until steps 2 and 3.

## Krater on weft

Krater staging and production run on weft. `hosts/weft/krater-production.nix` is production's switch. weft is its own VM, so the people who run Krater cannot read the other apps' secrets. alastor routes `krater-staging.patchworklabs.org` and `krater-staging-storage.patchworklabs.org` to nginx on weft over the tailnet (`nixosModules.edge-alastor`).

Krater has no registry image. `krater-build` fetches one commit of `patchworklabsorg/krater` and builds it on weft with the repo's own Dockerfile. A deploy writes the commit to `/var/lib/krater/source-rev`, then runs `systemctl start krater-build` (the running site keeps serving) and `systemctl restart krater-web`. Under blue/green (staging and production), the old site and the old `krater-worker` keep running until the new release is healthy. Production is the same with `krater-prod` in place of `krater` (`/var/lib/krater-prod/source-rev`, `krater-prod-build`, `krater-prod-web`). So Krater releases do not need a change here. Only the module and its settings do. Staging does this by itself for each commit on Krater's `main` (`krater-follow`, see "Deploys from main").

Staging deploys itself. The `Deploy` workflow in `patchworklabsorg/krater` runs after `CI` passes on `main`. It joins the tailnet as `tag:ci-krater` (an ephemeral node, OAuth client in the krater repo secrets), then sends the commit over sshd on weft port 2222 as `krater-deploy`. The key may run only the deploy command, which does the three steps above and puts the old commit back if the build fails. The public key is in `hosts/weft/krater.nix`. `tag:ci-krater` reaches `tag:patchwork-krater:2222` and nothing else (`jaspermayone/infra` `tailscale/policy.hujson`). Production has no CI deploy yet.

`krater-web` requires `krater-build`, so a deploy that turns an instance on waits for its first build (minutes; `TimeoutStartSec` is 45 minutes). Run the build by hand first, or deploy with `--magic-rollback false` and a long `--activation-timeout`.

Krater staging also runs the gateway for shells in running jobs (`krater-gateway`, `shellGateway.enable`; Krater's `docs/compute/shell.md`). It comes from the release the portal serves, has no settings or secrets of Krater's, and listens on `127.0.0.1:3014`. nginx on weft sends it exactly `/shell/v1/connect` and `/runner/v1/shell` on the portal's own name, with WebSocket upgrades. So it needs no DNS record and no route on alastor. It calls the portal through that same nginx, which is why it runs on the host network. Each new release restarts it: open shells end, and their jobs go on. Shells stay off until a partner machine runs agent 1.8.0 and passed its escape test with a shell, its site has `"shells": true` in the partner sites file, and an admin ticks "Shells in running jobs" on `/admin/compute`. Production has no gateway yet.

Krater staging's database is its schema `krater` in `patchwork_central` on hem (port 5432), like the other central apps. The module runs no Postgres of its own. weft reaches hem over the tailnet (`tag:patchwork-krater` to hem:5432). Sign-in is Weave staging.

Before Krater staging runs: `bin/new-krater-secrets staging` (writes `krater-staging-env.age` and `central-staging-krater.age`), hem deployed with Krater's role password, Krater's app in Weave staging (client id in `hosts/weft/krater.nix`, client secret and Slack values in `krater-staging-env.age`), and DNS for its two hostnames (`krater-staging`, `krater-staging-storage`, proxied to alastor). Krater's compute stays off, so no Vast key is needed. Krater's `docs/dev/production.md` has the full checklist.

To set production up again, for example on a new database host, keep this order:

1. Fill in the empty keys of `krater-env.age` (`bin/new-krater-secrets production` makes the file). Krater does not start while one is empty.
2. Give `tag:patchwork-krater` port 5432 of the database host in `jaspermayone/infra` `tailscale/policy.hujson`.
3. Deploy the database host, so that Krater's role gets its password.
4. Deploy weft, then run `systemctl start krater-prod-build` by hand.
5. Add DNS for `krater` and `krater-storage`, proxied to alastor.
6. Bump `patchwork-infra` in `jaspermayone/infra` and deploy alastor for the routes.

## Stash events to Krater

Stash (hank) sends signed events to Krater (weft) when an archive or a follow changes. The contract is `docs/api.md` in `patchworklabsorg/stash`, "Events". Staging and production are on, each with its own secret, client id and URL.

The events go to the public name of Krater (`POST /stash/events`), through alastor. The signature is the only access check on that path.

| Item | Staging | Production |
|---|---|---|
| Secret (recipients: jsp, hank, weft) | `secrets/stash-krater-events-staging.age` | `secrets/stash-krater-events.age` |
| Stash, web and worker (`hosts/hank/stash.nix`) | `staging.extraEnvironmentFiles`, and the `EVENTS_*` lines of `staging.extraEnv` | `extraEnvironmentFiles`, and the `EVENTS_*` lines of `extraEnv` |
| Krater, portal only (`hosts/weft/krater.nix`) | `webEnvironmentFiles` of `krater` | `webEnvironmentFiles` of `krater-production` |

Each secret file holds one value under two names: `EVENTS_KRATER_SECRET` for Stash and `KRATER_STASH_EVENTS_SECRET` for Krater.

To check one environment, send an unsigned request to `https://<krater host>/stash/events`:

- `POST` gives 401: Krater has the endpoint and a secret, but this does not show that Stash has the same one. A delivered event does. 404: Krater has no secret, or its version is too old.
- `GET` gives 405: the Krater version has the endpoint. 404: the version is too old.

The state of each event is on `/admin/events` in Stash. When a delivery fails, Stash tries again for about 23 hours, then it gives up.

To turn the events of one environment off, delete its three `EVENTS_*` lines in `hosts/hank/stash.nix` and the checks for them in `tests/krater-weft.nix`, and merge. Stash then makes no new events, and Krater learns of changes from its poll.

To rotate a secret, delete its `.age` file, run `nix develop -c bin/new-stash-krater-events-secret staging` (or `production`), and merge. hank and weft switch at different times. Krater refuses the events between the two, and Stash tries them again.

A change to the Stash side restarts Stash web and worker. The start pulls the newest `stash:main` image and runs its migrations, and the captures that run stop. A new secret also replaces the Krater portal with no gap and restarts its worker.

## Quilt on batting

[Quilt](https://github.com/patchworklabsorg/quilt) runs on batting as two Docker containers, like Weave. `hosts/batting/quilt.nix` is the instance. `modules/quilt` is the service module. nginx on batting fronts the ports, and alastor routes `quilt.patchworklabs.org` and `quilt-staging.patchworklabs.org` to batting (`nixosModules.edge-alastor`). The contract with the app is `docs/deploy.md` in the quilt repo.

| Item | Value |
|---|---|
| URL | `https://quilt.patchworklabs.org` |
| Units | `quilt-web` (`./bin/rails server` on `127.0.0.1:3005`, migrates on start) and `quilt-worker` (`bundle exec good_job start`) |
| Image | `ghcr.io/patchworklabsorg/quilt:main` (option `image`). Pin it to `:<sha>` for a known build. |
| Database | `patchwork_central_restricted` on seam, role and schema `quilt`, over the tailnet |
| Secrets | `quilt-env.age`, `quilt-ghcr-token.age` (batting), `restricted-prod-quilt.age` (seam) |

```mermaid
flowchart LR
  internet((Internet)) --> traefik["alastor: Traefik"]
  traefik -- "tailnet :80" --> nginx["batting: nginx"]
  nginx -- "127.0.0.1:3005" --> web[quilt-web]
  worker[quilt-worker] -- "waits for /up" --> web
  web -- "tailnet :5432" --> seam["seam: patchwork_central_restricted, schema quilt"]
  worker -- "tailnet :5432" --> seam
```

Both containers use the host network, so they reach `seam.wildebeest-stargazer.ts.net` through batting's Tailscale (`tag:patchwork-quilt`). The worker waits until `GET /up` on the web server answers. The web server answers only after the migrations ran.

`RESTRICTED_DATABASE_URL` in `quilt-env.age` holds the database password. It must be the same password as in `restricted-prod-quilt.age`, which seam sets on the role `quilt`.

To deploy a new `main` image, run `sudo systemctl restart quilt-web` on batting. That restarts the worker too. To change the module, follow the same steps as for Weave above.

## Quilt staging

Quilt staging is a second instance on batting, next to production. It uses the Mercury sandbox, Weave staging and the restricted staging cluster on hem. It can never move real money: with `RAILS_ENV=staging`, Quilt refuses to boot unless `MERCURY_API_BASE` is the sandbox URL (patchworklabsorg/quilt#35). The option is `staging` in `modules/quilt`. `hosts/batting/quilt.nix` turns it on.

| Item | Production | Staging |
|---|---|---|
| URL | `https://quilt.patchworklabs.org` | `https://quilt-staging.patchworklabs.org` (router `quilt-staging`) |
| Units | `quilt-web`, `quilt-worker` | `quilt-staging-web`, `quilt-staging-worker` |
| Port | `127.0.0.1:3005` | `127.0.0.1:3006` |
| `RAILS_ENV` | `production` | `staging` |
| Image | `ghcr.io/patchworklabsorg/quilt:main` (option `image`) | `ghcr.io/patchworklabsorg/quilt:main` (option `staging.image`) |
| Mercury | `https://api.mercury.com/api/v1/`, live tokens | `https://api-sandbox.mercury.com/api/v1/` (set in Nix), sandbox tokens |
| Weave | Weave production | `https://weave-staging.patchworklabs.org` (set in Nix), a Weave staging app |
| Database | seam:5432, `patchwork_central_restricted` | hem:5433, `patchwork_central_restricted` (the restricted staging cluster) |
| Env file | `quilt-env.age` | `quilt-staging-env.age` |
| Role password | `restricted-prod-quilt.age` (seam) | `restricted-staging-quilt.age` (hem) |
| Registry token | `quilt-ghcr-token.age` | The same file |

```mermaid
flowchart LR
  internet((Internet)) --> traefik["alastor: Traefik"]
  traefik -- "tailnet :80" --> nginx["batting: nginx"]
  nginx -- "127.0.0.1:3006" --> web[quilt-staging-web]
  worker[quilt-staging-worker] -- "waits for /up" --> web
  web -- "tailnet :5433" --> hem["hem: restricted-staging container, schema quilt"]
  worker -- "tailnet :5433" --> hem
  worker -- sandbox only --> mercury["api-sandbox.mercury.com"]
  web -- OIDC --> weave["weave-staging.patchworklabs.org"]
```

`MERCURY_API_BASE` and `WEAVE_ISSUER` are in `staging.extraEnv`, not in the env file. `extraEnv` overrides the env file, so a value in the env file cannot point staging at the live Mercury API.

The database URL in `quilt-staging-env.age`:

```text
RESTRICTED_DATABASE_URL=postgres://quilt:<password>@hem.wildebeest-stargazer.ts.net:5433/patchwork_central_restricted?sslmode=disable
```

`<password>` must be the value in `restricted-staging-quilt.age`. hem decrypts that file to `/run/central-db-passwords/patchwork_central_restricted/quilt` and binds the directory into the `restricted-staging` container, where `central-db-setup` sets the password on the role `quilt`. `hosts/hem/configuration.nix` explains why hem does not use `/run/agenix` for this. hem has no server TLS. Tailscale encrypts the path, so the URL uses `sslmode=disable`.

To deploy a new `main` image to staging, run `sudo systemctl restart quilt-staging-web` on batting. That restarts the staging worker too.

### Go live

Do the steps in this order.

1. Merge patchworklabsorg/quilt#35. Wait until `image.yml` pushes `ghcr.io/patchworklabsorg/quilt:main`. An older image has no `staging` environment and does not boot.
2. Free 2 GiB of memory on pve01. Make sure that VMID 358 and `10.90.3.58` are free.
3. Prepare AD for hem. Run `cd ansible && ansible-playbook ad.yml -t host-groups`. Add the A record for hem in AD DNS. See "Login".
4. Create the VM: `cd terraform/proxmox && ./tf apply -target='proxmox_virtual_environment_vm.nixos["hem"]'`. Read the address with `./tf output ipv4_addresses`.
5. Install hem: `nixos-anywhere --flake .#hem --build-on remote --target-host root@<ip>`.
6. Join hem to the tailnet. Make sure that the tailnet policy lets batting (`tag:patchwork-quilt`) reach `hem:5433`.
7. Get the host key: `ssh-keyscan -t ed25519 10.90.3.58`. Add it as `hem` in `secrets/secrets.nix`. Add `hem` to `restricted-staging-quilt.age` and `ad-join.age`. Remove the TODO.
8. Create the secrets: `nix develop -c bin/new-quilt-staging-secrets`. The script writes `restricted-staging-quilt.age` and `quilt-staging-env.age` with a random password and `SECRET_KEY_BASE`. It leaves the Weave client and the Mercury tokens empty.
9. In Weave staging (`https://weave-staging.patchworklabs.org`), register Quilt as a confidential app:
   - Redirect URI: `https://quilt-staging.patchworklabs.org/auth/callback`.
   - Scopes: `openid profile email roles patches directory introspect`. A superadmin allows `directory` and `introspect`. Quilt asks for `patches` at sign-in once patchworklabsorg/quilt#63 is deployed: without it in the app's scopes, every sign-in fails with `invalid_scope`.
   - App roles: `viewer`, `finance`, `admin`.
10. In the Mercury sandbox dashboard (Settings, API Tokens), create a read-only token. Staging refuses to boot without `MERCURY_API_TOKEN`.
11. Add the values: `cd secrets && agenix -e quilt-staging-env.age`. Set `WEAVE_CLIENT_ID`, `WEAVE_CLIENT_SECRET` and `MERCURY_API_TOKEN`. Keep `QUILT_TOPUPS=off`.
12. Re-key: `cd secrets && agenix -r`. Commit the `.age` files and merge.
13. Deploy hem: `deploy .#hem`. In the container, make sure that `central-db-setup` succeeded and does not log "no password file for quilt": `sudo nixos-container run restricted-staging -- journalctl -u central-db-setup`.
14. From batting, test the connection: `psql "<RESTRICTED_DATABASE_URL>" -c 'SHOW search_path'`. The result must be `quilt`.
15. Merge the DNS record `quilt-staging` (A `129.213.163.213`, proxied): patchworklabsorg/dns#11.
16. Deploy batting (`deploy .#batting`). alastor routes `quilt-staging` to batting (`edge-alastor`).
17. On batting, check `systemctl status quilt-staging-web quilt-staging-worker` and `curl -i http://127.0.0.1:3006/up`. Then sign in at `https://quilt-staging.patchworklabs.org`.

To test top-ups on staging, add a sandbox `MERCURY_WRITE_TOKEN` with batting's public IP on its allowlist, and set `QUILT_TOPUPS` to `approval_only`.

## Selvage on twill

[Selvage](https://github.com/patchworklabsorg/selvage), the Patchwork Slack bot, runs on twill as two Docker containers, like Stash on hank. `hosts/twill/selvage.nix` is the instance. `modules/selvage` is the service module. The staging instance is in "Selvage staging" below.

| Item | Value |
|---|---|
| URL | `https://selvage.patchworklabs.org` (router `selvage-twill` in `edge-alastor`). nginx on twill passes `POST /slack/*`, `GET /up`, and the moderator web UI under `/admin`, `/auth/`, `/assets/` and `/cable`. The app checks the weave role on every `/admin` request. Every other path is 404. |
| Units | `selvage-web` (`./bin/rails db:migrate` in a one-off container, then `./bin/rails server` on `127.0.0.1:3009`) and `selvage-worker` (`bundle exec good_job start`, on the web container's image) |
| Image | `ghcr.io/patchworklabsorg/selvage:main` (option `image`). Pin it to `:<sha>` for a known build. |
| Databases | `patchwork_central` on skein and `patchwork_central_restricted` on seam. Role and schema `selvage` in each. |
| Secrets | `selvage-env.age`, `selvage-ghcr-token.age` (twill), `central-prod-selvage.age` (skein), `restricted-prod-selvage.age` (seam) |
| Tailnet | `tag:patchwork` and `tag:patchwork-selvage`. The second tag reaches skein:5432 and seam:5432 only. |

```mermaid
flowchart LR
  slack((Slack)) --> traefik["alastor: Traefik"]
  traefik -- "tailnet :80" --> nginx["twill: nginx, /slack/ and /up only"]
  nginx -- "127.0.0.1:3009" --> web[selvage-web]
  worker[selvage-worker] -- "waits for /up" --> web
  web -- "tailnet :5432" --> skein["skein: patchwork_central, schema selvage"]
  web -- "tailnet :5432" --> seam["seam: patchwork_central_restricted, schema selvage"]
  worker --> skein
  worker --> seam
```

The env file has `CENTRAL_DATABASE_URL` and `RESTRICTED_DATABASE_URL`. Their passwords must be the values in `central-prod-selvage.age` and `restricted-prod-selvage.age`. skein and seam set those values on the role `selvage`. The role has no `CREATE` on either database. `selvage-web` runs `db:migrate`, never `db:prepare`, and the migrations must not run `CREATE SCHEMA` or `enable_extension`.

The units do not start while `CENTRAL_DATABASE_URL`, `RESTRICTED_DATABASE_URL`, `SECRET_KEY_BASE`, `SLACK_SIGNING_SECRET` or `SLACK_BOT_TOKEN` is missing or empty in the env file (option `requiredEnv`). An empty signing secret would let anyone sign a Slack request.

To deploy a new `main` image, run `sudo systemctl restart selvage-web` on twill. That restarts the worker too.

### Go live

Do the steps in this order. Steps 5 to 11 are on this repo's branch, before the merge.

1. Merge the tailnet policy change in `jaspermayone/infra` (`tag:patchwork-selvage`, with grants to skein:5432 and seam:5432).
2. Merge the DNS record `selvage` (proxied to alastor) in `patchworklabsorg/dns`.
3. In `patchworklabsorg/selvage`, merge the image workflow and make sure that `image.yml` pushed `ghcr.io/patchworklabsorg/selvage:main`. The migrations must not run `CREATE SCHEMA` or `enable_extension`.
4. Make sure that VMID 363 and `10.90.3.63` are free, and that pve01 has 3 GiB of memory to spare (`terraform/proxmox/README.md`, "Memory warning").
5. Prepare AD for twill: run `.\converge.ps1` (it creates `twill-admins`), then `cd ansible && ansible-playbook ad.yml -t host-groups`. See "Login".
6. Create and install the VM: `bin/install-host twill`.
7. On twill, join the tailnet with both tags: `sudo tailscale up --advertise-tags=tag:patchwork,tag:patchwork-selvage`.
8. Get the host key: `ssh-keyscan -t ed25519 10.90.3.63`. Add it as `twill` in `secrets/secrets.nix`. Add `twill` to `selvage-env.age`, `selvage-ghcr-token.age` and `ad-join.age`. Remove the "not built yet" notes.
9. Write the secrets: `nix develop -c bin/new-selvage-secrets production`. It writes `restricted-prod-selvage.age`, `selvage-env.age` and `selvage-ghcr-token.age`. It decrypts `central-prod-selvage.age` and `quilt-ghcr-token.age` with your age identity (`~/.ssh/id_ed25519`, or `AGE_IDENTITY`).
10. Re-encrypt only `ad-join.age`, so that twill can decrypt it. Do not run `agenix -r`: it re-encrypts every file, and the hash-based restart triggers then restart Stash and Krater with no change.

    ```bash
    cd secrets
    age -d -i ~/.ssh/id_ed25519 ad-join.age | age -e -o ad-join.age.new \
      -R <(nix eval --raw -f secrets.nix '"ad-join.age".publicKeys' --apply 'k: builtins.concatStringsSep "\n" k')
    mv ad-join.age.new ad-join.age
    ```
11. Fill in the Slack and Weave values. Selvage does not start without `SLACK_SIGNING_SECRET` and `SLACK_BOT_TOKEN`: `bin/set-env-secret selvage-env.age SLACK_SIGNING_SECRET SLACK_BOT_TOKEN SLACK_ADMIN_TOKEN WEAVE_CLIENT_ID WEAVE_CLIENT_SECRET SELVAGE_AUDIT_CHANNEL`. Add `SLACK_BROWSER_TOKEN` and `SLACK_BROWSER_COOKIE` the same way when you need them.
12. Commit the `.age` files and `secrets.nix`, and merge after CI passes. The lab hosts follow `main`, so seam creates the role `selvage` with its password, and twill starts Selvage. To do it at once: `deploy .#seam`, then `deploy .#twill`.
13. On seam, make sure that `central-db-setup` succeeded: `journalctl -u central-db-setup`. On twill, check `systemctl status selvage-web selvage-worker` and `curl -i http://127.0.0.1:3009/up`.
14. Route the public name: in `jaspermayone/infra`, run `nix flake update patchwork-infra`, then `deploy .#alastor`.
15. Point the Slack app's request URLs at `https://selvage.patchworklabs.org/slack/events`, `/slack/commands` and `/slack/interactions`.

## Selvage staging

Selvage staging is a second instance on twill, next to production. It serves the staging Slack workspace (the Slack developer sandbox) through its own Slack app. It uses Weave staging and both staging clusters on hem. The option is `staging` in `modules/selvage`. `hosts/twill/selvage.nix` turns it on.

| Item | Production | Staging |
|---|---|---|
| URL | `https://selvage.patchworklabs.org` (router `selvage-twill`) | `https://selvage-staging.patchworklabs.org` (router `selvage-staging-twill`) |
| nginx vhost on twill | `selvage` | `selvage-staging`, from the shared list `selvageLocations` |
| Units | `selvage-web`, `selvage-worker` | `selvage-staging-web`, `selvage-staging-worker` |
| Port | `127.0.0.1:3009` | `127.0.0.1:3010` |
| `RAILS_ENV` | `production` | `staging` |
| Image | `ghcr.io/patchworklabsorg/selvage:main` (option `image`) | The same image (option `staging.image`) |
| Memory | No limit | 512 MB for each container, no swap (option `staging.memory`) |
| Slack | The Patchwork workspace, the production Slack app | The staging workspace, a separate staging Slack app |
| Weave | `https://weave.patchworklabs.org` | `https://weave-staging.patchworklabs.org` (set in Nix), a Weave staging app |
| Central database | skein:5432, `patchwork_central` | hem:5432, `patchwork_central` |
| Restricted database | seam:5432, `patchwork_central_restricted` | hem:5433, `patchwork_central_restricted` |
| Env file | `selvage-env.age` | `selvage-staging-env.age` |
| Role passwords | `central-prod-selvage.age` (skein), `restricted-prod-selvage.age` (seam) | `central-staging-selvage.age`, `restricted-staging-selvage.age` (hem) |
| Registry token | `selvage-ghcr-token.age` | The same file |

```mermaid
flowchart LR
  slack((Staging Slack workspace)) --> traefik["alastor: Traefik"]
  traefik -- "tailnet :80, Host selvage-staging" --> nginx["twill: nginx, vhost selvage-staging"]
  nginx -- "127.0.0.1:3010" --> web[selvage-staging-web]
  worker[selvage-staging-worker] -- "waits for /up" --> web
  web -- "tailnet :5432" --> central["hem: central-staging container, schema selvage"]
  web -- "tailnet :5433" --> restricted["hem: restricted-staging container, schema selvage"]
  worker --> central
  worker --> restricted
  web -- OIDC --> weave["weave-staging.patchworklabs.org"]
```

`WEAVE_ISSUER` and `SELVAGE_HOSTS` are in `staging.extraEnv`, not only in the env file. `extraEnv` overrides the env file, so a value in the env file cannot point staging at production Weave.

The staging units have the same checks as production: they do not start while a key in `requiredEnv` is missing or empty in the staging env file.

Memory: twill has 3 GB and zram swap. Production has no limit, so it keeps the room it has today. Each staging container (web, worker and the one-off migration) runs with `--memory 512m --memory-swap 512m`. Staging can then use at most about 1 GB at a time. If staging needs more, raise `staging.memory` in `hosts/twill/selvage.nix`, and check `free -m` on twill first.

To deploy a new `main` image to staging, run `sudo systemctl restart selvage-staging-web` on twill. That restarts the staging worker too.

### Staging go live

Do "Selvage on twill" first: twill must exist, with its host key in `secrets/secrets.nix`. Then do these steps in this order.

1. In `patchworklabsorg/selvage`, merge the `staging` Rails environment (`config/environments/staging.rb`). Wait until `image.yml` pushes `ghcr.io/patchworklabsorg/selvage:main`. An older image has no `staging` environment and does not boot.
2. In `jaspermayone/infra` `tailscale/policy.hujson`, let `tag:patchwork-selvage` reach `hem:5432` and `hem:5433`. Merge it.
3. Merge the DNS record `selvage-staging` (proxied to alastor) in `patchworklabsorg/dns`.
4. In the staging Slack workspace, create the staging Slack app. Use `config/slack_manifest.yml` of the selvage repo, with each `selvage.patchworklabs.org` changed to `selvage-staging.patchworklabs.org`. Install it in the staging workspace. The workspace is Enterprise Grid, so `admin.*` scopes exist there. Do not add them: production does not have them. See `docs/deploy.md` in the selvage repo.
5. In Weave staging (`https://weave-staging.patchworklabs.org`), register Selvage as a confidential app with the redirect URI `https://selvage-staging.patchworklabs.org/auth/callback` and the same scopes as the production Selvage app.
6. Add `twill` to `selvage-staging-env.age` in `secrets/secrets.nix`, if it is not there yet.
7. Write the secrets: `nix develop -c bin/new-selvage-secrets staging`. It writes `restricted-staging-selvage.age` and `selvage-staging-env.age`. It decrypts `central-staging-selvage.age` with your age identity (`~/.ssh/id_ed25519`, or `AGE_IDENTITY`). To put the staging Slack and Weave values in at once, export them first with a `STAGING_` prefix (`STAGING_SLACK_BOT_TOKEN`, `STAGING_WEAVE_CLIENT_ID`, ...). The script reads only the prefixed names, so production values left in the shell do not leak into staging.
8. Fill in the values that are still missing: `bin/set-env-secret selvage-staging-env.age SLACK_SIGNING_SECRET SLACK_BOT_TOKEN SLACK_ADMIN_TOKEN WEAVE_CLIENT_ID WEAVE_CLIENT_SECRET SELVAGE_AUDIT_CHANNEL`.
9. Commit the `.age` files, and merge after CI passes. hem sets the password of the role `selvage` on 5433, and twill starts Selvage staging. Do not run `agenix -r`: the new files already have their recipients.
10. On hem, make sure that `central-db-setup` does not log "no password file for selvage": `sudo nixos-container run restricted-staging -- journalctl -u central-db-setup -b -n 30`. Read only the lines after the deploy: earlier runs logged that line before the file existed.
11. On twill, check `systemctl status selvage-staging-web selvage-staging-worker` and `curl -i http://127.0.0.1:3010/up`.
12. Route the public name: in `jaspermayone/infra`, run `nix flake update patchwork-infra`, then `deploy .#alastor`.
13. In the staging Slack app, verify the request URL `https://selvage-staging.patchworklabs.org/slack/events`.

## Emojibot on warp

[Emojibot](https://github.com/taciturnaxolotl/emojibot) adds custom emoji to the Patchwork Slack. A member posts an image in #emojibot with the emoji name as the text, and picks a button in the thread. `hosts/warp/emojibot.nix` is the instance. `modules/emojibot` is the service module and the package, which is pinned to one commit. It runs without Docker and has no database.

Slack has no API to add an emoji outside Enterprise, and in our workspace only admins can add one. So the bot uses the browser session that Selvage has in `selvage-env.age`. That session can do all that its account can do. When it ends, the bot and Selvage both stop using it, and a new one must go in both files. Only the people in `admins` and the workspace admins can delete an emoji with the bot.

To set it up, in this order:

1. Get a Slack app. Make a new one from the manifest in the [Emojibot README](https://github.com/taciturnaxolotl/emojibot/blob/69645d618653985f55f3d4eb8936cc70325c78c4/README.md#slack-app-manifest). We use the app `A079D6XTZS7`. Its collaborators can read its signing secret and bot token, and with the signing secret a person can make the bot delete an emoji. When one leaves, remove them, regenerate the signing secret, revoke the tokens, install the app again, and put the new values in `emojibot-env.age`. Its icon is `modules/emojibot/slack-app-icon.svg`.
2. Write the secret: `cd secrets && agenix -e emojibot-env.age`. The keys are in `secrets/secrets.nix`. `SLACK_BOT_USER_TOKEN` is `SLACK_BROWSER_TOKEN` of `selvage-env.age`. `SLACK_COOKIE` is `d=` and then `SLACK_BROWSER_COOKIE`. To make a new session, sign in to Slack in a private browser window as the account that Selvage uses, add an emoji on the "Customize" page, and copy `token` and the `d` cookie from the `emoji.add` request. Close the window, but do not sign out: that ends the session.
3. Commit the `.age` file and merge it. warp starts the bot.
4. In `jaspermayone/infra`, run `nix flake update patchwork-infra` and deploy alastor, for the route.
5. Merge a proxied A record for `emojibot` to alastor in `patchworklabsorg/dns`.
6. In the Slack app, set the request URL of "Event Subscriptions" and of "Interactivity" to `https://emojibot.patchworklabs.org/slack`. Invite the bot to #emojibot.

To check it, run `curl -s 127.0.0.1:3011/health` on warp. This checks the bot token only. No answer means that the bot stops and starts again, for example because Slack refused the bot token: read the log. If uploads fail and the log shows `invalid_auth`, the browser session ended: do step 2 again, for Selvage also.

The log is `journalctl -u emojibot`. `modules/emojibot/package.nix` says how to update the bot.

## Commands

```bash
nix flake check
nix fmt
nix build .#checks.x86_64-linux.central-db   # VM test; needs a Linux builder with kvm
deploy .#<host>                               # deploy-rs over the tailnet
cd secrets && agenix -e <name>.age   # create or edit a secret
cd secrets && agenix -r              # re-key after changing recipients
git submodule update --init ansible/vault    # the Ansible vault (private repo)
cd ansible && ansible-playbook windows.yml   # Windows baseline
cd ansible && ansible-playbook ad.yml -t audit   # AD report, changes nothing
```

## Agent sessions

[Entire](https://entire.com) records Claude Code and Codex sessions in this repo when its CLI is installed, and uploads them on `git push`. From a clone of this repo they go to a private repo.

**If you work from a fork, they go to your fork, and a public fork makes your transcripts public.** To stop the upload, run this once in the clone before you push. It covers every worktree:

```sh
entire configure --checkpoint-push-policy manual
```
