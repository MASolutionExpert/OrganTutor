# OrganTutor production installer

The installer script `deploy.sh` installs, updates, backs up, and rolls back the full OrganTutor stack on one server. It uses Docker Compose. It writes every step to a log file.

## What the installer does

The install command runs these steps:

1. Checks the server (CPU, memory, disk, ports, DNS).
2. Installs Docker Engine and Docker Compose if they are missing.
3. Creates the working directories and the environment file with new secrets.
4. Copies the project files to `/opt/organ-tutor`.
5. Finds the release to install and downloads the API and web images from the GitHub container registry.
6. Starts PostgreSQL, Redis, and RustFS.
7. Creates the media bucket.
8. Runs the database migrations.
9. Seeds the first tenant and admin user on a new database.
10. Starts the API, the web app, and the Caddy proxy.
11. Checks that the API, the web app, and the public address answer.
12. Writes the summary and the step report.

The update command backs up the database first, downloads the images of the newest release, runs the migrations, restarts the containers, and checks the health. If the health check fails, it goes back to the previous release and keeps the new database data.

## Versions and releases

Every release has a version tag. Stable releases follow semantic versioning (e.g., `v1.0.0`, `v1.0.1`, `v1.0.2`). Pre-releases are tagged with `-prerelease.N` suffix (e.g., `v1.0.1-prerelease.1`).

| Channel      | Tag pattern                    | Meaning                                 |
| ------------ | ------------------------------ | --------------------------------------- |
| `latest`     | `vX.Y.Z`                       | Stable release. Default for production. |
| `prerelease` | `vX.Y.Z-prerelease.N`          | Test release for the next patch.        |

The images live in the GitHub container registry:

```text
ghcr.io/masolutionexpert/organ-tutor-api:<tag>
ghcr.io/masolutionexpert/organ-tutor-web:<tag>
```

The `Release` workflow in GitHub Actions builds the images and publishes the release. The `CI` workflow checks every push to `main`.

## Requirements

- A Linux server with Ubuntu or Debian. The script also supports CentOS/RHEL/Fedora.
- Root rights (sudo).
- A domain name with an `A` record that points to the server.
- Ports 80 and 443 open in the firewall.
- At least 2 CPU cores, 4 GB memory, and 20 GB free disk space.

## Install

```bash
git clone https://github.com/MASolutionExpert/OrganTutor.git organ-tutor
cd organ-tutor
sudo ./deploy.sh install --domain app.example.com --email admin@example.com --admin-email admin@example.com
```

The script asks for sudo rights if you do not run it as root.

Use `--dry-run` first to see the steps without changing the server:

```bash
sudo ./deploy.sh install --domain app.example.com --email admin@example.com --dry-run
```

After the install, the script prints the address and the path of the file with the first admin password:

```text
OrganTutor is ready: https://app.example.com
Admin email: admin@example.com
Admin password file: /opt/organ-tutor/INITIAL-CREDENTIALS.txt
```

Log in, change the password, and delete that file.

## Commands

| Command    | What it does                                                    |
| ---------- | --------------------------------------------------------------- |
| `install`  | Install OrganTutor on this server                               |
| `update`   | Update the running installation. It backs up the database first |
| `status`   | Show the containers, the release, and the domain                |
| `logs`     | Show the container logs. It follows the logs by default         |
| `backup`   | Create a database backup                                        |
| `rollback` | Start the previous release again                                |
| `restart`  | Restart the API and web containers                              |
| `doctor`   | Check the server and the installation                           |

Options:

| Option                        | What it does                                               |
| ----------------------------- | ---------------------------------------------------------- |
| `--domain <domain>`           | The domain name                                            |
| `--email <email>`             | The email address for the TLS certificate                  |
| `--release <tag>`             | The release tag to install, for example `v1.0.1`           |
| `--channel <channel>`         | The release channel: `latest` (default) or `prerelease`    |
| `--repo <owner/name>`         | The GitHub repository that holds the releases              |
| `--build-local`               | Build the images on the server instead of downloading them |
| `--admin-email <email>`       | The email address of the first admin user                  |
| `--admin-password <password>` | The password of the first admin user                       |
| `--skip-backup`               | Do not back up the database before an update               |
| `--skip-dns-check`            | Do not check the domain against the server IP              |
| `--no-follow`                 | Do not follow the logs                                     |
| `--dry-run`                   | Show the steps without changing the server                 |
| `--verbose`                   | Write the debug lines to the log                           |

## Log files

Every run writes a log file. The path is at the top and the bottom of the terminal output.

| Path                                                | What it holds                                                         |
| --------------------------------------------------- | --------------------------------------------------------------------- |
| `/var/log/organ-tutor/install-<time>.log`           | The full log of one install run                                       |
| `/var/log/organ-tutor/update-<time>.log`            | The full log of one update run                                        |
| `/var/log/organ-tutor/latest.log`                   | A link to the log of the last run                                     |
| `/var/log/organ-tutor/<command>-<time>-report.json` | The step list with the result and the duration of each step           |
| `/var/log/organ-tutor/failures.log`                 | One line for each failed run with the failed command and the log file |
| `/var/log/organ-tutor/history.log`                  | One line for each finished run                                        |

