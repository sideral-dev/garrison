# GitHub setup and releasing

Publishing a GitHub Release (`v*`) builds and pushes multi-arch (`linux/amd64`,
`linux/arm64`) images to `ghcr.io/sideral-dev/garrison/api` and
`ghcr.io/sideral-dev/garrison/web` (keylessly signed with Cosign and attested with GitHub
build provenance and CycloneDX SBOMs), builds Flutter release bundles for web, Android,
Linux, Windows, and macOS (plus an unsigned iOS compile check), and attaches all
artifacts with `SHA256SUMS.txt` to the GitHub Release.

Follow these steps in order when setting up a new GitHub repository for garrison.

> [!NOTE]
> On GitHub Free, Rulesets, Secret protection / Push protection, and Release Artifact
> Attestations (`actions/attest-build-provenance`, `actions/attest-sbom`) require a
> **public** repository (or a GitHub Team / Enterprise plan for private repositories).

---

## 1. Organization settings

Skip this section if you host the repository under a personal account instead of a GitHub
organization (and apply the **Actions → General** settings directly in Step 2).

### Actions permissions

Go to **Organization → Settings → Actions → General**:

1. **Policies**: choose **All repositories** (or **Selected repositories** and pick
   `garrison`).
2. Select **Allow sideral-dev, and select non-sideral-dev, actions and reusable
   workflows**:
   - Check **Allow actions created by GitHub** (covers `actions/checkout`,
     `actions/setup-go`, `actions/upload-artifact`, `actions/download-artifact`,
     `actions/attest-build-provenance`, and `actions/attest-sbom`).
   - Leave **Allow actions by Marketplace verified creators** unchecked.
   - Under **Allow specified actions and reusable workflows**, add:
     ```text
     sigstore/cosign-installer@*
     ```
   - *(Alternatively, **Allow all actions and reusable workflows** also works if you do
     not want to maintain an org-wide allowlist.)*
3. Check **Require actions to be pinned to a full-length commit SHA** (every workflow
   action in this repo is SHA-pinned; if GitHub's own `actions/attest-*` composite
   actions ever reject a nested tag during a release, uncheck this box).
4. Click **Save**.

On the same **Organization → Settings → Actions → General** page:

- **Workflow permissions**: select **Read repository contents and packages permissions**,
  leave **Allow GitHub Actions to create and approve pull requests** unchecked, and click
  **Save**. Every workflow declares `permissions: {}` at the top level and grants
  write/OIDC permissions only to the specific jobs that publish packages, attestations,
  or release assets.
- **Fork pull request workflows from outside collaborators** (public repositories):
  select **Require approval for all outside collaborators** and click **Save** (stronger
  than *first-time contributors only*, so even someone with a previously merged PR needs
  maintainer approval before running code on Actions runners).

### Package creation

Go to **Organization → Settings → Packages**:

- Under **Package creation**, check **Public** (and **Private** if you also publish
  private packages in other repositories).

---

## 2. Repository settings

### Pull requests

Go to **Repository → Settings → General → Pull Requests**:

- Uncheck **Allow merge commits** (avoids redundant merge commits on `main`).
- Keep **Allow squash merging** checked, and set **Default commit message** to **Pull
  request title and description** (so every commit on `main` carries the validated
  Conventional Commit PR title and full PR context).
- Uncheck **Allow rebase merging** (keeps one CI-verified squash commit per PR and
  ensures the `PR title` check guarantees Conventional Commits on `main`).
- Check **Allow auto-merge** (required for Renovate to auto-merge
  `ghcr.io/sideral-dev/garrison/**` digest updates in `deploy/k8s/` once CI passes).
- Check **Automatically delete head branches**.

### Actions permissions

Go to **Repository → Settings → Actions → General**:

- If the repository belongs to an organization configured in Step 1, these settings are
  already inherited from the organization — leave them as-is.
- If the repository belongs to a personal account, apply the same **Actions permissions**,
  **Workflow permissions**, and **Fork pull request workflows** settings from Step 1 here.

### Secret protection

Go to **Repository → Settings → Advanced Security → Secret protection**:

- Enable **Secret protection**.
- Once **Push protection** appears, enable **Push protection**.
- Leave **Dependabot version updates** disabled — Renovate handles updates with the 7-day
  release-age cooldown.

