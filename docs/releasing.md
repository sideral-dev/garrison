# GitHub setup and releasing

Publishing a GitHub Release (`v*`) builds and pushes multi-arch (`linux/amd64`,
`linux/arm64`) images to `ghcr.io/sideral-dev/garrison/api` and `ghcr.io/sideral-dev/garrison/web`
(keylessly signed with Cosign and attested with GitHub build provenance and CycloneDX
SBOMs), builds Flutter release bundles for web, Android, Linux, Windows and macOS
(plus an unsigned iOS compile check), and attaches all artifacts with `SHA256SUMS.txt`
to the GitHub Release.

This guide covers configuring the GitHub repository, creating the optional Android
signing secrets, running a release dry run, and publishing releases.

## 1. Repository settings

### Actions permissions

In **Settings → Actions → General**:

- **Workflow permissions**: keep **Read repository contents and packages permissions**.
  Every workflow declares `permissions: {}` at the top level and requests write/OIDC
  permissions only on the specific jobs that publish packages, attestations, or release
  assets.
- **Fork pull request workflows** (public repositories): select **Require approval for all
  outside collaborators** (stronger than *first-time contributors only*, so even someone
  who had a previous PR merged still needs maintainer approval before running code on
  Actions runners).

### Code security and tag protection (public repositories)

In **Settings → Code security** (free for public repositories):

- Enable **Secret scanning** and **Push protection**.

In **Settings → Rules → Rulesets → New tag ruleset** (optional, once you start releasing):

- Target `v*` and enable **Restrict deletions** and **Block force pushes** so published
  release tags remain immutable.

### Reviewing untrusted pull requests

The workflows are structured so untrusted fork PRs stay isolated:

- None of the workflows use `pull_request_target` or `workflow_run`; only
  `.github/workflows/ci.yml` runs on `pull_request`.
- `ci.yml` runs with `permissions: contents: read`, `persist-credentials: false`, SHA-pinned
  Actions, and zero secrets (`GARRISON_ANDROID_*` secrets are referenced only in
  `.github/workflows/release.yml`, which never runs on PRs).
- Outside contributors cannot merge PRs or enable GitHub auto-merge; Renovate's `automerge`
  applies only to `ghcr.io/sideral-dev/garrison/**` image updates opened by the Renovate app.

Still, always review the diff before clicking **Approve and run** on a fork PR (especially
changes to `.github/workflows/`, `Makefile`, `scripts/`, `tools.mk`, or Gradle/Xcode build
files), and before merging to `main` — anything merged to `main` runs with release signing
secrets on the next published release.

### Pull requests and Renovate

In **Settings → General → Pull Requests**:

- Enable **Allow auto-merge** (required for Renovate to auto-merge `garrison container images`
  digest updates in `deploy/k8s/` once CI passes).
- Enable **Automatically delete head branches**.

