#!/usr/bin/env bash

# Ensure bash features work even if user runs: sh switchphp.sh ...
if [[ -z "${BASH_VERSION:-}" ]]; then
  exec bash "$0" "$@"
fi

set -euo pipefail

usage() {
  echo "Usage:"
  echo "  $0 <from_version> <to_version>   # contoh: $0 8.4 8.3"
  echo "  $0 <to_version>                  # auto-detect from dari PHP aktif, contoh: $0 8.3"
  exit 1
}

[[ $# -eq 1 || $# -eq 2 ]] || usage

if ! command -v brew >/dev/null 2>&1; then
  echo "Error: Homebrew (brew) tidak ditemukan."
  exit 1
fi

is_version() {
  [[ "$1" =~ ^[0-9]+\.[0-9]+$ ]]
}

detect_current_php_minor() {
  if command -v php >/dev/null 2>&1; then
    php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;' 2>/dev/null || true
  fi
}

# Arg parsing (backward compatible)
if [[ $# -eq 2 ]]; then
  from="$1"
  to="$2"
else
  to="$1"
  from="$(detect_current_php_minor)"
  if [[ -z "${from}" ]]; then
    echo "Warning: tidak bisa auto-detect versi PHP aktif. Jalankan dengan 2 arg: $0 <from> <to>"
    exit 1
  fi
fi

is_version "${from}" || { echo "Error: from_version tidak valid: ${from} (format harus X.Y)"; exit 1; }
is_version "${to}"   || { echo "Error: to_version tidak valid: ${to} (format harus X.Y)"; exit 1; }

if [[ "${from}" == "${to}" ]]; then
  echo "Error: from_version dan to_version tidak boleh sama."
  exit 1
fi

from_formula="php@${from}"
to_formula="php@${to}"

resolve_formula() {
  local requested="$1"
  local resolved

  # If requested formula exists, keep it.
  if brew list --formula | grep -qx "${requested}"; then
    echo "${requested}"
    return 0
  fi

  # Handle aliases (e.g. php@8.5 -> php in shivammathur/php tap).
  resolved="$(brew list --versions "${requested}" 2>/dev/null | awk 'NR==1 {print $1}')"
  if [[ -n "${resolved}" ]] && brew list --formula | grep -qx "${resolved}"; then
    echo "${resolved}"
    return 0
  fi

  return 1
}

# cek apakah formula target ter-install
if ! resolved_to_formula="$(resolve_formula "${to_formula}")"; then
  echo "Error: ${to_formula} tidak ter-install di Homebrew."
  echo "Install dulu: brew install ${to_formula}"
  exit 1
fi

timestamp="$(date +%Y%m%d%H%M%S)"

backup_file_if_exists() {
  local f="$1"
  [[ -f "$f" ]] || return 0
  cp "$f" "${f}.bak_${timestamp}"
}

replace_in_file() {
  local file="$1"
  local from_v="$2"
  local to_v="$3"
  [[ -f "$file" ]] || return 0

  backup_file_if_exists "$file"

  # macOS/BSD sed: -i ''
  # jika from diketahui, replace spesifik; kalau tidak, replace semua php@X.Y
  if [[ -n "${from_v}" ]]; then
    sed -i '' "s/php@${from_v}/php@${to_v}/g" "$file"
  else
    sed -i '' -E "s/php@[0-9]+\.[0-9]+/php@${to_v}/g" "$file"
  fi

  echo "Updated: $file"
}

sanitize_shell_php_path() {
  local file="$1"
  [[ -f "$file" ]] || return 0

  backup_file_if_exists "$file"

  # Hapus pin ke opt/php dan opt/php@X.Y agar CLI mengikuti brew link aktif.
  sed -i '' -E '/\/opt\/homebrew\/opt\/php(@[0-9]+\.[0-9]+)?\/bin/d' "$file"
  sed -i '' -E '/\/opt\/homebrew\/opt\/php(@[0-9]+\.[0-9]+)?\/sbin/d' "$file"
}

ensure_target_php_config() {
  local from_v="$1"
  local to_v="$2"
  local target_dir="/opt/homebrew/etc/php/${to_v}"
  local source_dir="/opt/homebrew/etc/php/${from_v}"

  if [[ -d "${target_dir}" ]]; then
    return 0
  fi

  if [[ ! -d "${source_dir}" ]]; then
    source_dir="$(ls -d /opt/homebrew/etc/php/[0-9]* 2>/dev/null | sort -V | tail -n 1 || true)"
  fi

  if [[ -z "${source_dir}" || ! -d "${source_dir}" ]]; then
    echo "Warning: tidak menemukan source config PHP untuk membuat ${target_dir}."
    return 0
  fi

  local source_v
  source_v="$(basename "${source_dir}")"

  echo "Info: membuat config PHP ${to_v} dari ${source_v}"
  cp -R "${source_dir}" "${target_dir}"

  # Update referensi versi di file config hasil copy.
  find "${target_dir}" -type f | while read -r f; do
    sed -i '' \
      -e "s#/opt/homebrew/etc/php/${source_v}#/opt/homebrew/etc/php/${to_v}#g" \
      -e "s#php/${source_v}#php/${to_v}#g" \
      -e "s#php@${source_v}#php@${to_v}#g" \
      "$f"
  done
}

stop_running_php_services() {
  # stop semua service php dan php@* yang masih aktif/error
  local running
  running="$(brew services list 2>/dev/null | awk 'NR>1 && $1 ~ /^php(@|$)/ && $2!="none" {print $1}')"
  if [[ -n "${running}" ]]; then
    echo "${running}" | while read -r svc; do
      [[ -n "$svc" ]] || continue
      echo "Running: brew services stop $svc"
      brew services stop "$svc" || true
    done
  fi

  # Unload semua plist PHP dari launchd (agar KeepAlive tidak respawn proses lama)
  for plist in "$HOME/Library/LaunchAgents/homebrew.mxcl.php"*.plist; do
    [[ -f "$plist" ]] || continue
    launchctl unload "$plist" 2>/dev/null || true
  done

  # Kill paksa sisa proses php-fpm yang mungkin masih hidup
  pkill -f "php-fpm" 2>/dev/null || true
  sleep 1
}

unlink_all_php_formulas() {
  # unlink semua php dan php@* yang ter-install
  local installed
  installed="$(brew list --formula | grep -E '^php(@|$)' || true)"
  if [[ -n "${installed}" ]]; then
    echo "${installed}" | while read -r f; do
      [[ -n "$f" ]] || continue
      echo "Running: brew unlink $f"
      brew unlink "$f" || true
    done
  fi
}

echo "Switching PHP: ${from} -> ${to}"
echo

# 1) sphp (opsional; default skip agar tidak bentrok dengan langkah manual di script)
if [[ "${USE_SPHP:-0}" == "1" ]] && command -v sphp >/dev/null 2>&1; then
  echo "Running: sphp ${to}"
  sphp "${to}" || true
else
  echo "Note: sphp mode off (set USE_SPHP=1 untuk mengaktifkan)."
fi

# 2) update dotfiles
replace_in_file "$HOME/.bash_profile" "$from" "$to"
replace_in_file "$HOME/.zshrc" "$from" "$to"
sanitize_shell_php_path "$HOME/.bash_profile"
sanitize_shell_php_path "$HOME/.zshrc"

# 2c) update Apache httpd.conf — switch active LoadModule php_module dan deduplikasi
update_httpd_conf() {
  local from_v="$1"
  local to_v="$2"
  local conf="/opt/homebrew/etc/httpd/httpd.conf"
  [[ -f "$conf" ]] || return 0

  backup_file_if_exists "$conf"

  # Aktifkan baris php@to (hapus leading #), nonaktifkan php@from, lalu deduplikasi.
  python3 - "$conf" "$from_v" "$to_v" <<'PYEOF'
import sys, re

path, from_v, to_v = sys.argv[1], sys.argv[2], sys.argv[3]
from_pat = re.compile(r'^#?(LoadModule php[_a-z]* module\s+/opt/homebrew/opt/php@' + re.escape(from_v) + r')')
to_pat   = re.compile(r'^#?(LoadModule php[_a-z]* module\s+/opt/homebrew/opt/php@' + re.escape(to_v)   + r')')
any_pat  = re.compile(r'^LoadModule php[_a-z]* module\s+/opt/homebrew/opt/php')

with open(path) as f:
    lines = f.readlines()

out = []
seen_active = False
for line in lines:
    # Comment out from_v
    m = from_pat.match(line.rstrip('\n'))
    if m:
        out.append('#' + m.group(1) + '\n')
        continue
    # Uncomment to_v
    m = to_pat.match(line.rstrip('\n'))
    if m:
        if seen_active:
            print(f"Removing duplicate: {line.rstrip()}")
            continue
        out.append(m.group(1) + '\n')
        seen_active = True
        continue
    # Remove stray active LoadModule php for any other version if already have one active
    if any_pat.match(line.rstrip('\n')):
        if seen_active:
            print(f"Removing stray duplicate: {line.rstrip()}")
            continue
        seen_active = True
    out.append(line)

result = re.sub(r'\n{3,}', '\n\n', ''.join(out))
with open(path, 'w') as f:
    f.write(result)
print(f"Updated: {path} (php@{from_v} -> php@{to_v})")
PYEOF
}

update_httpd_conf "$from" "$to"

# Bersihkan PATH sesi ini agar verifikasi akhir tidak tetap menunjuk ke opt/php (8.5).
PATH="${PATH//\/opt\/homebrew\/opt\/php\/bin:/}"
PATH="${PATH//\/opt\/homebrew\/opt\/php\/sbin:/}"
PATH="${PATH//\/opt\/homebrew\/opt\/php@${from}\/bin:/}"
PATH="${PATH//\/opt\/homebrew\/opt\/php@${from}\/sbin:/}"
export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:${PATH}"

# 2b) pastikan config PHP target tersedia (khususnya php-fpm)
ensure_target_php_config "$from" "$to"

echo
# 3) stop services
stop_running_php_services

echo
# 4) unlink semua php@* lalu link target
unlink_all_php_formulas

echo "Running: brew link --overwrite --force ${resolved_to_formula}"
brew link --overwrite --force "${resolved_to_formula}"
hash -r

echo
# 5) start target php service
echo "Running: brew services start ${resolved_to_formula}"
brew services start "${resolved_to_formula}" || true

echo
# 6) restart apache/httpd
if [[ "${SKIP_APACHE_RESTART:-0}" == "1" ]]; then
  echo "Note: skip Apache restart (SKIP_APACHE_RESTART=1)."
else
  echo "Running: brew services restart httpd"
  brew services restart httpd || true

  echo "Running: sudo apachectl restart"
  sudo apachectl restart
fi

echo
echo "Done. Current PHP:"
echo "which php: $(command -v php)"
php -v