---

## 3. Actions variables and secrets

### Optional Actions variables (custom App ID)

Go to **Repository → Settings → Secrets and variables → Actions → Variables**:

| Variable | Default | Purpose |
|---|---|---|
| `GARRISON_APP_ID` | `dev.sideral.garrison` | Reverse-domain application/bundle ID for Android, Linux, macOS, and iOS release builds |
| `GARRISON_AUTH_CALLBACK_SCHEME` | `GARRISON_APP_ID` | Custom OIDC callback URI scheme (RFC 8252 section 7.1). Set separately only if a custom-signed build should use a different callback scheme (for example `dev.sideral.garrison` to talk to unmodified servers) |

Leave both unset to use the defaults.

### Actions secrets (Android release signing)

Publishing a `v*` GitHub Release requires the Android signing secrets below (manual
`workflow_dispatch` dry runs fall back to debug signing when they are unset).

> [!CAUTION]
> Generate the keystore **outside** the repository and back it up (together with its
> password and alias) in a password manager. Never commit a `.jks` file. Losing the
> signing key prevents shipping updates to existing Android installs under the same
> `applicationId`.

1. **Generate the keystore** using JDK 17's `keytool` (on macOS with Homebrew OpenJDK 17:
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

   - Choose a strong password and store it in your password manager (with `PKCS12`, the
     keystore password and key password are the same).
   - Fill in the certificate subject prompts (for example `CN=Garrison` or your
     name/organization).
   - If `keytool` reports `alias <garrison> already exists` from an earlier unpublished
     keystore and you want to start fresh with a new password, remove the old file first
     (`rm -f ~/garrison-release.jks`) and re-run the command above.

2. **Verify the single-line base64 round-trip and encode**:

   ```sh
   base64 < ~/garrison-release.jks | tr -d '\n' | base64 -d > /tmp/verify.jks
   keytool -list -keystore /tmp/verify.jks
   rm -f /tmp/verify.jks

   # macOS (copies directly to clipboard):
   base64 < ~/garrison-release.jks | tr -d '\n' | pbcopy

   # Linux (prints single-line base64):
   base64 -w 0 ~/garrison-release.jks
   ```

3. **Add the 4 secrets in GitHub** under **Repository → Settings → Secrets and variables
   → Actions → Secrets → New repository secret**:

   | Secret | Value |
   |---|---|
   | `GARRISON_ANDROID_KEYSTORE_BASE64` | Single-line base64 output from above |
   | `GARRISON_ANDROID_KEYSTORE_PASSWORD` | Keystore password |
   | `GARRISON_ANDROID_KEY_ALIAS` | Alias passed to `-alias` (for example `garrison`) |
   | `GARRISON_ANDROID_KEY_PASSWORD` | Key password (same as keystore password for `PKCS12`) |

4. **Remove the local keystore** once it is backed up in your password manager and saved
   in GitHub Secrets (unless you also sign release builds locally via
   `GARRISON_ANDROID_KEYSTORE_PATH`):

   ```sh
   rm -f ~/garrison-release.jks
   ```

Container images, Cosign signatures, build provenance attestations, SBOM attestations,
and GitHub Release uploads use `GITHUB_TOKEN` and GitHub OIDC — no extra secrets are
needed.

---

## 4. Install Renovate

