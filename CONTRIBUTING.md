# Contributing

Issues and pull requests are welcome.

## Before you open a pull request

```sh
test/run.sh   # needs Docker only
```

It starts a throwaway BookOrbit server, tests the client and sync logic headless, and runs the
plugin in KOReader's desktop emulator. CI runs it, plus `luacheck`, on every pull request.

Keep a pull request to one change.

## Pull request titles

Pull requests are squash-merged, so the title becomes the commit on `main`. Titles follow
[Conventional Commits](https://www.conventionalcommits.org/), and a check enforces it:

| Title | Release |
|---|---|
| `fix: handle an empty summary` | patch (0.1.1 → 0.1.2) |
| `feat: sync something new` | minor (0.1.1 → 0.2.0) |
| `feat!: change where the login is stored` | breaking: minor while below 1.0, major after |
| `docs:`, `test:`, `refactor:`, `ci:`, `chore:` | none |

## Releases

Releases are automatic. [release-please](https://github.com/googleapis/release-please) keeps a
pull request open with the next version and changelog; merging it tags the release, and CI
builds the zip, publishes the release and updates `manifest.json` and `versions.json` for ZenPM.

Don't edit the version in `_meta.lua` or `bookorbitsync_client.lua` by hand; the release pull
request updates both. Test reports from real e-readers are very welcome as issues.

## License

By contributing you agree that your contribution is licensed under the project's license,
AGPL-3.0 ([LICENSE](LICENSE)).
