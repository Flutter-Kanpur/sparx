# Self-hosting Judge0 for Sparx

The public `https://ce.judge0.com` has no uptime guarantee: during a live contest it
returned 502 for every submission, which browsers report as `Failed to fetch`. This
folder runs your own Judge0 CE (v1.13.1) behind automatic HTTPS, in one
`docker compose up`.

## What you need

- **A domain you control**, e.g. `judge0.yourclub.in`. A bare IP won't work: Sparx is
  served over HTTPS, and browsers block calls from an HTTPS page to a plain-HTTP
  Judge0 ("mixed content").
- **An x86_64 Linux VPS running Ubuntu 22.04 LTS.** Not ARM: Judge0's image is
  amd64-only. Start with 4 vCPU / 8 GB RAM / 50 GB disk (the image alone is 3.3 GB).
  Pick a region near your users (for India: Mumbai or Bangalore).
- **A VPS that runs nothing else.** The containers are `privileged` and execute code
  written by strangers. Keep no SSH keys, `.env` files, or Supabase service keys on it.

## 1. Switch the VPS to cgroup v1

Judge0 1.13.1's sandbox needs cgroup v1; Ubuntu 22.04 defaults to v2.

```bash
stat -fc %T /sys/fs/cgroup     # cgroup2fs = v2 (change needed), tmpfs = v1 (skip to step 2)
```

```bash
sudo nano /etc/default/grub
# add  systemd.unified_cgroup_hierarchy=0  inside the quotes of GRUB_CMDLINE_LINUX, e.g.
#   GRUB_CMDLINE_LINUX="systemd.unified_cgroup_hierarchy=0"
sudo update-grub && sudo reboot
stat -fc %T /sys/fs/cgroup     # now prints: tmpfs
```

Skipping this is the classic failure: the server starts, but submissions come back
as `Internal Error`.

## 2. Install Docker

```bash
curl -fsSL https://get.docker.com | sudo sh
sudo usermod -aG docker $USER   # log out and back in afterwards
docker compose version          # must work
```

## 3. Point DNS at the VPS

Create an **A record**: `judge0.yourclub.in` → the VPS's public IP. Wait until
`dig +short judge0.yourclub.in` returns it. Allow inbound **80 and 443** in your
provider's firewall: Caddy needs both to get a Let's Encrypt certificate.

```bash
sudo ufw allow OpenSSH && sudo ufw allow 80,443/tcp && sudo ufw enable
```

## 4. Get these files onto the server

```bash
git clone <your-repo-url> sparx && cd sparx/deploy/judge0
```

(or `scp -r deploy/judge0 user@vps:~/`)

## 5. Configure

```bash
cp judge0.conf.example judge0.conf
sed -i "s/^REDIS_PASSWORD=.*/REDIS_PASSWORD=$(openssl rand -hex 24)/"       judge0.conf
sed -i "s/^POSTGRES_PASSWORD=.*/POSTGRES_PASSWORD=$(openssl rand -hex 24)/" judge0.conf
echo "DOMAIN=judge0.yourclub.in" > .env
```

Then open `judge0.conf`, uncomment `COUNT=` and set it to your vCPU count
(`nproc`). `judge0.conf` and `.env` hold secrets and are gitignored.

## 6. Start

```bash
docker compose up -d db redis
sleep 10
docker compose up -d
docker compose logs -f server caddy     # Ctrl-C when "certificate obtained" appears
```

The first start downloads about 3.3 GB.

## 7. Verify

```bash
./smoke-test.sh https://judge0.yourclub.in https://your-sparx-site.vercel.app
```

It checks reachability, the CORS header for your site, one hello-world per language
(Python, C++, Java, JS, C, Dart), and a 20-job burst. It must end with `PASS`. You can
also open `https://judge0.yourclub.in/docs`.

## 8. Point Sparx at it

In Vercel: Project → Settings → Environment Variables → add
`VITE_JUDGE0_URL = https://judge0.yourclub.in` for Production, then **redeploy**. Vite
bakes the value in at build time, so changing it without a rebuild does nothing. For
local dev, put the same line in `.env` at the repo root.

Check it worked: submit a problem on the deployed site and confirm DevTools → Network
shows requests going to your domain, not `ce.judge0.com`.

## Before a contest

Every test case is its own Judge0 job, and compiled languages (C++, Java, Kotlin,
Rust) are **compiled again for each one**. A 20-test submission is 20 compiles. As a
rough estimate, 30 people submitting at once is about 600 jobs; at roughly one second
each on 4 workers that drains in a couple of minutes. Treat these numbers as
estimates and rehearse with a few real people while watching `docker stats`.

Cheap fix for contest day: resize the VPS up (8 vCPU), update `COUNT`, then resize
back afterwards. Most providers support this in a few minutes.

## Operating it

| Task | Command |
|---|---|
| Logs | `docker compose logs --tail=100 -f` |
| Restart | `docker compose restart` (containers also restart on reboot) |
| Upgrade Judge0 | change the two `judge0/judge0:` tags, then `docker compose pull && docker compose up -d` |
| Free disk | Judge0 stores every submission forever. When no contest is running: `docker compose exec db psql -U judge0 -d judge0 -c "TRUNCATE submissions;"` (check the table name with `\dt` first) |

1.13.1 is the latest release as of writing (April 2024). It fixes three critical
vulnerabilities (CVE-2024-28185, CVE-2024-28189, CVE-2024-29021); never run an older
version on a public endpoint.

## Security notes

- The endpoint is public by necessity: the browser calls it directly, so there's no
  secret to hide. Judge0's `AUTHN_TOKEN` would have to ship inside the JS bundle, which
  protects nothing. Anyone who finds the URL can run code on it, within the limits.
- `judge0.conf.example` therefore disables callbacks (server-side requests to a
  submitter-chosen URL), custom compiler options, additional files, synchronous wait,
  and network access, and caps CPU/wall time. Sparx uses none of those.
- Optional: set `ALLOW_ORIGIN` to your site's hostname to stop other websites calling
  it from browsers. It does not stop `curl`. After changing it, re-run the smoke test;
  step 2 fails if the value's format is wrong.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Browser console: *blocked: mixed content* | `VITE_JUDGE0_URL` starts with `http://`. Use the `https://` domain. |
| Caddy can't get a certificate | DNS doesn't point at the VPS yet, or 80/443 are blocked. See `docker compose logs caddy`. |
| Every submission is `Internal Error` | Still on cgroup v2. Redo step 1. |
| Submissions stay `In Queue` | Workers aren't running or the Redis password differs: `docker compose logs workers`. |
| 503 under load | Queue full (`MAX_QUEUE_SIZE`) or too few workers. See "Before a contest". |
| Changed `VITE_JUDGE0_URL`, nothing changed | It's a build-time value. Redeploy. |
| Smoke test step 2 fails | CORS: check `ALLOW_ORIGIN` is blank or matches your site. |
