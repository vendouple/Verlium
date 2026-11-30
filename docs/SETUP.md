# Verlium setup

## 1. Oracle Autonomous AI Database (Always Free)

You can use one free database for development and the other for production.

1. In the OCI Console, go to **Oracle AI Database → Autonomous AI Database → Create**.
   - Display name / database name: `verlium`
   - Workload: **Transaction Processing** (or "AI Database" / JSON, whichever your console shows)
   - Turn on **Always Free**. Version: **26ai**.
   - Set the **ADMIN password** and keep it safe.
   - Network access: **Secure access from allowed IPs and VCNs only**. Add your current public IP. Later, also add the A1 VM's public IP.
   - **Uncheck "Require mutual TLS (mTLS) authentication"**, so the server connects with plain TLS and no wallet file is needed.
2. When it's provisioned, open **Database connection**, choose **TLS** authentication, and copy the connection string for `verlium_low`.
3. In `server/`, copy `.env.example` to `.env` and fill in:
   - `VERLIUM_DB_DSN` (the string from step 2)
   - `VERLIUM_DB_ADMIN_PASSWORD`
   - `VERLIUM_DB_PASSWORD`: a new password for the app's own `VERLIUM` user. It needs 12+ characters, upper and lower case, and a digit.
   - `VERLIUM_API_TOKEN` and `VERLIUM_SECRET_KEY`: use the generator commands in the file.
4. Create the schema:

```bash
cd server
.venv/Scripts/python -m verlium.migrate --bootstrap-user
```

`--bootstrap-user` runs once as ADMIN and creates `VERLIUM`. Re-running `python -m verlium.migrate` is safe at any time. After the bootstrap you can delete `VERLIUM_DB_ADMIN_PASSWORD` from `.env`.

## 2. Run the server (development)

```bash
cd server
.venv/Scripts/python -m uvicorn verlium.main:app --reload --port 8000
```

- Health check: `GET http://localhost:8000/health`
- API docs: http://localhost:8000/docs. Every `/api/*` call needs `Authorization: Bearer <VERLIUM_API_TOKEN>`.

## 3. Add Pollinations as a provider

In the app, go to **Settings → Models → Add provider**:

- Base URL: `https://gen.pollinations.ai/v1`
- API key: your `sk_` key from enter.pollinations.ai

The key is encrypted with `VERLIUM_SECRET_KEY` before it is stored in Oracle. Then use **Fetch models** for each role and press **Test**.

## 4. Production on the VPS

The server runs 24/7 on the VPS; the Windows and Android apps only store its URL and token. The scripts in
`infra/` target Ubuntu on an Oracle Cloud Always Free VM, including the 1 GB AMD micro shape.

1. **OCI Console**: in the VM's subnet security list, add ingress rules for TCP 80 and 443 from
   `0.0.0.0/0`. In the database's network access list (step 1), add the VM's public IP.
2. **On the VM** (as `ubuntu`):

   ```bash
   curl -fsSL https://raw.githubusercontent.com/vendouple/Verlium/main/infra/setup-vps.sh -o setup-vps.sh
   sudo DOMAIN=140-245-117-48.sslip.io bash setup-vps.sh
   ```

   This adds 2 GB of swap, installs ffmpeg and Caddy, creates a `verlium` service user, clones the repo to
   `/opt/verlium`, builds a Python 3.12 venv with `uv`, installs the systemd unit, opens ports 80/443 in
   the VM firewall and adds the keep-alive cron. It is safe to run again. Without your own domain,
   `<ip-with-dashes>.sslip.io` gives Caddy a name to get a certificate for.
3. **Secrets**: copy your `server/.env` to `/opt/verlium/server/.env` (for example with `scp`, then
   `sudo chown verlium:verlium` and `chmod 600`). On a 1 GB VM set `VERLIUM_WORKER_CONCURRENCY=1` and
   `VERLIUM_DATA_DIR=/opt/verlium/data`.
4. **Schema and start**:

   ```bash
   cd /opt/verlium/server && sudo -u verlium .venv/bin/python -m verlium.migrate
   sudo systemctl restart verlium
   curl https://140-245-117-48.sslip.io/health
   ```

