# Security policy

Use [GitHub private vulnerability reporting](https://github.com/gonz0w/Ternlo/security/advisories/new). Include the revision, operating system and tool versions, expected boundary, observed impact and a minimal sanitized example. Keep sensitive reports out of public issues, PRs and logs. If reporting is unavailable, wait for a private channel with the owner.

The owner triages reports for the development branch, coordinates fixes, decides disclosure timing and authorizes releases. No older release line has a maintenance commitment. Preserve evidence privately, limit access and publish only approved, sanitized regression coverage. If credentials were exposed, notify their owner privately for revocation and replacement.

Treat programs, packages and native or foreign code as executable inputs. Type checking and capability declarations cannot isolate arbitrary code running inside a trusted VM. Review package sources and lock changes before execution. Keep credentials, database state, node cookies and signing material outside the repository. Use disposable environments for tests. See [project authority and storage](PROJECT.md).
