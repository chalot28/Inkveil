# Security Policy

Security and privacy are core to **Inkveil**. We appreciate responsible disclosure from security researchers and users.

## Supported Versions

| Version | Supported |
| :--- | :---: |
| Latest (`main` / `1.x`) | Yes |
| Older versions | No |

## Reporting a Vulnerability

**Please do NOT open a public GitHub issue for security vulnerabilities.**

Instead, please report vulnerabilities privately via:
- **GitHub Security Advisories:** Go to the **Security** tab → **Advisories** → **Report a vulnerability** on this repository.

Please include:
1. A clear description of the vulnerability and potential impact.
2. Steps to reproduce (or a minimal proof of concept).
3. Affected platform(s) and app version.
4. Suggested mitigation, if you have one.

## Response Expectations

- We aim to acknowledge reports as soon as possible on a best-effort basis.
- Confirmed issues will be prioritized and patched as quickly as practical.
- Reporters will be credited in release notes if desired once a fix is published.

## Scope

In scope:
- Cryptography, key wrapping, or key storage weaknesses in the Inkveil client app
- Veil Keep lock bypass or data leakage into AI / RAG / Export / Knowledge Graph
- Clipboard guard or screenshot protection bypasses
- Authentication or local database isolation bugs

Out of scope:
- Reports requiring physical access to an already unlocked device
- Social engineering or spam attacks
- Automated scanner output without reproducible impact