5. **Apps**: on the Connect screen, enter `https://<DOMAIN>` and the `VERLIUM_API_TOKEN`.

**Updating the server**: the app shows "Server update available" on the home screen when GitHub's `main`
has new server or infra changes. **Update server** writes a request file; a root systemd path unit
(`infra/verlium-update.path`) runs `infra/deploy.sh`, which pulls, installs dependencies, migrates and
restarts. You can also run `sudo /opt/verlium/infra/deploy.sh` yourself. The repo is public, so the VPS
pulls without credentials; secrets stay in `/opt/verlium/server/.env`, which git ignores.
Logs: `journalctl -u verlium -f` and `journalctl -u verlium-update`.

## 5. App builds and updates

Every push to `main` that touches `app/` runs `.github/workflows/build-apps.yml`. It builds
`verlium-android.apk` (64-bit ARM, what almost every phone runs), `verlium-android-armv7.apk` (older 32-bit
phones; the app's updater picks it on those), and `verlium-windows-setup.exe` (plus a portable zip) and publishes them as a GitHub
release titled `Verlium X.Y.Z` (from `version:` in `app/pubspec.yaml`). Each release needs a new version: a push
whose version is already released fails, so bump it first. Tags are `vX.Y.Z-build.<run number>` through 1.4.x
(1.3.x apps only read that form) and plain `vX.Y.Z` from 2.0.0. The apps check the latest release at startup (and from
Settings → Check for updates). Windows downloads the installer, runs it silently and reopens; Android
opens the APK download for the system installer.

### Android release signing

Android only installs an update over the installed app when both are signed with the same key and the
new `versionCode` is higher. CI sets `versionCode` from the workflow run number (from 2.0.0, per-CPU APKs add
1000 × the ABI number, so it is still higher than every earlier universal APK), so it always goes up; the
key comes from these repository secrets (Settings → Secrets and variables → Actions):

- `ANDROID_KEYSTORE_BASE64`: the base64 of the PKCS12 release keystore
- `ANDROID_KEYSTORE_PASSWORD`: its password
- `ANDROID_KEY_ALIAS`: `verlium`
- `ANDROID_KEY_PASSWORD` (optional): only if the key's password differs from the store password

Without `ANDROID_KEYSTORE_BASE64` the Android job fails instead of publishing a debug-signed APK (each CI
runner has its own debug key, which is what broke updates before). The "Check APK signature" step prints
the certificate's SHA-256; it must be the same on every release.

Make a keystore once (keep a private backup: if it is lost, every user has to uninstall to update again):

```
keytool -genkeypair -v -storetype PKCS12 -keystore verlium-release.p12 -alias verlium -keyalg RSA -keysize 4096 -validity 36500 -dname "CN=Verlium"
[Convert]::ToBase64String([IO.File]::ReadAllBytes("verlium-release.p12")) | Set-Content -NoNewline verlium-release.p12.base64.txt
```

To sign local release builds with the same key, create `app/android/key.properties` (git-ignored, like
`*.p12`, `*.jks` and `*.keystore`):

```
storeFile=C:/path/to/verlium-release.p12
storePassword=...
keyAlias=verlium
keyPassword=...
```

Without it, `flutter build apk --release` warns and signs with your machine's debug key.

**Phones with an older build must uninstall once.** Releases built before the secrets were added were
signed with a different throwaway key each time, and Android can't change an installed app's signing key
in place. Uninstall Verlium, then install the latest APK from the releases page; updates install normally
from then on. (Uninstalling clears the app's stored server URL and token, so enter them again.)

## Building the Windows app

Prerequisites: the Flutter SDK, Visual Studio Build Tools with "Desktop development with C++" and the **C++ ATL** component, and the NuGet CLI (the inline-visual WebView plugin downloads WebView2 with it):

```
winget install --id Microsoft.NuGet -e
cd app
flutter build windows --release   # → build\windows\x64\runner\Release\verlium.exe
```
