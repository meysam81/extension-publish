<h1 align="center">extension-publish</h1>

<p align="center">
  <strong>A reusable GitHub Actions workflow that packages, signs and publishes your built browser extension to the Chrome Web Store and Edge Add-ons, with no dependency code running next to your store credentials.</strong>
</p>

<p align="center">
  <a href="https://github.com/meysam81/extension-publish/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/meysam81/extension-publish/ci.yml?branch=main&label=CI&logo=githubactions&logoColor=white&style=flat-square"></a>
  <a href="https://github.com/meysam81/extension-publish/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/meysam81/extension-publish?label=release&logo=github&style=flat-square"></a>
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/github/license/meysam81/extension-publish?style=flat-square"></a>
  <a href="https://developer.mend.io/github/meysam81/extension-publish"><img alt="Renovate" src="https://img.shields.io/badge/renovate-enabled-1f8b4c?logo=renovatebot&logoColor=white&style=flat-square"></a>
  <br>
  <a href=".github/workflows/publish.yml"><img alt="Reusable workflow" src="https://img.shields.io/badge/reusable-workflow-2088FF?logo=githubactions&logoColor=white&style=flat-square"></a>
  <a href="#use"><img alt="Chrome Web Store" src="https://img.shields.io/badge/chrome%20web%20store-supported-4285F4?logo=googlechrome&logoColor=white&style=flat-square"></a>
  <a href="#use"><img alt="Edge Add-ons" src="https://img.shields.io/badge/edge%20add--ons-supported-0078D7?logo=microsoftedge&logoColor=white&style=flat-square"></a>
  <a href="#signing"><img alt="Signed CRX uploads" src="https://img.shields.io/badge/signed-CRX%20supported-2ea44f?style=flat-square"></a>
</p>

Publishing an extension by hand means copying zips between a build, a release and two store
dashboards. This workflow does it from CI: it zips `dist/`, signs a CRX when you give it a key,
attaches both to the GitHub release, uploads to the Chrome Web Store (API V2) and submits it for
review, and optionally does the same on Microsoft Edge Add-ons.

Your repository keeps its own build. The publish jobs run no dependency code: they run this
repository's scripts at the commit you pinned. Signing is done by
[crxpack](https://github.com/meysam81/crxpack), which uses only the Go standard library.

## Use

Build in a job with no secrets and upload the contents of `dist/` (with
`manifest.json` at its root) as an artifact. Then:

```yaml
jobs:
  publish:
    needs: [release-please, build]
    if: needs.release-please.outputs.releases_created == 'true'
    uses: meysam81/extension-publish/.github/workflows/publish.yml@<commit-sha> # v<version>
    permissions:
      contents: write
    with:
      artifact: ${{ needs.build.outputs.artifact-name }}
      name: my-extension
      tag: ${{ needs.release-please.outputs.tag_name }}
      chrome-extension-id: ${{ vars.CHROME_EXTENSION_ID }}
      chrome-publisher-id: ${{ vars.CHROME_PUBLISHER_ID }}
    secrets:
      GOOGLE_CLIENT_ID: ${{ secrets.GOOGLE_CLIENT_ID }}
      GOOGLE_CLIENT_SECRET: ${{ secrets.GOOGLE_CLIENT_SECRET }}
      GOOGLE_REFRESH_TOKEN: ${{ secrets.GOOGLE_REFRESH_TOKEN }}
      CHROME_SIGNING_PRIVATE_KEY: ${{ secrets.CHROME_SIGNING_PRIVATE_KEY }}
```

Pin the commit, with the version in the comment: Renovate bumps both.

The Chrome job always runs, so `chrome-extension-id`, `chrome-publisher-id` and the three `GOOGLE_*`
secrets are required for a real run: a missing one fails the job with `<name> is not set`. The Edge
job runs only when `edge-product-id` is set. The caller grants `contents: write`, as shown, because the Chrome job
uploads the release assets.

The caller's build artifact must outlive the approval wait: keep its retention
at least as long as a release may wait for approval.

### Check the wiring on pull requests

A dry run packages the build and touches no store, release or environment:

```yaml
jobs:
  publish-check:
    if: github.event_name == 'pull_request'
    needs: [build]
    uses: meysam81/extension-publish/.github/workflows/publish.yml@<commit-sha> # v<version>
    permissions:
      contents: write
    with:
      artifact: ${{ needs.build.outputs.artifact-name }}
      name: my-extension
      dry-run: true
```

### Inputs

| Input                 | Default            | What it does                                                                       |
| --------------------- | ------------------ | ---------------------------------------------------------------------------------- |
| `artifact`            | (required)         | Artifact holding the built extension                                               |
| `name`                | (required)         | Package base name: `name.zip`, `name.crx`                                          |
| `tag`                 | `""`               | Release to attach the packages to; empty attaches nothing                          |
| `chrome-extension-id` | `""`               | Chrome Web Store item id                                                           |
| `chrome-publisher-id` | `""`               | Chrome Web Store publisher id (developer dashboard, Account)                       |
| `environment`         | `chrome-web-store` | Environment of the Chrome job; give it a required reviewer. Empty runs without one |
| `submit`              | `true`             | Submit for review after the upload; `false` leaves a draft                         |
| `edge-product-id`     | `""`               | Edge Add-ons product id; empty skips Edge                                          |
| `edge-environment`    | `edge-add-ons`     | Environment of the Edge job; give it a required reviewer. Empty runs without one   |
| `edge-notes`          | `""`               | Notes for Edge certification; empty names the tag                                  |
| `dry-run`             | `false`            | Package only: no release assets, no store calls, no environment                    |

### Secrets

`GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `GOOGLE_REFRESH_TOKEN` (what
[ChromeFlow](https://chromeflow.dev) keeps fresh), the optional
`CHROME_SIGNING_PRIVATE_KEY`, and for Edge `EDGE_CLIENT_ID`, `EDGE_API_KEY`.
Pass each one by name. A secret that lives only in an environment still
arrives: the job names the environment, and GitHub hands it that
environment's value.

Create the environments (`chrome-web-store`, and `edge-add-ons` when Edge is on), each with its
reviewer and a branch rule for `main`, before the first release: a workflow that names a missing
environment creates it unprotected. The packages are attached to the GitHub release in the same
approved job, so a release nobody approves gets no packages.

The workflow's output `package` names the file the Chrome Web Store job
uploads (`name.crx` when signed, else `name.zip`).

### Signing

With `CHROME_SIGNING_PRIVATE_KEY` set, the Chrome job installs
[crxpack](https://github.com/meysam81/crxpack) after verifying its release
(cosign, keyless, pinned signer identity, a pinned hash of its checksums, then sha256) and uploads
a signed CRX. Without it, the Chrome Web Store gets the zip. Edge always gets the zip: it takes no
CRX.

## One-time store setup

Neither store API can create an item. Create it and upload the first package by
hand, then set the ids above.

## License

[Apache-2.0](LICENSE)

---

If extension-publish saved you a release-day checklist, a
[star](https://github.com/meysam81/extension-publish) helps other people find it.