The log file has one line per event. Each line has the time, the level, and the message.

```text
2026-12-13T18:13:29Z [INFO ] STEP START: database-migrate
2026-12-13T18:13:29Z [RUN  ] compose run --rm --no-deps api migrate
2026-12-13T18:13:30Z [INFO ] STEP DONE: database-migrate (1s)
```

When a step fails, the script writes the failed command, the line number, and the call stack. It then writes the container states and the last 40 lines of the API, web, and proxy logs into the same log file. The run stops at that point. The script never removes data when a step fails.

## Update

The update command downloads the release archive from GitHub, extracts it to a staging directory, and runs the installer from there. No `git pull` is required on the server.

```bash
cd /opt/organ-tutor
sudo ./deploy.sh update
```

The script reads the newest stable release from GitHub, downloads its images, and installs it. Use `--channel prerelease` to install the newest test release, or `--release v1.0.1` to install one exact release.

The update keeps the old release images. The rollback uses them.

## Backup and rollback

```bash
sudo ./deploy.sh backup
sudo ./deploy.sh rollback
```

Backups live in `/var/backups/organ-tutor`. The script keeps the last 14 database dumps. Each backup has a `pg_dump` file and a copy of the environment file.

The rollback starts the previous release. It does not restore the database, because the new database data stays valid after a migration. Restore the database by hand only when you need the old data:

```bash
gunzip -c /var/backups/organ-tutor/db-<time>.sql.gz | docker compose --project-name organ-tutor --project-directory /opt/organ-tutor --env-file /opt/organ-tutor/.env.production -f /opt/organ-tutor/docker-compose.prod.yml exec -T db psql -U postgres -d organ_tutor
```

## Files on the server

| Path                                       | What it holds                                             |
| ------------------------------------------ | --------------------------------------------------------- |
| `/opt/organ-tutor`                         | The project files and the Docker Compose file             |
| `/opt/organ-tutor/.env.production`         | The secrets and the settings. Only root can read it       |
| `/opt/organ-tutor/INITIAL-CREDENTIALS.txt` | The first admin password. Delete it after the first login |
| `/var/log/organ-tutor`                     | The log files                                             |
| `/var/backups/organ-tutor`                 | The database backups                                      |

## Common errors

| Message in the log                                    | The cause                                               | The fix                                                                   |
| ----------------------------------------------------- | ------------------------------------------------------- | ------------------------------------------------------------------------- |
| `domain ... points to ... This server has the IP ...` | The DNS record does not point to this server            | Fix the `A` record or use `--skip-dns-check`                              |
| `the public address https://... did not become ready` | The certificate did not start or the firewall is closed | Open ports 80 and 443 and read the Caddy logs                             |
| `Port 80 is already in use by another program`        | Another proxy runs on the server                        | Stop that program or change the ports                                     |
| `the database did not become ready`                   | The database container failed                           | Read `docker compose -f /opt/organ-tutor/docker-compose.prod.yml logs db` |
| `the media bucket did not become ready`               | RustFS failed or the bucket script failed               | Read the `bucket-init` logs                                               |
| `SEED_ADMIN_PASSWORD is missing`                      | The environment file has no admin password              | Run the install again with `--admin-password`                             |

## Manual tools

The installer uses these commands. You can run them by hand.

```bash
cd /opt/organ-tutor
docker compose --project-name organ-tutor --env-file .env.production -f docker-compose.prod.yml ps
docker compose --project-name organ-tutor --env-file .env.production -f docker-compose.prod.yml logs --tail=100 api
docker compose --project-name organ-tutor --env-file .env.production -f docker-compose.prod.yml run --rm --no-deps api migrate
```

[docs/deployment.md](deployment.md) has the manual guide for a custom setup. It uses AWS ECR, an external S3 bucket, and a separate database. Use that guide when you need object storage or a database outside the server.

## Automation with GitHub Actions

The `Deploy to production` workflow (`.github/workflows/deploy-production.yml`) runs on every published release. It downloads the release archive, copies it to the server via SCP, and runs `deploy.sh update` from the staging directory.

Required secrets in the GitHub repository settings:

| Secret            | Description                                          |
| ----------------- | ---------------------------------------------------- |
| `DEPLOY_HOST`     | Server hostname or IP address                        |
| `DEPLOY_USER`     | SSH user with sudo rights                            |
| `DEPLOY_SSH_KEY`  | Private SSH key for the deploy user                  |
| `DEPLOY_PATH`     | Deployment directory on the server (default: `/opt/organ-tutor`) |

The workflow skips pre-release tags automatically. To deploy a specific tag, use the workflow dispatch input `release`.