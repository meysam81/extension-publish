# Contributing

Thanks for looking. extension-publish is a small project with one maintainer, so a little
coordination saves both of us time.

- **Bugs:** open an issue with what you ran, what you expected and what happened. A fix is welcome
  as a pull request.
- **Features:** open an issue first. Not every idea fits, and it is better to find out before you
  write the code.
- **Security:** never in a public issue. See [SECURITY.md](SECURITY.md).

## Run the tests

You need `curl`, `jq`, `python3`, `zip`, `unzip`, `openssl` and `cosign`. The tests also need
`crxpack` on `PATH`; `scripts/install-crxpack.sh` installs the pinned release after verifying it.

```sh
nix shell nixpkgs#cosign -c scripts/install-crxpack.sh ~/.local/bin
test/run.sh
```

The tests run the scripts against `test/stub_server.py`, a stand-in for the store APIs, and
`package.sh` with real zip and crxpack. CI also runs the workflow itself end to end in dry-run, and
runs shellcheck, zizmor and actionlint.

## Pull requests

- Keep a pull request to one change, with tests for what it changes.
- Write commit messages as [Conventional Commits](https://www.conventionalcommits.org)
  (`fix: ...`, `feat: ...`): releases and the changelog are generated from them.

## License

By contributing you agree that your contribution is licensed under the
[Apache License 2.0](LICENSE), the license of this project.
