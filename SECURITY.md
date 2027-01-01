# Security policy

## Supported versions

Only the latest release gets security fixes. Older versions are not patched.

## Reporting a vulnerability

Please don't open a public issue for a security problem.

Report it privately through GitHub: [open a security advisory](https://github.com/CPT-Dawn/Arch-Sense/security/advisories/new). Include what you found, how to reproduce it and the version or commit you tested.

You can expect a first reply within 7 days. Once a fix is out, you're welcome to be credited in the advisory.

## Checking a release

GitHub Actions makes the releases, and no maintainer signs them. What proves that a file is ours is GitHub's build attestation: it records the repository, the workflow and the branch that built the file. Check it with the [GitHub CLI](https://cli.github.com/):

```sh
gh attestation verify FILE --repo CPT-Dawn/Arch-Sense \
  --signer-workflow CPT-Dawn/Arch-Sense/.github/workflows/release.yml \
  --source-ref refs/heads/main
```

The attestation covers the source tarball on the release page. The AUR package `arch-sense` builds from that tarball, and its PKGBUILD pins the checksum.

Versions 2.0.0 to 2.1.2, and any release a maintainer makes by hand, have a signed tag (`git verify-tag vX.Y.Z`). To check the tarball of a release made by hand, use `--source-ref refs/tags/vX.Y.Z`. The releases up to 2.1.2 have no tarball of their own and no attestation: their AUR package built from GitHub's source archive of the tag. An automatic release's tag isn't signed, and its message and release notes say so.
