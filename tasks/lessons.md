# Lessons Learned

## Releases

- **A push to `main` is the release.** The workflow runs the tests, computes the version, tags and publishes. Never push a tag or run `gh release create` by hand.
  - A tag pushed by hand gets no release, and `go install ...@latest` would still serve it.
  - Learned: 2026-12-24 — the old release script pushed tags that the workflow no longer listened to.

## AppArmor Setup

- **`aa-complain` and `aa-enforce` strip `unconfined`.** Never pass them `/etc/apparmor.d/*`: Ubuntu ships empty `unconfined` profiles for browsers and other apps, and enforcing one blocks the app.
- **One profile that does not parse stops both tools for all files.** Never edit profile headers with `sed`, and compare how many files changed mode with how many should have.
  - Learned: 2026-12-24 — two broken profiles left the setup half done while it said "complete".

## Module scripts

- **`lib.sh` defines a function `install`.** For coreutils' tool write `command install` or `sudo install`.
  - Learned: 2026-12-24 — a webhook file meant to be mode 600 came out as 644.

## AppArmor Monitor

- **`aa-status --json` uses a flat dict, not nested mode dicts.** Structure is `{"profiles": {"name": "mode"}}`, NOT `{"profiles": {"enforce": {...}, "complain": {...}}}`.
  - Always count by iterating values, not by sub-key lookup.
  - Use the same parsing method (JSON or text) for both baseline and current to avoid mismatches.
  - Learned: 2026-03-29 — false positive tampering alert because baseline parsed as 0/0 due to wrong JSON structure assumption, while current used grep -c on text output returning 2/2.