Install the [Renovate GitHub App](https://github.com/apps/renovate) and grant it access
to this repository; it reads `renovate.json` automatically.

### Branch ruleset on `main`

After your first push to `main` completes a `CI` run (so the check names appear in
GitHub's picker), go to **Settings → Rules → Rulesets → New branch ruleset**:

- **Target**: Default branch (`main`)
- Enable **Restrict deletions** and **Block force pushes**.
- Enable **Require a pull request before merging** (set required approvals to `0` for a
  solo maintainer who merges after CI, or `1+` for a team).
- Enable **Require status checks to pass** and add the checks from `.github/workflows/ci.yml`:
  - `API contract`
  - `Backend`
  - `Frontend`
  - `Android build`
  - `End-to-end and API fuzzing`
  - `API load test`
  - `Benchmarks against the target branch`
  - `Kubernetes example`
  - `Container image`
  - `Secrets and workflows`

## 2. Optional Actions variables (custom App ID)

In **Settings → Secrets and variables → Actions → Variables**:

| Variable | Default | Purpose |
|---|---|---|
| `GARRISON_APP_ID` | `dev.sideral.garrison` | Reverse-domain application/bundle ID for Android, Linux, macOS, and iOS release builds |
| `GARRISON_AUTH_CALLBACK_SCHEME` | `GARRISON_APP_ID` | Custom OIDC callback URI scheme (RFC 8252 section 7.1). Set separately only if you want a custom-signed build to use a different scheme (for example `dev.sideral.garrison` to talk to unmodified servers) |

Leave both unset if you want the defaults.

## 3. Actions secrets (Android release signing)

Manual `workflow_dispatch` dry runs opt into debug signing when these secrets are unset,
but publishing a `v*` GitHub Release requires them. Configure them before publishing an
Android release or uploading to Google Play.

> [!CAUTION]
> Generate the keystore **outside** the repository and back it up (together with its
> password and alias) in a password manager. Never commit a `.jks` file. Losing the
> signing key prevents shipping updates to existing Android installs under the same
> `applicationId`.

### Generate the keystore

Using JDK 17's `keytool` (on macOS with Homebrew OpenJDK 17:
`/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home/bin/keytool`):

```sh
keytool -genkeypair \
  -v \
  -storetype PKCS12 \
  -keystore ~/garrison-release.jks \
  -alias garrison \
  -keyalg RSA \
  -keysize 4096 \
  -validity 10000
```

- Choose a strong password (store it in your password manager). With `PKCS12`, the
  keystore password and key password are the same.
- Fill in the certificate subject prompts (for example `CN=Garrison` or your
  name/organization).

### Base64-encode and verify round-trip

Encode as a single line with no line breaks:

```sh
# macOS (copies directly to clipboard):
base64 < ~/garrison-release.jks | tr -d '\n' | pbcopy

# Linux (prints single-line base64):
base64 -w 0 ~/garrison-release.jks
```

Verify the encoded value decodes cleanly before deleting the local file:

```sh
base64 < ~/garrison-release.jks | tr -d '\n' | base64 -d > /tmp/verify.jks
keytool -list -keystore /tmp/verify.jks
rm -f /tmp/verify.jks
```

### Add the secrets in GitHub

In **Settings → Secrets and variables → Actions → Secrets → New repository secret**, add:

| Secret | Value |
|---|---|
| `GARRISON_ANDROID_KEYSTORE_BASE64` | Single-line base64 output from above |
| `GARRISON_ANDROID_KEYSTORE_PASSWORD` | Keystore password |
| `GARRISON_ANDROID_KEY_ALIAS` | Alias passed to `-alias` (for example `garrison`) |
| `GARRISON_ANDROID_KEY_PASSWORD` | Key password (same as keystore password for `PKCS12`) |

Once backed up in your password manager and saved in GitHub Secrets, remove
`~/garrison-release.jks` from disk unless you also sign release builds locally via
`GARRISON_ANDROID_KEYSTORE_PATH`.

Container images, Cosign signatures, build provenance attestations, SBOM attestations,
and GitHub Release uploads use `GITHUB_TOKEN` and GitHub OIDC — no extra secrets are
needed.

## 4. First push, dry run, and release

1. **Initial commit and push to `main`**:
   Check `git status --short` first to confirm no stray build or scratch files are untracked, then commit and push:
   ```sh
   git status --short
   git add -A
   git commit -m "Initial commit"
   make secrets-scan
   git push -u origin main
   ```
   Wait for the `CI` workflow to pass on `main`.
2. **Dry-run the release pipeline**:
   In GitHub, open **Actions → Release → Run workflow** (`workflow_dispatch`). This runs
   every release build and vulnerability scan (API image, web image, signed Android
   APK/AAB, Linux, Windows, macOS, and unsigned iOS compile check) without pushing to
   GHCR or creating a release.
3. **Publish a release**:
   Go to **Releases → Draft a new release**, create a tag matching `v*` (for example
   `v0.1.0`), and click **Publish release**. `.github/workflows/release.yml` will build,
   scan, sign, attest, and publish the container images and release archives with
   `SHA256SUMS.txt`.
4. **Make GHCR packages public (one-time after the first release)**:
   New container packages on personal GitHub accounts default to private. After the first
   release finishes:
   - Open your GitHub profile → **Packages** → `garrison/api` → **Package settings** →
     **Danger Zone → Change visibility → Public** (and confirm the package is connected
     to this repository).
   - Repeat for `garrison/web`.

   Once public, Renovate will open an auto-merging PR to pin the newly published digests
   in `deploy/k8s/`.
