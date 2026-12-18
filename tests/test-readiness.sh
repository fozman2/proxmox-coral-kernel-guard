#!/usr/bin/env bash
# Offline fixtures: no apt, DKMS, kernel, or host configuration changes.
set -Eeuo pipefail
cd "$(dirname "$0")/.."
repo=$PWD
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
kernel=7.0.14-14-pve
mkdir -p "$fixture/boot/grub" "$fixture/etc/default" "$fixture/lib/modules/$kernel/build" "$fixture/lib/modules/$kernel/updates/dkms"
printf 'GRUB_DEFAULT=0\n' > "$fixture/etc/default/grub"
touch "$fixture/boot/grub/grubenv" "$fixture/boot/vmlinuz-$kernel" "$fixture/lib/modules/$kernel/updates/dkms/"{gasket,apex}.ko
cat > "$fixture/boot/grub/grub.cfg" <<CFG
if [ "\${next_entry}" ]; then
  set default="\${next_entry}"
else
  set default="0"
fi
menuentry 'Proxmox' {
 linux /boot/vmlinuz-$kernel root=fixture ro
}
menuentry 'Other' {
 linux /boot/vmlinuz-7.0.14-6-pve root=fixture ro
}
CFG
export fixture kernel repo
# All probes with platform dependencies are mocked in the test subprocess.
cat > "$fixture/harness" <<'HARNESS'
#!/usr/bin/env bash
set -Eeuo pipefail
source "$repo/verify-coral-kernel-readiness.sh"
dpkg-query() { [[ ${MOCK_HEADERS:-yes} == yes && ${*: -1} == "proxmox-headers-$kernel" ]] && printf 'ii \n'; }
dkms() { [[ ${MOCK_DKMS:-yes} == yes && ${*: -1} == "$kernel" ]] && printf 'gasket/1.0, %s, x86_64: installed\n' "$kernel"; }
modinfo() { printf '/lib/modules/%s/updates/dkms/%s.ko\n' "$kernel" "${*: -1}"; }
grub-editenv() { [[ ${MOCK_ENV_ERROR:-no} == no ]] || return 1; printf '%s' "${MOCK_ENV:-}"; }
case $1 in
  boot) target=$(resolve_grub_boot_target "$fixture") || exit 1; check_target "$fixture" "$target" boot-target ;;
  explicit) check_target "$fixture" "$2" explicit ;;
esac
HARNESS
pass() { local out; out=$(bash "$fixture/harness" "$@" 2>&1) || { printf '%s\n' "$out"; exit 1; }; printf 'PASS: %s\n' "$*"; }
reject() { local reason=$1 out; shift; if out=$(bash "$fixture/harness" "$@" 2>&1); then printf 'Unexpected success: %s\n' "$*" >&2; exit 1; fi; grep -Fq -- "$reason" <<<"$out" || { printf 'Missing expected reason %s in %s\n' "$reason" "$out" >&2; exit 1; }; printf 'PASS: rejects %s\n' "$reason"; }
pass boot
pass explicit "$kernel"
MOCK_DKMS=no reject gasket_dkms_build explicit "$kernel"
MOCK_HEADERS=no reject exact_proxmox_headers_package explicit "$kernel"
reject invalid_kernel_identifier explicit '../invalid'
reject kernel_image explicit 7.0.14-999-pve
mv "$fixture/lib/modules/$kernel/updates/dkms/apex.ko" "$fixture/apex.ko"
reject apex_module boot
mv "$fixture/apex.ko" "$fixture/lib/modules/$kernel/updates/dkms/apex.ko"
MOCK_ENV='next_entry=1' reject explicit_grub_entry_requires_--kernel boot
MOCK_ENV='saved_entry=1' reject explicit_grub_entry_requires_--kernel boot
MOCK_ENV_ERROR=yes reject grub_environment_unreadable boot
printf 'GRUB_DEFAULT=saved\n' > "$fixture/etc/default/grub"
reject unsupported_grub_default boot
printf 'GRUB_DEFAULT=0\n' > "$fixture/etc/default/grub"
cp "$fixture/boot/grub/grub.cfg" "$fixture/backup"
sed 's/set default="0"/set default="1"/' "$fixture/backup" > "$fixture/boot/grub/grub.cfg"
reject unsupported_generated_grub_default boot
printf 'set default="0"\nmenuentry "Other OS" {\n linux /boot/vmlinuz-other root=fixture\n}\n' > "$fixture/boot/grub/grub.cfg"
cat "$fixture/backup" >> "$fixture/boot/grub/grub.cfg"
reject grub_boot_kernel_unresolved boot
printf 'All 13 offline fixture tests passed.\n'
