# Releases

Builds that reached a store, newest first. Build numbers come from the git commit count
(`bin/build_release.sh`), and each build is tagged `v<version>+<build>`.

## Smoke test

Run on a phone, installed from the store track:

- Launch; connections shown
- Camera scan → Nerdster sign-in on desktop
- Same-phone Nerdster sign-in

## 2.0.51+454 — 2026-12-16 — Play: internal testing

- New keys start by signing where their home is
- Automated: `bin/run_all_tests.sh` passed (backend + Android integration)
- Tested by Yotam on his phone: new key, vouch, Nerdster sign-in; the home statement came first
- Bug: claiming a key from another server leaves its vouches behind. Fixed in 2.0.52

## 2.0.50+436 — 2026-12-03 — Play: internal testing

- Toolchain: Flutter 3.50.1, Gradle 9.5.0, AGP 9.3.1, Kotlin 2.4.20
- Automated: `bin/run_all_tests.sh` passed (backend + Android integration)
- Smoke test: passed (Android phone, Play internal testing install)
- Not yet: production rollout, iOS

## 2.0.49+431 — 2026-12-03 — Play: internal testing

- Toolchain: Flutter 3.44.6, Gradle 8.14.3, AGP 8.11.1, Kotlin 2.2.20
- Automated: `bin/run_all_tests.sh` passed (backend + Android integration)
- Smoke test: passed (Android phone, Play internal testing install)
- Not yet: production rollout, iOS
