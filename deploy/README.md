# Dreamhost deploy

Publishes the ascendai.us content network to Dreamhost shared hosting over SFTP.

| Site | URL | Server path |
| --- | --- | --- |
| SmartPicks | https://smartpicks.ascendai.us | `/home/osotek/smartpicks.ascendai.us/` |
| CosmicPicks EN | https://horoscope.ascendai.us | `/home/osotek/horoscope.ascendai.us/` |
| CosmicPicks ES | https://horoscopo.ascendai.us | `/home/osotek/horoscopo.ascendai.us/` |

## One-time setup

**1. Create a deploy key** (on your machine, not the server):

```sh
ssh-keygen -t ed25519 -f ~/.ssh/dreamhost_deploy -C "dreamhost deploy"
ssh-copy-id -i ~/.ssh/dreamhost_deploy.pub osotek@iad1-shared-b7-01.dreamhost.com
```

Key auth replaces the password. The script does not accept passwords at all —
there is no way to feed one to `sftp` non-interactively without it landing in a
process list or a CI log.

**2. Pin the server's host key** so a deploy fails loudly if the host key ever
changes, rather than handing your credentials to whatever answered:

```sh
ssh-keyscan iad1-shared-b7-01.dreamhost.com > deploy/known_hosts
```

## Deploying

```sh
# See exactly what would happen; connects to nothing.
./deploy/deploy.sh --src ~/outputs --dry-run

# Real deploy.
./deploy/deploy.sh --src ~/outputs \
  --key ~/.ssh/dreamhost_deploy \
  --known-hosts deploy/known_hosts

# Just one file.
./deploy/deploy.sh --src ~/outputs --only jackpot.php \
  --key ~/.ssh/dreamhost_deploy --known-hosts deploy/known_hosts
```

`--src` is the folder holding the built files — the "outputs" folder.

## What the manifest does

`sites.conf` maps each build artifact to its destination, and the third column
is what applies the rename:

```
smartpicks_index.html   /home/osotek/smartpicks.ascendai.us   index.html
```

Add a site or a file by adding a line. Nothing else needs to change.

## Safety properties

- **Nothing is uploaded if anything is missing or empty.** All source files are
  checked before the connection opens, so a half-built set of outputs cannot
  replace three live homepages.
- **Uploads are staged, not overwritten in place.** Each file goes up as
  `.upload-tmp.<name>.<timestamp>` and is renamed over the live file only once
  it has fully transferred. Visitors never see a partial page.
- **The previous version is kept.** It is moved to
  `.deploy-backups/<name>.<timestamp>` in the same directory before replacement.
  To roll back, rename it back over the live file.
- **Host keys are always verified.** There is no flag to turn that off.

Backups accumulate; prune `.deploy-backups/` occasionally.

## Deploying from GitHub Actions

`.github/workflows/deploy-dreamhost.yml` runs the same script. It is manual
(`workflow_dispatch`) by default — a push trigger is included but commented out.
Set four repository secrets:

| Secret | Value |
| --- | --- |
| `DREAMHOST_SSH_KEY` | contents of the **private** key (`~/.ssh/dreamhost_deploy`) |
| `DREAMHOST_HOST` | `iad1-shared-b7-01.dreamhost.com` |
| `DREAMHOST_USER` | `osotek` |
| `DREAMHOST_KNOWN_HOSTS` | contents of `deploy/known_hosts` |

The workflow deploys, then requests all three sites and fails the run if any of
them stops returning a healthy status.

## Note on the server name

`iad1-shared-b7-01` is the machine the account currently lives on. Dreamhost
migrates shared accounts between machines occasionally; if a deploy starts
failing to connect, check the current server in the panel and update
`DREAMHOST_HOST`. Using `--host` with the domain name is an alternative that
survives migrations, provided the domain resolves to the same account.
