# Changelog

## Unreleased

- Extract a portable readiness verifier from a host-specific Proxmox Coral implementation.
- Support conventional GRUB defaults, explicit kernel checks and running-kernel checks.
- Discover Coral PCI functions without hardcoded bus addresses or host names.
- Provide an optional APT post-invoke hook, offline fixtures and CI configuration.
- Document driver prerequisites, safe maintenance boundaries and removal instructions.

Original production implementation validated 2026-08-25. This public adaptation has offline fixture coverage only; no live installation or subsequent new-kernel reboot is claimed.
