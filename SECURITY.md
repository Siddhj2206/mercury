# Security Policy

## Supported Versions

Only `ghcr.io/projectsolstice/mercury:latest` receives security updates. Older
builds (`VERSION.DATE` and commit-SHA tags) are not maintained.

## Reporting a Vulnerability

Do **not** open a public GitHub issue for security vulnerabilities.

Report them privately via GitHub Security Advisories
(`projectsolstice/mercury` → **Security** → **Advisories** → **New draft advisory**).

## Disclosure Policy

1. Report the vulnerability privately using the channel above.
2. We acknowledge receipt within **5 business days**.
3. We investigate, develop a fix, and keep you updated.
4. We target a fix within **30 days** of confirmation (up to **90 days** if upstream coordination is required, with notice).
5. We disclose publicly once a fix ships or the agreed deadline passes.

## Supply Chain Security

Images are signed with keyless OIDC signatures via Sigstore/cosign from
`.github/workflows/build.yml` on pushes to `main`.

Verify the image signature:
```bash
cosign verify \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity 'https://github.com/projectsolstice/mercury/.github/workflows/build.yml@refs/heads/main' \
  ghcr.io/projectsolstice/mercury:latest
```

Each published digest also includes a signed SPDX SBOM attestation of its
BuildStream graph. Verify and extract it:
```bash
cosign verify-attestation --type spdxjson \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity 'https://github.com/projectsolstice/mercury/.github/workflows/build.yml@refs/heads/main' \
  ghcr.io/projectsolstice/mercury:latest | jq -r '.payload' | base64 -d | jq '.predicate'
```
