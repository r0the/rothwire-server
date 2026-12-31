# Development guidelines

- Source code, identifiers, comments, commit messages and developer-facing script
  output are in English.
- Documentation (including `README.md`) is in English.
- App UI and installer pages, including check titles and hints, are multilingual in
  German and English.
- CLI output and daemon logs are English.
- Work on the `main` branch only for now; do not create feature branches unless
  explicitly asked.
- Keep `main` green: run `swift test` before committing.
- Bump the version for every new build: `VERSION` and `rothwireVersion` in
  `Sources/RothwireCore/Models.swift`.
- Do not commit build artifacts (`build/`, `.build/`).
- This repository is public: no personal data, local paths, host names,
  credentials or internal planning notes. Use neutral examples (`alice`, `bob`,
  `example.com`).
- Build: `./scripts/make-bundle.sh` (ad-hoc signed app). Package:
  `ROTHWIRE_USERS=alice,bob ./scripts/make-pkg.sh`.
- Layout, checks and CLI are documented in `README.md`.
