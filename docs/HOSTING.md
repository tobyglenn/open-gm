# Hosting Open Manager for other people

By default the app is for one person on one computer. With `OPENGM_HOSTED=1` it becomes a site where everyone signs in with
their own Speediance account and sees only their own data. It can live under a path such as `/opengm` or `/manager`.

## What you need

- A Linux server that keeps running and has a disk (the data is in SQLite files). A static or serverless host will not work.
- HTTPS in front of it. Sign-in cookies are not sent over plain HTTP.

## Start it

```bash
python3 -m venv .venv && .venv/bin/pip install -r requirements.txt gunicorn
```

```bash
OPENGM_HOSTED=1 \
OPENGM_BASE_PATH=/opengm \
OPENGM_PUBLIC_URL=https://example.com/opengm \
OPENGM_ALLOWED_HOSTS=example.com \
OPENGM_TRUST_PROXY=1 \
OPENGM_DATA_DIR=/var/lib/opengm \
OPENGM_SECRET_KEY="$(cat /etc/opengm.key)" \
.venv/bin/gunicorn -w 1 --threads 8 -b 127.0.0.1:5001 app:app
```

Use one worker (`-w 1`). Sign-in limits and account locks are kept in memory, so several workers would each count on their own.

Create the key once, and keep a copy apart from the backups: `openssl rand -hex 32 > /etc/opengm.key`. If it is lost, everyone
has to sign in again. If it leaks together with the data folder, the stored sign-ins can be read.

nginx, in the HTTPS server block:

```nginx
location /opengm/ {
    proxy_pass http://127.0.0.1:5001;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $remote_addr;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-Host $host;
    access_log off;   # private calendar and assistant addresses contain their token
}
```

## Settings

| Variable | Meaning |
| --- | --- |
| `OPENGM_HOSTED` | `1` turns on accounts and hides everything until someone signs in |
| `OPENGM_BASE_PATH` | The path it lives under, such as `/opengm` |
| `OPENGM_PUBLIC_URL` | The full address, used in calendar feeds and assistant addresses |
| `OPENGM_ALLOWED_HOSTS` | The names it answers to, separated by commas |
| `OPENGM_TRUST_PROXY` | `1` when a web server you control passes requests on. Leave it out otherwise |
| `OPENGM_DATA_DIR` | Where accounts and the shared library are kept |
| `OPENGM_SECRET_KEY` | At least 32 characters. Without it a key file is made in the data folder |
| `OPENGM_ALLOW_LAN` | Personal use only: lets every device on your network in without a token |
| `OPENGM_BIND`, `PORT` | Address and port for `python app.py` |
| `OPENGM_COMMUNITY_URL`, `OPENGM_COMMUNITY_TOKEN` | Personal use: use the shared library of a hosted Open Manager instead of a local one |

## What is stored

- The Speediance password is used once to sign in and is not stored. The session it returns is stored encrypted.
- Each account has its own folder and database. **Settings > Delete my data** removes it, and takes down what the person shared.
- Calendar feeds and tokens are stored as hashes and stop working when revoked.

## Before you open it to the public

- Speediance has no public API. This uses the one its own app uses, which can change or be blocked at any time, and many people
  signing in from one server can look unusual to them. Ask them, or start with a few people you know.
- You will be handling other people's sign-ins and health data. Write a privacy notice and know which laws apply to you.
- Machine control never goes through the site. The phone connects to the Gym Monster at home and passes notes on.
