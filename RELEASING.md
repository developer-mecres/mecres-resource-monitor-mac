# Releasing: production and beta

## How auto update works today

- The app uses Sparkle. The update feed (`appcast.xml`) lives on this repo's
  `appcast` branch, and the zips are GitHub Release assets.
- Sparkle checks once a day; "Check for updates" checks at once. It installs
  only a zip whose EdDSA signature matches the public key built into the app.
- **Install updates automatically** (on by default): Sparkle downloads and
  installs by itself. Off: it shows the new version and asks.
- **Get beta versions** (off by default): pre-releases go on the feed's beta
  channel; only copies with this on see them. Turning it off never moves
  anyone back to an older version.
- A copy built without the public key (any local build) has the updater
  off; the button opens the Releases page.

## Not set up yet (needed before any update reaches anyone)

1. On a Mac: `swift package resolve`, then run Sparkle's `generate_keys`
   (in `.build/artifacts/.../bin/`). It keeps the private key in your login
   keychain and prints the public key.
2. Repo Settings > Secrets and variables > Actions: variable
   `SPARKLE_PUBLIC_KEY` (the public key) and secret `SPARKLE_PRIVATE_KEY`
   (`generate_keys -x private-key.txt`, then delete that file). Back up the
   private key: without it, installed copies can never be updated again.
3. Make the repo public; while private, the feed and zips are 404.
4. For other people: sign with a Developer ID and notarize (Apple Developer
   account), or macOS blocks the first download.

## What you do to release

1. Make sure `main` is green.
2. `git tag v2026.12.21` then `git push origin v2026.12.21`
   (`v2026.12.21.2` for a second build that day).
3. The Release workflow runs Semgrep, the tests, builds the universal app and
   makes a **draft** release with the zip. Nobody gets a draft.
4. On GitHub, edit the draft:
   - **Production:** leave "Set as a pre-release" unticked, Publish.
   - **Beta:** tick "Set as a pre-release", Publish.
   Publishing runs `appcast.yml`, which signs the zip and adds it to the feed
   (beta channel for a pre-release).
5. To move a beta to everyone, release a newer version as a full release.

Optional secrets for crash reports and usage data: `SENTRY_DSN`,
`POSTHOG_KEY`, `POSTHOG_HOST`. Without them a release sends nothing.
