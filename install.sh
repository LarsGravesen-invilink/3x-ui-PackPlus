#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

repo=""
ref="main"

usage() {
  printf 'Использование: sudo bash install.sh [--repo OWNER/REPOSITORY] [--ref ветка-или-тег]\n'
}

normalize_repo() {
  local value=${1:-}
  case "$value" in
    https://github.com/*/*.git)
      value=${value#https://github.com/}
      value=${value%.git}
      ;;
    https://github.com/*/*)
      value=${value#https://github.com/}
      value=${value%/}
      ;;
  esac
  [[ "$value" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || return 1
  printf '%s\n' "$value"
}

while (($#)); do
  case "$1" in
    --repo) repo=${2:-}; shift 2 ;;
    --ref) ref=${2:-}; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'Неизвестный параметр: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done

[[ "$ref" =~ ^[A-Za-z0-9._/-]{1,128}$ ]] || { printf 'Некорректная Git-ветка или тег.\n' >&2; exit 2; }

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
[[ -t 0 ]] || { printf 'Установщик требует интерактивный терминал. Скачайте install.sh в файл и запустите его через sudo bash, не передавая скрипт через pipe.\n' >&2; exit 2; }

if [[ -f "$script_dir/installer/install.sh" ]]; then
  args=(--source "$script_dir" --ref "$ref")
  [[ -n "$repo" ]] && args+=(--repo "$repo")
  exec bash "$script_dir/installer/install.sh" "${args[@]}"
fi

if [[ -z "$repo" ]]; then
  read -r -p 'GitHub repository (OWNER/REPOSITORY): ' repo
fi
repo=$(normalize_repo "$repo") || { printf 'Укажите GitHub repository в формате OWNER/REPOSITORY.\n' >&2; exit 2; }

[[ ${EUID:-$(id -u)} -eq 0 ]] || { printf 'Запустите установщик через sudo.\n' >&2; exit 1; }
if ! command -v git >/dev/null 2>&1; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y --no-install-recommends git
fi
temp_dir=$(mktemp -d /tmp/packplus-source.XXXXXX)
trap 'rm -rf -- "$temp_dir"' EXIT
git clone --depth 1 --branch "$ref" "https://github.com/$repo.git" "$temp_dir/source"
exec bash "$temp_dir/source/installer/install.sh" --source "$temp_dir/source" --repo "$repo" --ref "$ref"
