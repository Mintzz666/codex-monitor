# Contributing

Thanks for helping improve Codex Monitor.

Current review: [1.4.9 maintenance findings and size opportunities](docs/maintenance-review-2026-11-02.md).

## Before you start

- Search existing issues before opening a new one.
- Keep changes focused and avoid unrelated refactors.
- Do not include account data, tokens, cookies, local paths, or screenshots
  containing personal information.
- Use [SECURITY.md](SECURITY.md) for vulnerabilities.

## Development requirements

- macOS 13 or later
- Swift 6.3 toolchain
- A local Codex installation for optional integration checks
- Full Xcode for the macOS app and WidgetKit extension

## Local workflow

```bash
git clone https://github.com/Mintzz666/codex-monitor.git
cd codex-monitor

make test
make package
make public-release-check
```

Run the live integration check only when Codex is installed and signed in:

```bash
make integration-test
```

Format Swift sources before committing:

```bash
swift format --in-place --recursive Sources Tests Package.swift
swift format lint --recursive Sources Tests Package.swift
```

## Pull requests

A pull request should include:

1. A concise problem statement.
2. The implementation approach.
3. Verification commands and observed results.
4. Screenshots for visible UI changes.
5. Compatibility notes for Codex protocol changes.

All pull requests must pass the macOS CI workflow.

## Protocol changes

The app obtains usage through the local Codex app-server. The account-change
guard reads the local authentication file to derive an account fingerprint;
it does not use access or refresh token values. Preserve the identity-check
boundary described in [architecture and privacy](docs/architecture-and-privacy.md).

If a Codex response shape changes:

- update the decoding models
- keep unknown fields forward-compatible
- add a deterministic verifier fixture
- run the live integration check when possible

Never commit provisioning profiles, Apple Team IDs, or personal bundle
identifiers.

## Check a branch before sharing

In a full clone, use a trusted copy of the checker. Verify the upstream tip
independently and set UPSTREAM to its exact commit ID. Choose one of these
commands. The first covers the branch alone. The second includes one local
tag named by TAG. Repeat the tag option for each intended tag.

    python3 Scripts/verify_publish_range.py --base "$UPSTREAM" --no-tags
    python3 Scripts/verify_publish_range.py --base "$UPSTREAM" --tag "$TAG"

This offline check reads commit identities and messages, file versions introduced
in the range (including intermediate commits), and the specified tags. It accepts
only a fast-forward range and tags directly on the audited tip. It never sends
data or installs hooks. Use only the exact object IDs in the successful receipt.\nAfter any edits, recheck the outgoing objects and names.
Use GitHub noreply identities and verify the identity of any external tool that
creates additional commits. The check cannot examine objects a server creates
later. It uses known patterns and does not replace a manual review of private
content, binary assets, or earlier history. Run the public release check too.
