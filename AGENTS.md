# Agent Guidelines

Concise working conventions for coding agents operating in this repository.

## Workspace Isolation

- Treat this repository as a self-contained workspace. Do not read, search, or access files, configs, logs, or directories outside the repository root without explicit user permission (aside from sibling `polyglot-*` repositories when explicitly coordinating cross-repo work).
- Do not inspect or copy host-specific environment variables, shell profiles, browser profiles, or personal/local paths into repository artifacts.

## Public Repository Hygiene

- Use synthetic, standards-reserved placeholders for all tests, localization examples, docs, comments, changelogs, and PR descriptions:
  - Domains: `example.com`, `*.internal.example`, `gateway.example`
  - IPs: RFC 5737 documentation ranges (`192.0.2.0/24`, `198.51.100.0/24`, `203.0.113.0/24`)
  - Identifiers: clearly synthetic values (`acme/demo-app`, `CUSTOM_API_KEY`, `example0001`)
- Never commit real hostnames, IP addresses, resource IDs, credentials, tokens, or personal/work contact metadata—even if they appear in local debugging output or pasted logs.

## Git Workflow & Hooks

- Follow [CONTRIBUTING.md](CONTRIBUTING.md): Conventional Commits, downward-only architectural imports ([docs/architecture.md](docs/architecture.md)), and contract-oriented tests ([docs/adr/0004-testing-policy.md](docs/adr/0004-testing-policy.md)).
- Respect all configured Git hooks (`pre-commit`, `pre-push`, including `gitleaks` or local secret/hygiene checks). **Never bypass hooks with `--no-verify` or `-n`.** If a hook blocks a commit or push, fix the underlying issue rather than working around it.
- Keep `flutter analyze` and relevant `flutter test` suites green in `app/` before committing.
