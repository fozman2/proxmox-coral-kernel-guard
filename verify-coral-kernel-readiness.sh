#!/usr/bin/env bash
# Portable adaptation of a production Proxmox Coral readiness check.
set -Eeuo pipefail
export LC_ALL=C

usage() {
  printf 'Usage: %s [--boot-target | --running | --kernel KERNEL]\n' "${0##*/}" >&2
  exit 64
}

fail() {
  printf 'CORAL_KERNEL_READINESS=FAIL reason=%s\n' "$1" >&2
  exit 1
}

# The root prefix is an internal argument for offline fixture tests only.
# Normal invocation always uses the host filesystem.
resolve_grub_boot_target() {
  local root=$1 default_value environment kernel cfg
  cfg="$root/boot/grub/grub.cfg"
  [[ -r $cfg && -r $root/etc/default/grub && -r $root/boot/grub/grubenv ]] ||
    fail 'grub_configuration_unreadable'
  default_value=$(awk -F= '/^[[:space:]]*GRUB_DEFAULT[[:space:]]*=/ {v=$2; gsub(/["\047[:space:]]/, "", v); print v}' "$root/etc/default/grub")
  [[ ${default_value:-0} == 0 ]] || fail 'unsupported_grub_default'
  environment=$(grub-editenv "$root/boot/grub/grubenv" list 2>/dev/null) || fail 'grub_environment_unreadable'
  if grep -Eq '^(next_entry|saved_entry)=' <<<"$environment"; then
    fail 'explicit_grub_entry_requires_--kernel'
  fi
  # Only support a conventional generated GRUB config with a literal default
  # of zero and the standard optional next_entry override (checked above).
  awk '
    /^[[:space:]]*set[[:space:]]+default=/ {
      s=$0; sub(/^[[:space:]]*set[[:space:]]+default=/,"",s); sub(/[[:space:]]+$/,"",s)
      if (s == "0" || s == "\"0\"") found=1
      else if (s != "\"${next_entry}\"" && s != "${next_entry}") bad=1
    }
    END {exit !(found && !bad)}
  ' "$cfg" || fail 'unsupported_generated_grub_default'
  kernel=$(awk '
    /^submenu[[:space:]]/ && !seen {exit}
    /^menuentry[[:space:]]/ {if (seen) exit; seen=1; next}
    seen && /^}/ {exit}
    seen && /^[[:space:]]*linux[[:space:]]/ {
      for (i=1;i<=NF;i++) if ($i ~ /\/vmlinuz-[^/[:space:]]+-pve$/) {
        sub(/^.*\/vmlinuz-/,"",$i); print $i; exit
      }
      exit
    }
  ' "$cfg")
  [[ -n $kernel ]] || fail 'grub_boot_kernel_unresolved'
  printf '%s\n' "$kernel"
}

check_target() {
  local root=$1 target_kernel=$2 mode=$3 dkms_state module module_path
  local -a missing=()
  [[ $target_kernel =~ ^[0-9][0-9A-Za-z.+:~-]*-pve$ ]] || fail 'invalid_kernel_identifier'
  printf 'target_kernel=%s target_source=%s\n' "$target_kernel" "$mode"
  [[ -r $root/boot/vmlinuz-${target_kernel} ]] || missing+=(kernel_image)
  dpkg-query -W -f='${db:Status-Abbrev}' "proxmox-headers-${target_kernel}" 2>/dev/null |
    grep -Fqx 'ii ' || missing+=(exact_proxmox_headers_package)
  [[ -d $root/lib/modules/${target_kernel}/build ]] || missing+=(kernel_build_tree)
  dkms_state=$(dkms status -m gasket -v 1.0 -k "$target_kernel" 2>/dev/null || true)
  grep -Fqx "gasket/1.0, ${target_kernel}, x86_64: installed" <<<"$dkms_state" || missing+=(gasket_dkms_build)
  for module in gasket apex; do
    module_path=$(modinfo -k "$target_kernel" -n "$module" 2>/dev/null || true)
    [[ -n $module_path && $module_path == /* && -r $root$module_path ]] || missing+=("${module}_module")
  done
  if ((${#missing[@]})); then
    printf 'missing=%s\n' "$(IFS=,; printf '%s' "${missing[*]}")" >&2
    fail 'target_kernel_not_ready'
  fi
  printf 'headers_package=proxmox-headers-%s\ndkms=gasket/1.0 installed\nmodules=gasket,apex present\n' "$target_kernel"
}

check_running() {
  local module pci vendor device driver count=0
  for module in gasket apex; do
    lsmod | awk -v module="$module" '$1 == module {found=1} END {exit !found}' || fail "${module}_not_loaded"
  done
  [[ -c /dev/apex_0 ]] || fail 'apex_device_absent'
  for pci in /sys/bus/pci/devices/*; do
    [[ -r $pci/vendor && -r $pci/device ]] || continue
    vendor=$(<"$pci/vendor"); device=$(<"$pci/device")
    [[ $vendor == 0x1ac1 && $device == 0x089a ]] || continue
    count=$((count+1))
    [[ -L $pci/driver ]] || fail 'coral_pci_driver_absent'
    driver=$(basename "$(readlink -f "$pci/driver")")
    [[ $driver == apex ]] || fail 'coral_pci_not_bound_to_apex'
  done
  ((count > 0)) || fail 'coral_pci_device_absent'
  printf 'coral_pci_functions=%s\n' "$count"
  printf 'apex_device_permissions=%s\n' "$(stat -c '%U:%G:%a' /dev/apex_0)"
}

main() {
  local mode=boot-target target_kernel
  case ${1:-} in
    '') [[ $# -eq 0 ]] || usage ;;
    --boot-target) [[ $# -eq 1 ]] || usage ;;
    --running) [[ $# -eq 1 ]] || usage; mode=running ;;
    --kernel) [[ $# -eq 2 ]] || usage; mode=explicit; target_kernel=$2 ;;
    *) usage ;;
  esac
  [[ $(id -u) == 0 ]] || fail 'root_required'
  [[ $(uname -m) == x86_64 ]] || fail 'unsupported_architecture'
  command -v pveversion >/dev/null || fail 'proxmox_host_required'
  case $mode in
    boot-target) target_kernel=$(resolve_grub_boot_target '') || exit 1 ;;
    running) target_kernel=$(uname -r) ;;
  esac
  check_target '' "$target_kernel" "$mode"
  if [[ $mode == running ]]; then check_running; fi
  printf 'CORAL_KERNEL_READINESS=PASS\n'
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
