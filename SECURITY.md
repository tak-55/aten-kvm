# Security Policy

## Reporting a vulnerability

Please report vulnerabilities privately through GitHub's
[private vulnerability reporting](https://github.com/tak-55/aten-kvm/security/advisories/new),
not in a public issue.

This is a personal project maintained in spare time, so there is no guaranteed response time.

## Supported versions

Only the latest commit on `main` is supported.

## Scope

In scope: this app and `kvmbridge`.
Out of scope: the CV211 device, its firmware and the vendor client. Report those to ATEN.

The fixed USB credentials and the unverified TLS certificate are known and intentional
(see "Implementation notes" in the README): the connection runs only over the local USB cable.
