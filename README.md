# Proxmox Coral Kernel Guard

**Check that your next Proxmox kernel is ready for a PCIe Google Coral before you reboot.**

A small Bash utility and optional APT hook for hosts that use the Coral Edge TPU with the `gasket` and `apex` kernel modules. Designed around a real Frigate NVR running on repurposed desktop hardware.

![Platform](https://img.shields.io/badge/platform-Proxmox%20VE%209-orange)
![Accelerator](https://img.shields.io/badge/accelerator-Coral%20PCIe-4285F4)
![Language](https://img.shields.io/badge/language-Bash-4EAA25)
[![Offline checks](https://github.com/fozman2/proxmox-coral-kernel-guard/actions/workflows/checks.yml/badge.svg)](https://github.com/fozman2/proxmox-coral-kernel-guard/actions/workflows/checks.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

> **Status:** Initial public adaptation. The original host-specific implementation passed production validation in August 2026. This generalized version has passed offline fixture tests, but has not been installed or tested on a live Proxmox host. Review it before use, and keep a known-good boot kernel and console recovery access.

## Why this exists

My Frigate host rebooted into a newer Proxmox kernel while the Coral DKMS modules were still built only for the older kernel. The PCIe accelerator was visible, but `/dev/apex_0` was missing, so the protected Frigate container could not start.

The underlying problem was missing matching kernel headers. My adapted gasket driver package depended on one specific historical Proxmox header package, while the Proxmox kernel meta-package continued tracking newer kernels.

The solution was to use native Proxmox header tracking and DKMS rebuilds, then add a small validation step before reboot. This repository extracts that idea without my private host names, container IDs, PCI addresses or network configuration.

```mermaid
flowchart TD
    K[Proxmox kernel update] --> H[Matching Proxmox headers]
    H --> D[Native DKMS autoinstall]
    D --> M[gasket and apex modules]
    M --> A[APT post-invoke readiness check]
    A --> R[Explicit pre-reboot check]
    R -->|Pass| B[Operator decides whether to reboot]
    R -->|Fail| F[Investigate before reboot]
```

The guard **checks readiness**. It does not build drivers, select boot kernels, initiate reboots, or guarantee hardware recovery.

## Compatibility and prerequisites

| Requirement | Scope |
|---|---|
| Host | x86-64 Proxmox VE; original deployment used PVE 9.2.11 |
| Accelerator | PCIe/M.2 Coral Edge TPU, PCI ID `1ac1:089a`; not USB Coral |
| Driver | Existing compatible DKMS registration `gasket/1.0`, with native autoinstall enabled |
| Kernel headers | Matching `proxmox-headers-<kernel>` packages and build tree |
| Bootloader | Conventional GRUB generated configuration, default entry 0, no saved/one-shot selection |
| Tools | Bash, dpkg-query, dkms, modinfo, lsmod, grub-editenv, standard GNU utilities |

This is **not a Coral driver installer**. It does not include or distribute the gasket driver package or any upstream source. Driver compatibility with the intended kernel must already be established. Verify your Proxmox package repositories and active bootloader before proceeding. If the host uses systemd-boot, a custom GRUB configuration, a pinned or manually selected kernel, or a different driver version, do not install the automatic hook. Explicit kernel mode checks only the kernel you name; it does not determine which kernel will actually boot.

## Quick start: inspect before installing

Download or clone this repository. Run the verifier on the **Proxmox host**, not inside an LXC container. Commands below assume an account with root access via `sudo`; on a root console omit `sudo`.

```bash
bash -n verify-coral-kernel-readiness.sh
sudo bash ./verify-coral-kernel-readiness.sh --running
sudo bash ./verify-coral-kernel-readiness.sh --boot-target
```

Example output (illustrative format, using the historical test kernel):

```text
target_kernel=7.0.14-14-pve target_source=boot-target
headers_package=proxmox-headers-7.0.14-14-pve
dkms=gasket/1.0 installed
modules=gasket,apex present
CORAL_KERNEL_READINESS=PASS
```

A missing component produces a nonzero exit status and a diagnostic. Do not treat a successful check as proof that an untested module can load under Secure Boot or operate after reboot.

### 1. Track the matching Proxmox headers

The native default-header meta-package was the durable fix in the original build. Check that the default kernel family is appropriate for your host and simulate the installation first:

```bash
apt-cache policy proxmox-default-kernel proxmox-default-headers
sudo apt-get --simulate --no-install-recommends install proxmox-default-headers
```

Review the entire proposed transaction. Stop if it would remove Proxmox packages, introduce generic Debian kernels or headers, unexpectedly change the kernel family or modify unrelated packages. If the transaction is appropriate for your host, the installation command is:

```bash
sudo apt-get install --no-install-recommends proxmox-default-headers
```

The registered native DKMS hooks should build the modules for matching kernels and headers. Verify the result rather than assuming success. A driver incompatible with the new kernel may still require a separate repair.

### 2. Install the verifier and optional APT hook

Only use the automatic hook if `--boot-target` accurately identifies the kernel your host will boot, both initial checks pass, and you have recovery access. Existing target files must not be overwritten blindly. These commands assume a fresh installation and no file collisions.

```bash
sudo test ! -e /usr/local/sbin/verify-coral-kernel-readiness.sh &&
  sudo test ! -e /etc/apt/apt.conf.d/99-coral-kernel-readiness
```

If either check fails, stop and inspect the existing file. Otherwise install the verifier, rerun it and then install the hook only after a successful result:

```bash
sudo install -o root -g root -m 0755 \
  verify-coral-kernel-readiness.sh /usr/local/sbin/verify-coral-kernel-readiness.sh &&
  sudo /usr/local/sbin/verify-coral-kernel-readiness.sh --boot-target &&
  sudo install -o root -g root -m 0644 \
  99-coral-kernel-readiness /etc/apt/apt.conf.d/99-coral-kernel-readiness
```

The hook uses `DPkg::Post-Invoke`, so checks run after APT's dpkg work, not between kernel and header configuration. It runs after applicable package transactions, including ones unrelated to the kernel. A failed check can make APT report an error **after packages have already changed**. It does not roll back the transaction, stop every upgrade mechanism or automatically block a system reboot.

### 3. Before a planned kernel reboot

```bash
sudo /usr/local/sbin/verify-coral-kernel-readiness.sh --boot-target
```

If this fails, do not proceed with the planned reboot until the missing component or boot-target ambiguity is resolved. If using a deliberately selected kernel, use `--kernel <exact-kernel-release>` and independently verify that it is the kernel you intend to boot. The guard does not modify the boot selection.

After an operator-approved reboot, check the running kernel:

```bash
sudo /usr/local/sbin/verify-coral-kernel-readiness.sh --running
```

Then confirm your application starts, your recording filesystem is correctly mounted, and Frigate is performing real Coral inference. A device node alone does not demonstrate working inference. The running-mode permission output is informational; your application/container must have suitable access without granting unnecessary privileges.

## Command reference

| Mode | Checks |
|---|---|
| `--boot-target` (default) | Supported GRUB default, kernel image, exact headers, build directory, DKMS installation, both module files |
| `--kernel KERNEL` | The same build checks for an explicitly named Proxmox kernel, without bootloader resolution |
| `--running` | Build checks for `uname -r`, loaded modules, `/dev/apex_0`, Coral PCI binding; reports device permissions |

Exit codes: `0` ready; `1` readiness/precondition failure (other nonzero command errors are also failures); `64` invalid usage.

## Troubleshooting

| Diagnostic | What to investigate |
|---|---|
| `unsupported_grub_default` or `unsupported_generated_grub_default` | Inspect the actual boot configuration. Do not change it solely to satisfy this script. |
| `explicit_grub_entry_requires_--kernel` | GRUB has a saved/one-shot selection. Check the intended kernel manually. |
| `exact_proxmox_headers_package` or `kernel_build_tree` | Verify the exact Proxmox headers for the target kernel. |
| `gasket_dkms_build` | Inspect DKMS status and the build log for the intended kernel. |
| `gasket_module` or `apex_module` | Check whether the correct DKMS modules were installed. |
| `apex_device_absent` or `coral_pci_not_bound_to_apex` | Inspect running-kernel module load, PCI binding, and device creation. |

The automatic GRUB resolver is deliberately narrow, not a general GRUB interpreter. A passing build check does not prove firmware boot selection, module signing, kernel ABI compatibility at runtime or application access.

## Removal

Remove the optional hook first to restore normal APT behavior, then remove the verifier if you no longer need it. Verify these are the files you installed from this repository before removing them:

```bash
sudo rm -- /etc/apt/apt.conf.d/99-coral-kernel-readiness &&
  sudo rm -- /usr/local/sbin/verify-coral-kernel-readiness.sh
```

No reboot is required to remove these two files. Do not remove working kernels, header packages, or driver modules as part of uninstalling the guard. Keep native header tracking if appropriate for your system.

## Testing and provenance

Run the offline suite from the repository root:

```bash
bash -n verify-coral-kernel-readiness.sh
bash tests/test-readiness.sh
```

The suite uses temporary filesystem fixtures and mocked package, DKMS, module and GRUB probes. It exercises successful build checks and multiple refusal cases without touching live packages, devices or kernels. It does not exercise the real host's running-device checks or real APT execution. The GitHub Actions workflow runs these offline checks on pushes and pull requests. See the workflow badge for its current status.

The original host-specific guard was validated on August 25, 2026: real APT post-invoke success, current/default kernel readiness, a deliberately nonexistent target correctly rejected, and working Frigate inference around 6.69 ms. The next naturally occurring new-kernel upgrade/reboot was not part of that validation. The portable adaptation removes the original host and CT identity checks, discovers PCI functions by vendor/device ID, reports rather than enforces host-specific device permissions, and tightens the GRUB resolver and missing-helper behavior. No new live validation is claimed.

## Related project

This utility originated in my private local AI surveillance build:

[Build a Private AI NVR with Frigate, Proxmox, and Coral (Hackster.io)](https://www.hackster.io/fozman2/build-a-private-ai-nvr-with-frigate-proxmox-and-coral-d64916)

The Hackster link will become accessible when the project is published.

Further reading: [Proxmox VE](https://www.proxmox.com/en/products/proxmox-virtual-environment/overview), [Coral PCIe setup](https://coral.ai/docs/m2/get-started/), and [Frigate documentation](https://docs.frigate.video/).

## License

This project's original scripts and documentation are available under the [MIT License](LICENSE). The Coral driver and other upstream projects are not included and retain their own licenses.
