# Code signing policy

Effective December 12, 2026 · Updated December 15, 2026 · SquadLogic for Windows

**We recommend the [Microsoft Store](https://apps.microsoft.com/detail/9NVJVN0CZ8CP).**
Microsoft [signs the MSIX package during publishing](https://learn.microsoft.com/en-us/windows/apps/publish/publish-your-app/msix/app-certification-process#publishing).
That signature covers the Store package. It does not give the executable inside it
its own signature.

**The direct Windows v1.3.0 installer and application are unsigned.** The project owner
approved this exception for v1.3.0. Windows may show an unknown publisher or block
installation. Follow your organization's software policy. Do not disable security controls.

## Check a direct download

Use the [official release page](https://github.com/JoelA510/SquadLogic/releases).
Follow the [Windows verification instructions](windows.md) to compare the full SHA-256
of the installer with the published checksum and the linked build evidence. A match
checks the file's contents. A checksum alone cannot establish the publisher's identity.

For a direct download advertised as signed, inspect **Properties → Digital Signatures** on both
the installer and installed application. Verify Windows reports a valid signature,
the signer matches the name announced for that release and a trusted timestamp is
present. Stop if a check fails or the listed signer is missing or unexpected.

## Who can approve a release

SquadLogic has one maintainer, [JoelA510](https://github.com/JoelA510).

- **Author and committer.** The maintainer controls changes to the repository.
  Contributors propose changes through pull requests.
- **Reviewer.** The maintainer is responsible for reviewing contributions and build
  changes. Automated tests and review tools support that work.
- **Signing and release approver.** Only the maintainer may authorize a signing request
  or a public release. A passing workflow alone grants no approval.

Protect repository and signing accounts with multifactor authentication. Keep signing
credentials and private keys out of the repository, build logs and release assets.

## Release process

1. Select the reviewed source revision and version. Require passing checks, locked
   dependencies and a traceable Windows build. Record its workflow, input revision,
   tool versions and application and installer hashes.
2. For future signed direct downloads, sign and timestamp the executable before packaging,
   then sign and timestamp the final installer. Verify both signatures and the approved
   publisher. Require a separate, documented owner decision for any exception.
3. Test the actual package, including installation, offline use, upgrade, restart, account
   isolation and removal. Repeat the relevant tests if any shipped bytes change.
4. Publish the signature status, build evidence and digest with the release. Download
   the public asset without signing in and verify it before enabling its website link.
   Issue a new version for changed binaries.

SquadLogic has no approved SignPath Foundation signing arrangement at this time. If
accepted, we will publish the provider attribution and expected signer before distributing
a Foundation-signed release.

## Reporting and withdrawal

Report unexpected signatures, mismatched files or suspected tampering through the
[private security channel](../SECURITY.md). Include the version, source URL and observed
hash if possible. Omit league files, credentials and personal records.

For a suspected compromise, the maintainer will suspend affected downloads, preserve
evidence privately, investigate the build and access history, and coordinate revocation
with the signing provider where appropriate. Publish a notice and verified replacement
before restoring the download.

[Windows privacy policy](windows-privacy.md) · [Windows guide](windows.md)
