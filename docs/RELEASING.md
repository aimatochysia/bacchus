# Releasing Bacchus

Releases are built and signed by GitHub Actions (`.github/workflows/release.yml`).
You create two keys once, on your own computer, and store them as repository
secrets. The keys never go into the repository.

| Key | Tool | Used for |
|---|---|---|
| Android release key | `openssl` | Signing the APK. Android only installs updates signed with the same key. |
| minisign key | `minisign` | Signing `SHA256SUMS`, so anyone can check a download came from you. |

## 1. Create the Android signing key (once)

Run on Linux, macOS, WSL or Termux, in an empty folder:

```sh
# Private key + self-signed certificate, valid 30 years
openssl req -x509 -newkey rsa:4096 -sha256 -days 10950 -noenc \
  -keyout bacchus-release.key -out bacchus-release.crt -subj "/CN=Bacchus"

# Bundle into a PKCS#12 keystore (asks for a password: this is ANDROID_KEYSTORE_PASSWORD)
openssl pkcs12 -export -inkey bacchus-release.key -in bacchus-release.crt \
  -name bacchus -out bacchus-release.p12

# One-line base64 copy for the GitHub secret
openssl base64 -A -in bacchus-release.p12 -out bacchus-release.p12.b64

# Certificate fingerprint, to publish in the README so people can verify the APK
openssl x509 -in bacchus-release.crt -noout -fingerprint -sha256

# The .p12 already contains the private key; remove the loose copy
rm bacchus-release.key
```

(With OpenSSL older than 3.0, use `-nodes` instead of `-noenc`.)

## 2. Create the minisign key (once)

```sh
minisign -G -p minisign.pub -s minisign.key   # asks for a password: MINISIGN_PASSWORD
```

`minisign.pub` is public: commit it as `docs/minisign.pub`.

## 3. Add the repository secrets

GitHub → repository → Settings → Secrets and variables → Actions → New repository secret:

| Secret | Value |
|---|---|
| `ANDROID_KEYSTORE_B64` | contents of `bacchus-release.p12.b64` |
| `ANDROID_KEYSTORE_PASSWORD` | the password from step 1 |
| `ANDROID_KEY_ALIAS` | `bacchus` |
| `MINISIGN_SECRET_KEY` | full contents of `minisign.key` (both lines) |
| `MINISIGN_PASSWORD` | the password from step 2 |

Or with the GitHub CLI:

```sh
R=aimatochysia/bacchus
gh secret set ANDROID_KEYSTORE_B64 -R $R < bacchus-release.p12.b64
gh secret set ANDROID_KEYSTORE_PASSWORD -R $R          # prompts
gh secret set ANDROID_KEY_ALIAS -R $R --body bacchus
gh secret set MINISIGN_SECRET_KEY -R $R < minisign.key
gh secret set MINISIGN_PASSWORD -R $R                  # prompts
```

Then delete `bacchus-release.p12.b64`.

**Back up** `bacchus-release.p12`, `minisign.key` and both passwords somewhere
offline (an encrypted USB stick, a password manager). If the Android key is lost,
installed copies can't be updated; users would have to uninstall and reinstall.

## 4. Make a release

Versions are git tags `vMAJOR.MINOR.PATCH`. You never type a version number:

- GitHub → Actions → **Release** → Run workflow → choose `patch`, `minor` or `major`, or
- `gh workflow run release.yml -R aimatochysia/bacchus -f bump=patch`

The workflow takes the latest tag (starting from `v0.0.0`), bumps it, builds and signs
APKs for `arm64-v8a`, `armeabi-v7a` and `x86_64`, writes `SHA256SUMS` +
`SHA256SUMS.minisig`, tags the commit and publishes a GitHub Release.
Android `versionCode` is `MAJOR*10000 + MINOR*100 + PATCH`, so minor and patch stay
below 100.

Every push and pull request also builds an unsigned-for-release (debug-key) arm64 APK
named `bacchus-dev-<run>` under the workflow run's artifacts, for testing.

## 5. Verifying a download

```sh
minisign -Vm SHA256SUMS -p minisign.pub
sha256sum -c SHA256SUMS --ignore-missing
```

On Android, apps like AppVerifier can check the APK's certificate against the
fingerprint from step 1.

## 6. Before each release

1. CI is green on `main`, including the license check (`tool/third_party.py --check`;
   run `tool/third_party.py --write` after changing Rust dependencies).
2. Install the latest `bacchus-dev` APK, run **Settings → About → Run privacy self-test**
   and export the debug log if anything fails.
3. Add release notes for the new versionCode as
   `fastlane/metadata/android/en-US/changelogs/<versionCode>.txt` (`default.txt` is used
   when there is none).

## 7. Keeping GeckoView current

GeckoView releases carry Firefox's security fixes. The **GeckoView update check**
workflow runs every Monday and opens an issue when Mozilla's maven has a newer
release than `app/android/app/build.gradle.kts`. Update the version, let CI build it,
run the self-test on the dev APK, then release. Aim to ship within a week of a
GeckoView security release.

## 8. App stores and reproducibility

`fastlane/metadata/android/` holds the store listing (title, descriptions, icon,
changelogs) in the layout F-Droid and IzzyOnDroid read.

- **IzzyOnDroid** accepts the signed APKs from GitHub Releases as they are.
- **F-Droid's main repository** builds every app from source and does not accept the
  prebuilt GeckoView from Mozilla's maven. Getting in would need GeckoView built from
  source in F-Droid's build (as Fennec F-Droid does), which is a large separate project.

Reproducibility: the APK is built from pinned versions (Flutter, GeckoView, Cargo.lock,
wasm-bindgen), but the bundled filter-list snapshot is downloaded at build time, so two
builds on different days differ in `assets/extensions/shields/lists/`. To compare a
build with a release, rebuild the same tag and compare everything except that folder
and the signature, for example with `diffoscope` or
`apksigcopier compare --unsigned`.
