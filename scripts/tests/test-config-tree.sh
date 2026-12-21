#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

required_files=(
  "files/etc/yum.repos.d/vscode.repo"
  "files/etc/profile.d/vscode-tune.sh"
  "files/etc/skel/.config/Code/User/settings.json"
  "files/etc/systemd/zram-generator.conf.d/ai-workload.conf"
  "files/usr/lib/sysctl.d/99-local-memory.conf"
  "files/etc/modprobe.d/iwlwifi.conf"
  "files/etc/fedora-atomic/host-packages.json"
  "files/usr/lib/tmpfiles.d/fedora-atomic-libvirt.conf"
  "files/usr/libexec/fedora-atomic-verified-update"
  "files/usr/lib/systemd/system/fedora-atomic-verified-update.service"
  "files/usr/lib/systemd/system/fedora-atomic-verified-update.timer"
)

for file in "${required_files[@]}"; do
  [[ -f "$file" ]] || {
    echo "FAIL: falta $file" >&2
    exit 1
  }
done

if grep -q 'echo -e' Containerfile; then
  echo "FAIL: Containerfile todavía genera configuración con echo -e" >&2
  exit 1
fi

grep -Fq 'COPY files/etc/yum.repos.d/vscode.repo /etc/yum.repos.d/vscode.repo' Containerfile || {
  echo "FAIL: falta COPY temprano de vscode.repo" >&2
  exit 1
}

grep -Fq 'COPY files/etc/ /etc/' Containerfile || {
  echo "FAIL: falta COPY declarativo de files/etc" >&2
  exit 1
}

grep -Fq 'COPY files/usr/ /usr/' Containerfile || {
  echo "FAIL: falta COPY declarativo de files/usr" >&2
  exit 1
}

python3 -m json.tool files/etc/skel/.config/Code/User/settings.json >/dev/null

python3 - <<'PY'
import json
from pathlib import Path

data = json.loads(Path("files/etc/skel/.config/Code/User/settings.json").read_text())
assert data["update.mode"] == "none"
assert data["telemetry.telemetryLevel"] == "off"
host = json.loads(Path("files/etc/fedora-atomic/host-packages.json").read_text())
assert host["schema_version"] == 1
assert host["packages"] == ["chatgpt", "teamviewer"]
PY

grep -Fxq 'export VSCODE_DISABLE_TELEMETRY=1' files/etc/profile.d/vscode-tune.sh
grep -Fxq 'export DONT_PROMPT_WSL_INSTALL=1' files/etc/profile.d/vscode-tune.sh

grep -Fxq 'zram-size = ram' files/etc/systemd/zram-generator.conf.d/ai-workload.conf
grep -Fxq 'compression-algorithm = zstd' files/etc/systemd/zram-generator.conf.d/ai-workload.conf

# Política de imagen y prioridad del archivo local, sin escribir en /proc/sys.
memory=usr/lib/sysctl.d/99-local-memory.conf
diff -u <(grep -Ev '^[[:space:]]*(#|$)' "files/$memory") - <<'EOF'
vm.swappiness = 100
vm.page-cluster = 0
vm.vfs_cache_pressure = 50
vm.watermark_scale_factor = 125
vm.watermark_boost_factor = 0
vm.compaction_proactiveness = 20
vm.max_map_count = 262144
EOF

root="$(mktemp -d)"
trap 'rm -rf -- "$root"' EXIT
install -Dm644 "files/$memory" "$root/$memory"
for name in 99-ai-zram-tuning.conf 99-local-memory.conf; do
  [[ ! -e "files/etc/sysctl.d/$name" && ! -L "files/etc/sysctl.d/$name" ]] || {
    echo "FAIL: política duplicada en /etc/sysctl.d/$name" >&2
    exit 1
  }
done
read_policy() {
  systemd-analyze --root="$root" cat-config sysctl.d | grep -Ev '^[[:space:]]*(#|$)'
}
read_policy | diff -u <(grep '^vm\.' "files/$memory") -
mkdir -p "$root/etc/sysctl.d"
echo 'vm.swappiness = 42' > "$root/etc/sysctl.d/99-local-memory.conf"
read_policy | diff -u "$root/etc/sysctl.d/99-local-memory.conf" -

grep -Fxq 'd /var/lib/libvirt/secrets 0700 root root -' files/usr/lib/tmpfiles.d/fedora-atomic-libvirt.conf

grep -Fxq 'options iwlwifi power_save=1' files/etc/modprobe.d/iwlwifi.conf

grep -Fxq 'enabled=1' files/etc/yum.repos.d/vscode.repo
grep -Fxq 'gpgcheck=1' files/etc/yum.repos.d/vscode.repo

echo "OK: árbol declarativo de la imagen validado."