1. Open the [Renovate GitHub App](https://github.com/apps/renovate) and click **Install**.
2. Choose the `sideral-dev` organization (or your personal account).
3. Select **Only select repositories** → `garrison` (or **All repositories**) and click
   **Install**.

Renovate reads `renovate.json` automatically — no extra dashboard configuration is needed.

---

## 5. First push to `main`

Confirm the working tree is clean and passes local checks before pushing:

```sh
git status --short
make check
git push -u origin main
```

Open **Actions → CI** in GitHub and wait for the first run on `main` to pass (this
registers the status check names so you can pick them in Step 6).

---

## 6. Branch and tag rulesets

### Branch ruleset on `main`

After the first `CI` run finishes, go to **Repository → Settings → Rulesets → Rulesets → New
ruleset → New branch ruleset**:

1. **Ruleset Name**: `Protect main`
2. **Enforcement status**: **Active**
3. **Target branches**: **Add target → Include default branch**
4. **Branch rules** — check:
   - **Restrict deletions**
   - **Block force pushes**
   - **Require linear history**
   - **Require a pull request before merging** — set **Required approvals** to `0` for a
     solo maintainer who merges after CI, or `1+` for a team.
   - **Require status checks to pass**:
     - Leave **Require branches to be up to date before merging** **unchecked** (avoids
       rebasing and re-running CI across unrelated open PRs; every push to `main` still
       runs the full suite right after merge).
     - Click **Add checks** and add the **`CI`** gate job (source: **GitHub Actions**).
     - After your first pull request runs, edit `Protect main` and also add **`PR title`**
       (source: **GitHub Actions**) so non-draft PRs cannot merge without a valid
       Conventional Commit title.
5. Click **Create**.

> [!NOTE]
> The `CI` gate job in `.github/workflows/ci.yml` fails if any triggered job fails or is
> cancelled, and passes only when every triggered job succeeds (and unaffected jobs on
> scoped PRs are legitimately skipped by `scripts/ci-changes.sh`). Pushes to `main`,
> weekly schedules, and manual dispatches always run every non-PR-only job (`Benchmarks
> against the target branch` runs on pull requests only). `PR title`
> (`.github/workflows/pr-title.yml`) runs only on `pull_request` events, so GitHub's
> check picker lists it once the first PR triggers it.

### Tag ruleset for releases

Go to **Repository → Settings → Rulesets → Rulesets → New ruleset → New tag ruleset**:

1. **Ruleset Name**: `Protect release tags`
2. **Enforcement status**: **Active**
3. **Target tags**: **Add target → Include by pattern** → enter `v*`
4. **Tag rules** — check:
   - **Restrict deletions**
   - **Block force pushes**
5. Click **Create**.

---

## 7. Dry run, first release, and GHCR package visibility

1. **Dry-run the release pipeline**:
   Open **Actions → Release → Run workflow** (`workflow_dispatch`) on `main` and click
   **Run workflow**. This runs every container scan and multi-platform release build (API
   image, web image, Android APK/AAB, Linux, Windows, macOS, and unsigned iOS compile
   check) without pushing to GHCR or creating a release.
2. **Publish your first release**:
   Go to **Releases → Draft a new release**, choose **Create new tag** matching `v*` (for
   example `v0.1.0`) targeting `main`, and click **Publish release**.
   `.github/workflows/release.yml` builds, scans, signs, attests, and publishes the
   container images and release archives with `SHA256SUMS.txt`.
3. **Make GHCR packages public (one-time after the first release)**:
   - Open your organization's **Packages** tab (`https://github.com/orgs/sideral-dev/packages`,
     or your profile **Packages** tab on a personal account) and select `garrison/api` →
     **Package settings**:
     - Under **Manage Actions access**, confirm `sideral-dev/garrison` is listed with
       **Write** role.
     - Under **Danger Zone → Change package visibility**, select **Public**.
   - Repeat both steps for `garrison/web`.

   Once both packages are public, Renovate opens an auto-merging PR to pin the newly
   published digests in `deploy/k8s/`.

---

## Reviewing untrusted pull requests

The workflows are structured so untrusted fork PRs stay isolated:

- None of the workflows use `pull_request_target` or `workflow_run`; only
  `.github/workflows/ci.yml` and `.github/workflows/pr-title.yml` run on `pull_request`.
- Both `ci.yml` and `pr-title.yml` run with `permissions: contents: read`,
  `persist-credentials: false`, SHA-pinned Actions, and zero secrets
  (`GARRISON_ANDROID_*` secrets are referenced only in `.github/workflows/release.yml`,
  which never runs on PRs).
- Outside contributors cannot merge PRs or enable GitHub auto-merge; Renovate's
  `automerge` applies only to `ghcr.io/sideral-dev/garrison/**` image updates opened by
  the Renovate app.

Still, always review the diff before clicking **Approve and run** on a fork PR
(especially changes to `.github/workflows/`, `Makefile`, `scripts/`, `tools.mk`, or
Gradle/Xcode build files), and before merging to `main` — anything merged to `main` runs
with release signing secrets on the next published release.
