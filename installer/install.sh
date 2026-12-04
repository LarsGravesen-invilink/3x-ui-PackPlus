#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
export LANG=C.UTF-8
export LC_ALL=C.UTF-8

source_dir=""
manager_source_dir=""
project_repo=""
project_ref=main
install_dir=/opt/subscription-server
runtime_dir=/opt/subscription-server/.next/standalone
config_dir=/etc/subscription-server
service_user=subscription-server
service_name=subscription-server
install_panel=true
install_manager=true
install_fileup=false
site_domain=""
panel_domain=""
links_domain=""
manager_domain=""
fileup_panel_domain=""
fileup_public_domain=""
admin_path=""
admin_username=""
admin_password=""
app_port=""
panel_version=""
log_file=/var/log/subscription-server-install.log
interactive=false
ui_alt_screen=false
ui_owner_pid=""
dns_server_ip=""
domain_dns_result='DNS-тест пройден'
domain_error=""
form_error=""
landing_page_mode=default
landing_page_file=/tmp/3x-ui-packplus-landing-page.html
manager_build_available=true
manager_resource_error=""
swap_file=/swapfile.packplus
managed_packages=()
node_source_installed=false

while (($#)); do
  case "$1" in
    --source) source_dir=${2:-}; shift 2 ;;
    --submanager-source) manager_source_dir=${2:-}; shift 2 ;;
    --repo) project_repo=${2:-}; shift 2 ;;
    --ref) project_ref=${2:-}; shift 2 ;;
    *) printf 'Неизвестный параметр: %s\n' "$1" >&2; exit 2 ;;
  esac
done

[[ ${EUID:-$(id -u)} -eq 0 ]] || { printf 'Запустите установщик от root.\n' >&2; exit 1; }
[[ -n "$source_dir" && -d "$source_dir" && -f "$source_dir/installer/panel.sh" && -f "$source_dir/installer/manage.sh" ]] || { printf 'Требуется полный каталог исходного кода проекта.\n' >&2; exit 1; }
manager_source_dir=${manager_source_dir:-$source_dir/submanager}
[[ -d "$manager_source_dir/src" && -d "$manager_source_dir/public" && -f "$manager_source_dir/package.json" && -f "$manager_source_dir/package-lock.json" && -f "$manager_source_dir/next.config.ts" ]] || { printf 'Требуется полный исходный код SubManager.\n' >&2; exit 1; }
[[ -z "$project_repo" || "$project_repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || { printf 'Некорректный GitHub repository.\n' >&2; exit 2; }
[[ "$project_ref" =~ ^[A-Za-z0-9._/-]{1,128}$ ]] || { printf 'Некорректная Git-ветка или тег.\n' >&2; exit 2; }

ui_init() {
  if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR:-} ]]; then
    interactive=true
    c_reset=$'\033[0m'
    c_title=$'\033[1;38;5;51m'
    c_label=$'\033[1;38;5;51m'
    c_ok=$'\033[1;38;5;46m'
    c_warn=$'\033[1;38;5;226m'
    c_error=$'\033[1;38;5;203m'
    c_muted=$'\033[38;5;159m'
    c_hint=$'\033[38;5;252m'
    c_bold=$'\033[1m'
  else
    c_reset=""
    c_title=""
    c_label=""
    c_ok=""
    c_warn=""
    c_error=""
    c_muted=""
    c_hint=""
    c_bold=""
  fi
}

line() {
  printf '%s' "$c_muted"
  printf '─%.0s' {1..64}
  printf '%s\n' "$c_reset"
}
header_line() {
  printf '%s' "$c_title"
  printf '═%.0s' {1..64}
  printf '%s\n' "$c_reset"
}
clear_terminal() {
  [[ "$interactive" == true ]] && printf '\033[2J\033[H'
}
supports_alt_screen() {
  [[ ${PACKPLUS_ALT_SCREEN:-true} == true ]] || return 1
  case "${TERM:-}" in
    xterm*|screen*|tmux*|rxvt*|alacritty*|kitty*|wezterm*|foot*|vte*) return 0 ;;
    *) return 1 ;;
  esac
}
enter_installer_screen() {
  if [[ "$interactive" == true ]] && supports_alt_screen; then
    ui_owner_pid=$BASHPID
    ui_alt_screen=true
    printf '\033[?1049h\033[2J\033[H'
  fi
}
leave_installer_screen() {
  if [[ "$ui_alt_screen" == true && "$BASHPID" == "$ui_owner_pid" ]]; then
    printf '\033[?1049l'
  fi
  return 0
}
static_header() {
  [[ "$interactive" == true ]] && printf '\033[2J\033[H'
  header_line
  printf '%s3x-ui PackPlus%s\n' "$c_title" "$c_reset"
  header_line
}

render_step() {
  if [[ "$interactive" == true ]]; then
    static_header
    printf '\033[5;1H\033[J'
  else
    printf '\n'
  fi
  if [[ -n "$1" ]]; then
    printf '%s%s%s\n' "$c_title" "$1" "$c_reset"
    line
  fi
}

section() { printf '%s[%s]%s %s\n' "$c_label" "$1" "$c_reset" "$2"; }
ok() { printf '%sГОТОВО%s %s\n' "$c_ok" "$c_reset" "$1"; }
warn() { printf '%sВНИМАНИЕ%s %s\n' "$c_warn" "$c_reset" "$1" >&2; }
fail() { printf '%sОШИБКА%s %s\n' "$c_error" "$c_reset" "$1" >&2; exit 1; }

access_block_row() {
  local value=$1 length padding
  length=$(printf '%s' "$value" | wc -m)
  padding=$((66 - length))
  ((padding >= 0)) || padding=0
  printf '%s│%s  %s%*s%s│%s\n' "$c_label" "$c_reset" "$value" "$padding" '' "$c_label" "$c_reset"
}

access_block() {
  local title=$1
  shift
  printf '\n'
  header_line
  printf '%s%s%s\n' "$c_label" "$title" "$c_reset"
  line
  while (($#)); do
    printf '  %s\n' "$1"
    shift
  done
  header_line
}

init_log() {
  touch "$log_file"
  chmod 600 "$log_file"
  printf '\n[%s] installer started\n' "$(date -Is)" >>"$log_file"
}

installation_message() {
  case "$1" in
    *операционной*|*конфликтующих*|*DNS*) printf 'Проверяем готовность сервера к установке' ;;
    *пакетов*) printf 'Загружаем и устанавливаем необходимые компоненты' ;;
    *ресурсов*) printf 'Проверяем память и подготавливаем ресурсы для сборки' ;;
    *базы*) printf 'Готовим защищённое хранилище данных' ;;
    *Сборка*) printf 'Подготавливаем веб-панель к работе' ;;
    *сервис*) printf 'Настраиваем безопасный запуск компонентов' ;;
    *) printf 'Настраиваем выбранные компоненты' ;;
  esac
}

installation_status_bar() {
  local position=$1 index bar=""
  for index in $(seq 0 27); do
    [[ "$index" -eq "$position" ]] && bar+="${c_ok}█${c_reset}" || bar+="${c_muted}░${c_reset}"
  done
  printf '\r\033[K%s[%s]%s' "$c_label" "$bar" "$c_reset"
}

run_stage() {
  local number=$1 label=$2 pid position=0 message
  message=$(installation_message "$label")
  render_step ''
  printf 'Выполняется загрузка, установка и настройка компонентов.\n\n'
  installation_status_bar "$position"
  printf '\n%s%s%s\n\n' "$c_label" "$message" "$c_reset"
  printf '%sПожалуйста, дождитесь окончания. Не закрывайте терминал\n' "$c_warn"
  printf 'и не прерывайте установку.%s\n' "$c_reset"
  shift 2
  "$@" >>"$log_file" 2>&1 &
  pid=$!
  while kill -0 "$pid" >/dev/null 2>&1; do
    printf '\033[5A'
    installation_status_bar "$position"
    printf '\033[5B'
    position=$(((position + 1) % 28))
    sleep 0.2
  done
  wait "$pid" || {
    local last_log_line
    printf '\r\033[K\n'
    last_log_line=$(tail -n 1 "$log_file" 2>/dev/null || true)
    last_log_line=${last_log_line%.}
    if [[ -n "$last_log_line" ]]; then
      fail "Этап «$label» завершился с ошибкой: $last_log_line. Журнал: $log_file"
    fi
    fail "Этап «$label» завершился с ошибкой. Журнал: $log_file"
  }
  printf '\033[5A'
  installation_status_bar 27
  printf '\033[5B\n'
  ok "$label"
}

check_os() {
  . /etc/os-release
  case "${ID}:${VERSION_ID}" in
    ubuntu:24.04|ubuntu:26.04|debian:12|debian:13) ;;
    *) fail "Поддерживаются Ubuntu 24.04/26.04 и Debian 12/13." ;;
  esac
}

check_clean_host() {
  local path
  if [[ "$install_panel" == true ]]; then
    for path in /etc/x-ui /usr/local/x-ui /etc/3x-ui-plus.env; do
      [[ ! -e "$path" ]] || fail "Обнаружена существующая установка 3x-ui: $path"
    done
    if systemctl cat x-ui.service >/dev/null 2>&1; then
      fail 'Обнаружена существующая служба 3x-ui.'
    fi
  fi
  if [[ "$install_manager" == true ]]; then
    for path in "$config_dir" "$install_dir"; do
      [[ ! -e "$path" ]] || fail "Обнаружена существующая установка SubManager: $path"
    done
    if systemctl cat "$service_name.service" >/dev/null 2>&1; then
      fail 'Обнаружена существующая служба SubManager.'
    fi
  fi
  return 0
}

valid_domain() {
  [[ ${#1} -le 253 && "$1" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]
}

valid_admin_path() {
  [[ "$1" =~ ^[A-Za-z0-9_-]{8,64}$ ]]
}

random_value() {
  openssl rand -base64 "$1" | tr -d '=+/\n' | head -c "$2"
}

free_port() {
  local candidate
  while :; do
    candidate=$((20000 + (RANDOM << 1) % 30000))
    ss -H -ltn "sport = :$candidate" | grep -q . || { printf '%s\n' "$candidate"; return; }
  done
}

memory_bytes() {
  awk '/^MemTotal:/ { print $2 * 1024; exit }' /proc/meminfo
}

active_swap_bytes() {
  swapon --show=SIZE --noheadings --bytes --raw 2>/dev/null | awk '{ total += $1 } END { print total + 0 }'
}

available_disk_bytes() {
  df -PB1 / | awk 'NR == 2 { print $4 }'
}

submanager_build_capacity() {
  local ram_bytes swap_bytes target_swap_bytes required_swap_bytes available_bytes reserve_bytes
  ram_bytes=$(memory_bytes)
  swap_bytes=$(active_swap_bytes)
  target_swap_bytes=$((2 * 1024 * 1024 * 1024))
  reserve_bytes=$((4 * 1024 * 1024 * 1024))
  [[ "$ram_bytes" =~ ^[0-9]+$ && "$swap_bytes" =~ ^[0-9]+$ ]] || return 1
  ((ram_bytes >= target_swap_bytes || swap_bytes + 1048576 >= target_swap_bytes)) && return 0
  required_swap_bytes=$((target_swap_bytes - swap_bytes))
  [[ ! -e "$swap_file" ]] || return 1
  available_bytes=$(available_disk_bytes)
  [[ "$available_bytes" =~ ^[0-9]+$ ]] && ((available_bytes >= required_swap_bytes + reserve_bytes))
}

prepare_component_options() {
  [[ "$install_manager" == true ]] || return 0
  if submanager_build_capacity; then
    return 0
  fi
  install_manager=false
  manager_build_available=false
  manager_resource_error='Недостаточно ресурсов для безопасной сборки SubManager. 3x-ui можно установить без него.'
}

ensure_submanager_build_resources() {
  local ram_bytes swap_bytes target_swap_bytes required_swap_bytes available_bytes reserve_bytes swap_mebib
  ram_bytes=$(memory_bytes)
  swap_bytes=$(active_swap_bytes)
  target_swap_bytes=$((2 * 1024 * 1024 * 1024))
  reserve_bytes=$((4 * 1024 * 1024 * 1024))
  [[ "$ram_bytes" =~ ^[0-9]+$ && "$swap_bytes" =~ ^[0-9]+$ ]] || fail 'Не удалось определить доступную RAM или swap.'
  ((ram_bytes >= target_swap_bytes || swap_bytes + 1048576 >= target_swap_bytes)) && return 0
  required_swap_bytes=$((target_swap_bytes - swap_bytes))
  [[ ! -e "$swap_file" ]] || fail "Файл $swap_file уже существует и не может быть безопасно изменён."
  available_bytes=$(available_disk_bytes)
  [[ "$available_bytes" =~ ^[0-9]+$ && "$available_bytes" -ge $((required_swap_bytes + reserve_bytes)) ]] || fail 'Недостаточно свободного места для swap и сборки SubManager.'
  if command -v fallocate >/dev/null 2>&1; then
    fallocate -l "$required_swap_bytes" "$swap_file" || rm -f -- "$swap_file"
  fi
  if [[ ! -s "$swap_file" ]]; then
    swap_mebib=$(((required_swap_bytes + 1048575) / 1048576))
    dd if=/dev/zero of="$swap_file" bs=1M count="$swap_mebib" status=none
  fi
  chmod 600 "$swap_file"
  mkswap "$swap_file" >/dev/null
  swapon "$swap_file"
  grep -qsF "$swap_file none swap sw 0 0" /etc/fstab || printf '%s none swap sw 0 0\n' "$swap_file" >>/etc/fstab
  swap_bytes=$(active_swap_bytes)
  ((swap_bytes + 1048576 >= target_swap_bytes)) || fail 'Swap создан, но требуемый объём не подключён.'
}

public_ipv4() {
  local value=$1 a b c d
  [[ "$value" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
  IFS=. read -r a b c d <<<"$value"
  ((10#$a <= 255 && 10#$b <= 255 && 10#$c <= 255 && 10#$d <= 255)) || return 1
  ((a != 0 && a != 10 && a != 127 && !(a == 169 && b == 254) && !(a == 172 && b >= 16 && b <= 31) && !(a == 192 && b == 168) && a < 224))
}

resolve_server_ipv4() {
  [[ -n "$dns_server_ip" ]] && { printf '%s\n' "$dns_server_ip"; return 0; }
  dns_server_ip=$(curl -4fsS --max-time 10 https://api.ipify.org | tr -d '[:space:]')
  public_ipv4 "$dns_server_ip" || { dns_server_ip=""; return 1; }
  printf '%s\n' "$dns_server_ip"
}

validate_domain_dns() {
  local domain=$1 server_ip answer
  if [[ ${SANDBOX_VISUAL:-false} == true ]]; then
    domain_dns_result='Проверка в sandbox пройдена'
    return 0
  fi
  domain_dns_result='DNS-тест пройден'
  server_ip=$(resolve_server_ipv4) || { domain_error='Не удалось определить публичный IPv4-адрес сервера.'; return 1; }
  answer=$(getent ahostsv4 "$domain" | awk 'NR == 1 { print $1 }')
  [[ "$answer" == "$server_ip" ]] || { domain_error="A-запись $domain должна указывать на $server_ip."; return 1; }
}

validate_dns() {
  local domain
  local -a domains=()
  [[ "$install_panel" == true ]] && domains+=("$site_domain" "$panel_domain" "$links_domain")
  [[ "$install_manager" == true ]] && domains+=("$manager_domain")
  [[ "$install_fileup" == true ]] && domains+=("$fileup_panel_domain" "$fileup_public_domain")
  for domain in "${domains[@]}"; do
    validate_domain_dns "$domain" || fail "$domain_error"
  done
}

exit_installer() {
  render_step 'Установка отменена'
  printf 'Установщик завершил работу без внесения изменений.\n'
  exit 0
}

read_menu_key() {
  local key sequence
  IFS= read -rsn1 key
  if [[ "$key" == $'\e' ]]; then
    IFS= read -rsn2 -t 0.2 sequence || true
    case "$sequence" in
      '[A') printf 'up' ;;
      '[B') printf 'down' ;;
      *) printf 'escape' ;;
    esac
    return
  fi
  case "$key" in
    '') printf 'enter' ;;
    q|Q) printf 'exit' ;;
    *) printf '%s' "$key" ;;
  esac
}

navigation_hint() {
  printf '%s[ENTER — Далее | 0 — Назад | Q — Выход]%s' "$c_warn" "$c_reset"
}

read_footered_input() {
  local variable=$1 hidden=${2:-false} input
  printf '\n%s> %s' "$c_ok" "$c_reset"
  printf '\n\n\n'
  navigation_hint
  printf '\n'
  [[ "$interactive" == true ]] && printf '\033[4A\r\033[2C'
  if [[ "$hidden" == true ]]; then
    IFS= read -e -r -s input
    printf '\n'
  else
    read -e -r input
  fi
  printf -v "$variable" '%s' "$input"
}

render_manager_screen() {
  render_step 'Учётные данные SubManager'
  [[ -n "$admin_username" ]] && printf 'Администратор: %s%s%s\n' "$c_ok" "$admin_username" "$c_reset"
  [[ -n "$form_error" ]] && printf '\n%s%s%s\n' "$c_error" "$form_error" "$c_reset"
}

render_domain_choice() {
  local label=$1 domain=$2
  printf '%s%s %s%s%s %s(%s%s%s)%s\n' "$c_label" "$label" "$c_ok" "$domain" "$c_reset" "$c_label" "$c_ok" "$domain_dns_result" "$c_label" "$c_reset"
}

render_domain_screen() {
  render_step 'Домены'
  [[ -n "$site_domain" ]] && render_domain_choice 'Для веб-сайта и REALITY выбран домен:' "$site_domain"
  [[ -n "$panel_domain" ]] && render_domain_choice 'Для панели 3x-ui выбран домен:' "$panel_domain"
  [[ -n "$links_domain" ]] && render_domain_choice 'Для подписок 3x-ui выбран домен:' "$links_domain"
  [[ -n "$manager_domain" ]] && render_domain_choice 'Для SubManager выбран домен:' "$manager_domain"
  [[ -n "$fileup_panel_domain" ]] && render_domain_choice 'Для панели FileUpShare выбран домен:' "$fileup_panel_domain"
  [[ -n "$fileup_public_domain" ]] && render_domain_choice 'Для публичных страниц FileUpShare выбран домен:' "$fileup_public_domain"
  [[ -n "$domain_error" ]] && printf '\n%s%s%s\n' "$c_error" "$domain_error" "$c_reset"
}

choose_components() {
  local selected=0 key marker cursor selected_item label
  while :; do
    if [[ "$interactive" == true ]]; then
      printf '\033[5;1H\033[J'
    else
      printf '\n'
    fi
    printf '%sСкрипт автоматически установит на сервере все необходимые компоненты и зависимости.%s\n' "$c_muted" "$c_reset"
    printf '%sВыберите компоненты:%s\n\n' "$c_warn" "$c_reset"
    for selected_item in 0 1 2; do
      case "$selected_item" in
        0)
          [[ "$install_panel" == true ]] && marker="${c_ok}■${c_reset}" || marker="${c_label}□${c_reset}"
          label='3x-ui: панель, сайт и подписки'
          ;;
        1)
          [[ "$install_manager" == true ]] && marker="${c_ok}■${c_reset}" || marker="${c_label}□${c_reset}"
          if [[ "$manager_build_available" == true ]]; then
            label='SubManager: панель и заглушка'
          else
            label='SubManager: недоступен из-за ресурсов сервера'
          fi
          ;;
        2)
          [[ "$install_fileup" == true ]] && marker="${c_ok}■${c_reset}" || marker="${c_label}□${c_reset}"
          label='FileUpShare: панель и публичные страницы'
          ;;
      esac
      [[ "$selected" -eq "$selected_item" ]] && cursor="${c_ok}❯${c_reset}" || cursor=' '
      printf '%s  %s  %s%s\n' "$cursor" "$marker" "$c_label" "$label"
      printf '%s' "$c_reset"
    done
    [[ -n "$manager_resource_error" ]] && printf '\n%s%s%s\n' "$c_warn" "$manager_resource_error" "$c_reset"
    printf '\n'
    [[ "$selected" -eq 3 ]] && cursor="${c_ok}❯${c_reset}" || cursor=' '
    printf '%s  %sДалее%s\n' "$cursor" "$c_label" "$c_reset"
    [[ "$selected" -eq 4 ]] && cursor="${c_ok}❯${c_reset}" || cursor=' '
    printf '%s  %sВыход из установщика%s\n' "$cursor" "$c_label" "$c_reset"
    printf '\n%s↑ ↓ — перемещение    Enter — выбрать%s\n' "$c_muted" "$c_reset"
    key=$(read_menu_key)
    case "$key" in
      up) selected=$(((selected + 4) % 5)) ;;
      down) selected=$(((selected + 1) % 5)) ;;
      exit) exit_installer ;;
      enter)
        case "$selected" in
          0) [[ "$install_panel" == true ]] && install_panel=false || install_panel=true ;;
          1)
            if [[ "$manager_build_available" == true ]]; then
              [[ "$install_manager" == true ]] && install_manager=false || install_manager=true
            else
              warn "$manager_resource_error"
              sleep 1
            fi
            ;;
          2) [[ "$install_fileup" == true ]] && install_fileup=false || install_fileup=true ;;
          3)
            [[ "$install_panel" == true || "$install_manager" == true || "$install_fileup" == true ]] && return 0
            warn 'Выберите хотя бы один компонент.'
            sleep 1
            ;;
          4) exit_installer ;;
        esac
        ;;
    esac
  done
}

read_domain() {
  local variable=$1 label=$2 hint=$3 current value forbidden
  shift 3
  current=${!variable}
  domain_error=""
  while :; do
    render_domain_screen
    printf '\n%s%s%s\n' "$c_ok" "$label" "$c_reset"
    [[ -n "$hint" ]] && printf '%s%s%s\n' "$c_hint" "$hint" "$c_reset"
    printf '\n%s> %s' "$c_ok" "$c_reset"
    printf '\n\n\n'
    navigation_hint
    printf '\n'
    [[ "$interactive" == true ]] && printf '\033[4A\r\033[2C'
    read -e -r -i "$current" value
    [[ "$value" == q || "$value" == Q || "$value" == "${current}q" || "$value" == "${current}Q" ]] && exit_installer
    [[ "$value" == 0 || "$value" == "${current}0" ]] && return 10
    value=${value,,}
    valid_domain "$value" || { domain_error='Введите корректный домен.'; continue; }
    for forbidden in "$@"; do
      [[ "$value" != "$forbidden" ]] || { domain_error='Используйте другой домен.'; continue 2; }
    done
    validate_domain_dns "$value" || continue
    printf -v "$variable" '%s' "$value"
    domain_error=""
    return 0
  done
}

review_domains() {
  local choice
  domain_error=""
  while :; do
    render_domain_screen
    printf '\n%sПроверьте выбор и нажмите ENTER, чтобы продолжить:%s\n' "$c_label" "$c_reset"
    read_footered_input choice
    case "$choice" in
      '') return 0 ;;
      0) return 10 ;;
      q|Q) exit_installer ;;
      *) domain_error='Для продолжения нажмите ENTER.' ;;
    esac
  done
}

configure_domains() {
  local -a fields=()
  local step=0 field
  [[ "$install_panel" == true ]] && fields+=(site panel links)
  [[ "$install_manager" == true ]] && fields+=(manager)
  [[ "$install_fileup" == true ]] && fields+=(fileup_panel fileup_public)
  for field in "${fields[@]}"; do
    case "$field" in
      site) [[ -n "$site_domain" ]] || break ;;
      panel) [[ -n "$panel_domain" ]] || break ;;
      links) [[ -n "$links_domain" ]] || break ;;
      manager) [[ -n "$manager_domain" ]] || break ;;
      fileup_panel) [[ -n "$fileup_panel_domain" ]] || break ;;
      fileup_public) [[ -n "$fileup_public_domain" ]] || break ;;
    esac
    step=$((step + 1))
  done
  while :; do
    if ((step == ${#fields[@]})); then
      if review_domains; then
        return 0
      else
        step=$((step - 1))
        continue
      fi
    fi
    field=${fields[$step]}
    case "$field" in
      site)
        if read_domain site_domain 'Введите домен для веб-сайта и REALITY:' 'Панель не использует этот домен. При настройке REALITY его можно указать в списке SNI.'; then
          step=$((step + 1))
        elif ((step > 0)); then
          step=$((step - 1))
        else
          return 10
        fi
        ;;
      panel)
        if read_domain panel_domain 'Введите домен панели 3x-ui:' '' "$site_domain"; then
          step=$((step + 1))
        elif ((step > 0)); then
          step=$((step - 1))
        else
          return 10
        fi
        ;;
      links)
        if read_domain links_domain 'Домен для подписок 3x-ui:' '' "$site_domain" "$panel_domain"; then
          step=$((step + 1))
        elif ((step > 0)); then
          step=$((step - 1))
        else
          return 10
        fi
        ;;
      manager)
        if read_domain manager_domain 'Введите домен панели SubManager:' '' "$site_domain" "$panel_domain" "$links_domain"; then
          step=$((step + 1))
        elif ((step > 0)); then
          step=$((step - 1))
        else
          return 10
        fi
        ;;
      fileup_panel)
        if read_domain fileup_panel_domain 'Введите домен панели FileUpShare:' '' "$site_domain" "$panel_domain" "$links_domain" "$manager_domain"; then
          step=$((step + 1))
        elif ((step > 0)); then step=$((step - 1)); else return 10; fi
        ;;
      fileup_public)
        if read_domain fileup_public_domain 'Введите домен публичных страниц FileUpShare:' '' "$site_domain" "$panel_domain" "$links_domain" "$manager_domain" "$fileup_panel_domain"; then
          step=$((step + 1))
        elif ((step > 0)); then step=$((step - 1)); else return 10; fi
        ;;
    esac
  done
}

page_has_content() {
  [[ -s "$landing_page_file" ]] && grep -q '[^[:space:]]' "$landing_page_file"
}

open_landing_page_editor() {
  if ! command -v nano >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq >/dev/null
    apt-get install -y -qq --no-install-recommends nano >/dev/null
  fi
  [[ -e "$landing_page_file" ]] || : >"$landing_page_file"
  nano "$landing_page_file"
}

configure_landing_page() {
  local selected=0 key cursor
  while :; do
    render_step 'Веб-сайт заглушка (страница)'
    if [[ "$landing_page_mode" == custom ]]; then
      if page_has_content; then
        printf '%sСтраница добавлена%s\n\n' "$c_ok" "$c_reset"
      else
        printf '%sВвод пустой. Нажмите «Редактировать», чтобы изменить страницу. Убедитесь, что выходите из редактора с сохранением ввода. Или нажмите «Продолжить», чтобы установить стандартную страницу-заглушку.%s\n\n' "$c_error" "$c_reset"
      fi
      [[ "$selected" -eq 0 ]] && cursor="${c_ok}❯${c_reset}" || cursor=' '
      printf '%s  %sРедактировать%s\n' "$cursor" "$c_label" "$c_reset"
      [[ "$selected" -eq 1 ]] && cursor="${c_ok}❯${c_reset}" || cursor=' '
      printf '%s  %sПродолжить%s\n' "$cursor" "$c_label" "$c_reset"
      [[ "$selected" -eq 2 ]] && cursor="${c_ok}❯${c_reset}" || cursor=' '
      printf '%s  %sНазад%s\n' "$cursor" "$c_label" "$c_reset"
      [[ "$selected" -eq 3 ]] && cursor="${c_ok}❯${c_reset}" || cursor=' '
      printf '%s  %sВыход%s\n' "$cursor" "$c_label" "$c_reset"
      printf '\n%s↑ ↓ — перемещение    Enter — выбрать%s\n' "$c_muted" "$c_reset"
      key=$(read_menu_key)
      case "$key" in
        up) selected=$(((selected + 3) % 4)) ;;
        down) selected=$(((selected + 1) % 4)) ;;
        exit) exit_installer ;;
        enter)
          case "$selected" in
            0) open_landing_page_editor ;;
            1) page_has_content || landing_page_mode=default; return 0 ;;
            2) return 10 ;;
            3) exit_installer ;;
          esac
          ;;
      esac
    else
      printf '%sВыберите «По умолчанию», если хотите использовать готовую страницу-заглушку.\n' "$c_hint"
      printf 'Выберите «Добавить свою», чтобы добавить HTML-код своей страницы с помощью\n'
      printf 'редактора nano — он откроется автоматически. Страницу всегда можно изменить\n'
      printf 'или удалить позднее. Она будет располагаться в каталоге\n'
      printf '/var/www/3x-ui-packplus/ на вашем VPS.%s\n\n' "$c_reset"
      [[ "$selected" -eq 0 ]] && cursor="${c_ok}❯${c_reset}" || cursor=' '
      printf '%s  %sПо умолчанию (стандартная заглушка)%s\n' "$cursor" "$c_label" "$c_reset"
      [[ "$selected" -eq 1 ]] && cursor="${c_ok}❯${c_reset}" || cursor=' '
      printf '%s  %sДобавить свою%s\n' "$cursor" "$c_label" "$c_reset"
      [[ "$selected" -eq 2 ]] && cursor="${c_ok}❯${c_reset}" || cursor=' '
      printf '%s  %sНазад%s\n' "$cursor" "$c_label" "$c_reset"
      [[ "$selected" -eq 3 ]] && cursor="${c_ok}❯${c_reset}" || cursor=' '
      printf '%s  %sВыход%s\n' "$cursor" "$c_label" "$c_reset"
      printf '\n%s↑ ↓ — перемещение    Enter — выбрать%s\n' "$c_muted" "$c_reset"
      key=$(read_menu_key)
      case "$key" in
        up) selected=$(((selected + 3) % 4)) ;;
        down) selected=$(((selected + 1) % 4)) ;;
        exit) exit_installer ;;
        enter)
          case "$selected" in
            0) landing_page_mode=default; return 0 ;;
            1) landing_page_mode=custom; selected=0; open_landing_page_editor ;;
            2) return 10 ;;
            3) exit_installer ;;
          esac
          ;;
      esac
    fi
  done
}

configure_manager() {
  local value repeated
  [[ "$install_manager" == true ]] || return 0
  admin_path=${admin_path:-$(random_value 32 24)}
  form_error=""
  while :; do
    render_manager_screen
    printf '\n%sВведите имя администратора:%s\n' "$c_ok" "$c_reset"
    read_footered_input value
    [[ "$value" == q || "$value" == Q ]] && exit_installer
    [[ "$value" == 0 ]] && return 10
    [[ "$value" =~ ^[A-Za-z0-9._-]{3,64}$ ]] && { admin_username=$value; form_error=""; break; }
    form_error='Используйте 3–64 буквы, цифры, точки, символы подчёркивания или дефисы.'
  done
  while :; do
    render_manager_screen
    printf '\n%sВведите пароль администратора:%s\n' "$c_ok" "$c_reset"
    read_footered_input value true
    [[ "$value" == q || "$value" == Q ]] && exit_installer
    [[ "$value" == 0 ]] && return 10
    render_manager_screen
    printf '\n%sПовторите пароль администратора:%s\n' "$c_ok" "$c_reset"
    read_footered_input repeated true
    [[ "$repeated" == q || "$repeated" == Q ]] && exit_installer
    [[ "$repeated" == 0 ]] && return 10
    [[ ${#value} -ge 6 && "$value" == "$repeated" ]] && { admin_password=$value; form_error=""; break; }
    form_error='Пароли должны совпадать и содержать не менее 6 символов.'
  done
  app_port=$(free_port)
}

configure_panel_version() {
  local value
  [[ "$install_panel" == true ]] || return 0
  render_step 'Версия 3x-ui'
  printf '%sВведите тег версии 3x-ui (например 3.10.0) или оставьте поле пустым, чтобы установить последнюю актуальную версию:%s\n' "$c_ok" "$c_reset"
  read_footered_input value
  [[ "$value" == q || "$value" == Q ]] && exit_installer
  [[ "$value" == 0 ]] && return 10
  panel_version=$value
}

confirm_configuration() {
  local selected=0 key cursor
  while :; do
    render_step 'Проверьте параметры установки'
    if [[ "$install_panel" == true ]]; then
      printf '3x-ui: %sвключено%s\n' "$c_ok" "$c_reset"
    else
      printf '3x-ui: %sвыключено%s\n' "$c_error" "$c_reset"
    fi
    if [[ "$install_manager" == true ]]; then
      printf 'SubManager: %sвключено%s\n' "$c_ok" "$c_reset"
    else
      printf 'SubManager: %sвыключено%s\n' "$c_error" "$c_reset"
    fi
    printf '\n'
    if [[ "$install_panel" == true ]]; then
      printf 'Домен веб-сайта: %s%s%s\n' "$c_ok" "$site_domain" "$c_reset"
      printf 'Домен панели: %s%s%s\n' "$c_ok" "$panel_domain" "$c_reset"
      printf 'Домен подписок 3x-ui: %s%s%s\n' "$c_ok" "$links_domain" "$c_reset"
    fi
    [[ "$install_manager" == true ]] && printf 'Домен SubManager: %s%s%s\n' "$c_ok" "$manager_domain" "$c_reset"
    if [[ "$install_fileup" == true ]]; then
      printf 'Домен панели FileUpShare: %s%s%s\n' "$c_ok" "$fileup_panel_domain" "$c_reset"
      printf 'Домен публичных страниц FileUpShare: %s%s%s\n' "$c_ok" "$fileup_public_domain" "$c_reset"
    fi
    printf '\n'
    [[ "$selected" -eq 0 ]] && cursor="${c_ok}❯${c_reset}" || cursor=' '
    printf '%s  %sПодтвердить и начать установку%s\n' "$cursor" "$c_label" "$c_reset"
    [[ "$selected" -eq 1 ]] && cursor="${c_ok}❯${c_reset}" || cursor=' '
    printf '%s  %sНазад%s\n' "$cursor" "$c_label" "$c_reset"
    [[ "$selected" -eq 2 ]] && cursor="${c_ok}❯${c_reset}" || cursor=' '
    printf '%s  %sВыход%s\n' "$cursor" "$c_label" "$c_reset"
    printf '\n%s↑ ↓ — перемещение    Enter — выбрать%s\n' "$c_muted" "$c_reset"
    key=$(read_menu_key)
    case "$key" in
      up) selected=$(((selected + 2) % 3)) ;;
      down) selected=$(((selected + 1) % 3)) ;;
      1) return 0 ;;
      0) return 10 ;;
      exit) exit_installer ;;
      enter)
        case "$selected" in
          0) return 0 ;;
          1) return 10 ;;
          2) exit_installer ;;
        esac
        ;;
    esac
  done
}

collect_input() {
  local stage=1
  while :; do
    case "$stage" in
      1) choose_components; stage=2 ;;
      2)
        if configure_domains; then stage=3; else stage=1; fi
        ;;
      3)
        if configure_landing_page; then stage=4; else stage=2; fi
        ;;
      4)
        if configure_manager; then stage=5; else stage=3; fi
        ;;
      5)
        if configure_panel_version; then stage=6; elif [[ "$install_manager" == true ]]; then stage=4; else stage=3; fi
        ;;
      6)
        if confirm_configuration; then return; elif [[ "$install_panel" == true ]]; then stage=5; elif [[ "$install_manager" == true ]]; then stage=4; else stage=3; fi
        ;;
    esac
  done
}

install_nodejs() {
  local major
  if command -v node >/dev/null 2>&1; then
    major=$(node -p 'process.versions.node.split(".")[0]')
    ((major >= 20)) && return 0
  fi
  install -d -m 755 /etc/apt/keyrings
  curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key | gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg
  chmod 644 /etc/apt/keyrings/nodesource.gpg
  printf 'deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_20.x nodistro main\n' >/etc/apt/sources.list.d/nodesource.list
  apt-get update
  apt-get install -y --no-install-recommends nodejs
  major=$(node -p 'process.versions.node.split(".")[0]')
  ((major >= 20)) || fail "Требуется Node.js 20 или новее; установлена версия $(node --version)."
}

record_managed_packages() {
  local -a packages=(ca-certificates curl git gpg jq openssl dnsutils iproute2 nginx-full certbot)
  local package node_major=0
  [[ "$install_panel" == true ]] && packages+=(sqlite3)
  [[ "$install_manager" == true ]] && packages+=(postgresql postgresql-contrib)
  for package in "${packages[@]}"; do
    dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null | grep -qx installed || managed_packages+=("$package")
  done
  if [[ "$install_manager" == true || "$install_fileup" == true ]]; then
    command -v node >/dev/null 2>&1 && node_major=$(node -p 'process.versions.node.split(".")[0]')
    if ((node_major < 20)); then
      dpkg-query -W -f='${db:Status-Status}' nodejs 2>/dev/null | grep -qx installed || managed_packages+=(nodejs)
      node_source_installed=true
    fi
  fi
}

install_packages() {
  local -a packages=(ca-certificates curl git gpg jq openssl dnsutils iproute2 nginx-full certbot)
  [[ "$install_panel" == true ]] && packages+=(sqlite3)
  [[ "$install_manager" == true ]] && packages+=(postgresql postgresql-contrib)
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y --no-install-recommends "${packages[@]}"
  [[ "$install_manager" == true || "$install_fileup" == true ]] && install_nodejs
}

prepare_database() {
  local database_password=$1 sql_password
  sql_password=${database_password//\'/\'\'}
  systemctl enable --now postgresql
  runuser -u postgres -- psql -v ON_ERROR_STOP=1 <<SQL
CREATE ROLE subscription_server LOGIN PASSWORD '$sql_password';
CREATE DATABASE subscription_server OWNER subscription_server;
SQL
}

write_environment() {
  local database_password=$1 jwt_secret=$2
  install -d -m 750 -o root -g "$service_user" "$config_dir"
  cat >"$config_dir/server.env" <<EOF
DATABASE_URL=postgresql://subscription_server:$database_password@127.0.0.1:5432/subscription_server
JWT_SECRET=$jwt_secret
ADMIN_PATH=$admin_path
PORT=$app_port
HOSTNAME=127.0.0.1
NODE_ENV=production
EOF
  chown root:"$service_user" "$config_dir/server.env"
  chmod 640 "$config_dir/server.env"
}

build_application() {
  local database_password=$1 drizzle_config
  rm -rf "$install_dir"
  install -d -m 750 -o root -g "$service_user" "$install_dir"
  tar --exclude-vcs --exclude=node_modules --exclude=.next -C "$manager_source_dir" -cf - . | tar -C "$install_dir" -xf -
  [[ -f "$install_dir/package.json" && -f "$install_dir/package-lock.json" && -f "$install_dir/next.config.ts" && -d "$install_dir/src" && -d "$install_dir/public" ]] || fail "Файлы SubManager скопированы не полностью."
  cat >"$install_dir/.env" <<EOF
DATABASE_URL=postgresql://subscription_server:$database_password@127.0.0.1:5432/subscription_server
JWT_SECRET=$jwt_secret
ADMIN_PATH=$admin_path
PORT=$app_port
HOSTNAME=127.0.0.1
NODE_ENV=production
EOF
  node -e 'const fs=require("fs"); const [file,path]=process.argv.slice(1); const marker="const nextConfig: NextConfig = {"; const source=fs.readFileSync(file,"utf8"); if (!source.includes(marker)) throw new Error("SubManager next.config.ts marker не найден"); const prefix=`const configuredPath = process.env.ADMIN_PATH?.trim() ?? "";\nconst adminPath = configuredPath ? \`/\${configuredPath.replace(/^\\/+|\\/+$/g, "")}\` : "";\n\n`; fs.writeFileSync(file, source.replace(marker, prefix + marker + "\n  basePath: adminPath,"));' "$install_dir/next.config.ts" "$admin_path"
  local npm_registry=https://registry.npmjs.org
  if ! curl -4fsSI --connect-timeout 10 --max-time 20 "$npm_registry/" >/dev/null; then
    npm_registry=https://registry.yarnpkg.com
  fi
  printf 'Используется npm registry: %s\n' "$npm_registry"
  (
    cd "$install_dir"
    NODE_OPTIONS="${NODE_OPTIONS:-} --dns-result-order=ipv4first --max-old-space-size=768" npm ci --include=dev --registry="$npm_registry" --fetch-retries=3 --fetch-retry-mintimeout=1000 --fetch-retry-maxtimeout=10000 --fetch-timeout=60000 --no-audit --no-fund
  )
  drizzle_config=$(mktemp /tmp/submanager-drizzle.XXXXXX.json)
  jq -n --arg schema "$install_dir/src/db/schema.ts" --arg url "postgresql://subscription_server:$database_password@127.0.0.1:5432/subscription_server" '{dialect:"postgresql",schema:$schema,dbCredentials:{url:$url}}' >"$drizzle_config"
  (
    cd "$install_dir"
    ./node_modules/.bin/drizzle-kit push --config "$drizzle_config" --force
    # RootLayout needs at least one persisted setting for stable first-run hydration.
    # This is the default dashboard size and is never overwritten.
    PGPASSWORD="$database_password" psql -X -v ON_ERROR_STOP=1 --host=127.0.0.1 --username=subscription_server --dbname=subscription_server <<'SQL'
INSERT INTO settings(key, value) VALUES ('fontSize', '16')
ON CONFLICT (key) DO NOTHING;
SQL
    set -a
    . "$config_dir/server.env"
    set +a
    NODE_OPTIONS="${NODE_OPTIONS:-} --dns-result-order=ipv4first --max-old-space-size=768" npm run build
  )
  rm -f -- "$drizzle_config"
  install -d -m 750 -o root -g "$service_user" "$install_dir/.next/standalone/.next"
  cp -a "$install_dir/.next/static" "$install_dir/.next/standalone/.next/static"
  install -d -m 750 -o root -g "$service_user" "$install_dir/.next/standalone/public"
  cp -a "$install_dir/public/." "$install_dir/.next/standalone/public/"
  chown -R root:"$service_user" "$install_dir"
  chmod -R u=rwX,g=rX,o= "$install_dir"
  chmod o+x "$install_dir" "$install_dir/.next" "$install_dir/.next/standalone" "$install_dir/.next/standalone/.next"
  find "$install_dir/.next/standalone/.next/static" -type d -exec chmod 755 {} +
  find "$install_dir/.next/standalone/.next/static" -type f -exec chmod 644 {} +
}

write_service() {
  cat >"/etc/systemd/system/$service_name.service" <<EOF
[Unit]
Description=Subscription server
After=network-online.target postgresql.service
Wants=network-online.target postgresql.service

[Service]
Type=simple
User=$service_user
Group=$service_user
WorkingDirectory=$runtime_dir
EnvironmentFile=$config_dir/server.env
ExecStart=/usr/bin/node $runtime_dir/server.js
Restart=on-failure
RestartSec=5
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=strict
ReadWritePaths=/var/lib/$service_name
CapabilityBoundingSet=
AmbientCapabilities=
LockPersonality=true
MemoryDenyWriteExecute=false
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6
RestrictNamespaces=true
RestrictRealtime=true
SystemCallArchitectures=native
UMask=0077

[Install]
WantedBy=multi-user.target
EOF
  install -d -m 750 -o "$service_user" -g "$service_user" "/var/lib/$service_name"
  systemctl daemon-reload
  systemctl enable "$service_name.service"
}

initialize_admin() {
  local response
  systemctl start "$service_name.service"
  for _ in $(seq 1 30); do
    curl -fsS "http://127.0.0.1:$app_port/$admin_path/api/health" >/dev/null 2>&1 && break
    sleep 1
  done
  curl -fsS "http://127.0.0.1:$app_port/$admin_path/api/health" >/dev/null || fail "SubManager runtime did not become ready."
  response=$(curl -fsS -X POST "http://127.0.0.1:$app_port/$admin_path/api/auth/login" -H 'Content-Type: application/json' --data "$(jq -cn --arg username "$admin_username" --arg password "$admin_password" '{username:$username,password:$password}')") || fail "Не удалось создать администратора SubManager."
  [[ "$response" == *'"success":true'* ]] || fail "Не удалось инициализировать администратора SubManager."
}

write_access_summary() {
  local access_file=$config_dir/access.env result_panel_path="" result_panel_user="" result_panel_password="" result_links_path=""
  if [[ "$install_panel" == true ]]; then
    result_panel_path=$(awk -F= '/^PANEL_PATH=/{print $2}' "$config_dir/panel.env")
    result_panel_user=$(awk -F= '/^PANEL_USER=/{print $2}' "$config_dir/panel.env")
    result_panel_password=$(awk -F= '/^PANEL_PASSWORD=/{print $2}' "$config_dir/panel.env")
    result_links_path=$(awk -F= '/^LINKS_PATH=/{print $2}' "$config_dir/panel.env")
  fi
  {
    printf 'INSTALL_PANEL=%q\n' "$install_panel"
    printf 'INSTALL_MANAGER=%q\n' "$install_manager"
    printf 'INSTALL_FILEUP=%q\n' "$install_fileup"
    printf 'SITE_DOMAIN=%q\n' "$site_domain"
    printf 'PANEL_DOMAIN=%q\n' "$panel_domain"
    printf 'LINKS_DOMAIN=%q\n' "$links_domain"
    printf 'LINKS_PATH=%q\n' "$result_links_path"
    printf 'PANEL_PATH=%q\n' "$result_panel_path"
    printf 'PANEL_USER=%q\n' "$result_panel_user"
    printf 'PANEL_PASSWORD=%q\n' "$result_panel_password"
    printf 'MANAGER_DOMAIN=%q\n' "$manager_domain"
    printf 'FILEUP_PANEL_DOMAIN=%q\n' "$fileup_panel_domain"
    printf 'FILEUP_PUBLIC_DOMAIN=%q\n' "$fileup_public_domain"
    printf 'ADMIN_PATH=%q\n' "$admin_path"
    printf 'ADMIN_USERNAME=%q\n' "$admin_username"
    printf 'ADMIN_PASSWORD=%q\n' "$admin_password"
  } >"$access_file"
  chmod 600 "$access_file"
  cat >/usr/local/sbin/packplus <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail
case "${1:-show}" in
  show|'') ;;
  update) exec /usr/local/lib/packplus/manage.sh update ;;
  uninstall|remove) exec /usr/local/lib/packplus/manage.sh uninstall ;;
  *) printf 'Использование: sudo packplus [show|update|uninstall]\n' >&2; exit 2 ;;
esac
access_file=/etc/subscription-server/access.env
[[ ${EUID:-$(id -u)} -eq 0 ]] || { printf 'Запустите команду через sudo: sudo packplus\n' >&2; exit 1; }
[[ -r "$access_file" ]] || { printf 'Данные доступа 3x-ui PackPlus не найдены.\n' >&2; exit 1; }
source "$access_file"
if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR:-} ]]; then
  reset=$'\033[0m'; title=$'\033[1;38;5;51m'; label=$'\033[1;38;5;51m'; ok=$'\033[1;38;5;46m'; warn=$'\033[1;38;5;226m'; bold=$'\033[1m'
else
  reset=""; title=""; label=""; ok=""; warn=""; bold=""
fi
line() { printf '%s' "$label"; printf '═%.0s' {1..64}; printf '%s\n' "$reset"; }
block() {
  local heading=$1
  shift
  printf '\n'; line
  printf '%s%s%s\n' "$label" "$heading" "$reset"
  printf '%s' "$title"
  printf '─%.0s' {1..64}
  printf '%s\n' "$reset"
  while (($#)); do printf '  %s\n' "$1"; shift; done
  line
}
printf '%s3x-ui PackPlus — данные доступа%s\n' "$title" "$reset"
line
if [[ "$INSTALL_PANEL" == true ]]; then
  block '3x-ui: панель, заглушка и подписки' \
    "Сайт и заглушка: https://$SITE_DOMAIN/" \
    "Панель 3x-ui: https://$PANEL_DOMAIN/$PANEL_PATH/" \
    "Подписки клиентов: https://$LINKS_DOMAIN/$LINKS_PATH/<Sub-ID>" \
    "Логин: $PANEL_USER" \
    "Пароль: $PANEL_PASSWORD" \
    'Страница-заглушка: /var/www/3x-ui-packplus/index.html'
fi
if [[ "$INSTALL_PANEL" == true && "$INSTALL_MANAGER" == true ]]; then line; fi
if [[ "$INSTALL_MANAGER" == true ]]; then
  block 'SubManager: панель и заглушка' \
    "Сайт и заглушка: https://$MANAGER_DOMAIN/" \
    "Панель SubManager: https://$MANAGER_DOMAIN/$ADMIN_PATH/" \
    "Логин: $ADMIN_USERNAME" \
    "Пароль: $ADMIN_PASSWORD" \
    'Страница-заглушка: /var/www/3x-ui-packplus/index.html'
fi
if [[ "$INSTALL_FILEUP" == true ]]; then
  block 'FileUpShare: панель управления' \
    "Панель FileUpShare: https://$FILEUP_PANEL_DOMAIN/" \
    'Логин и пароль: задаются при первом входе'
fi
printf '\n%sВнимание! Скопируйте и сохраните эти данные перед выходом.%s\n' "$warn" "$reset"
printf 'Повторный показ данных: %ssudo packplus%s\n' "$bold" "$reset"
EOF
  chmod 700 /usr/local/sbin/packplus
}

install_management_tools() {
  install -d -m 700 /usr/local/lib/packplus
  install -m 700 "$source_dir/installer/manage.sh" /usr/local/lib/packplus/manage.sh
  cat >"$config_dir/project.env" <<EOF
PROJECT_REPO=$project_repo
PROJECT_REF=$project_ref
PACKPLUS_PACKAGES=${managed_packages[*]}
PACKPLUS_NODE_SOURCE=$node_source_installed
EOF
  chmod 600 "$config_dir/project.env"
  cat >/usr/local/sbin/packplus-update <<'EOF'
#!/usr/bin/env bash
exec /usr/local/lib/packplus/manage.sh update
EOF
  cat >/usr/local/sbin/packplus-uninstall <<'EOF'
#!/usr/bin/env bash
exec /usr/local/lib/packplus/manage.sh uninstall
EOF
  chmod 700 /usr/local/sbin/packplus-update /usr/local/sbin/packplus-uninstall
}

main() {
  ui_init
  enter_installer_screen
  trap leave_installer_screen EXIT
  clear_terminal
  init_log
  run_stage 'Проверка системы' 'Проверка операционной системы' check_os
  prepare_component_options
  collect_input
  run_stage 'Проверка сервера' 'Проверка конфликтующих установок' check_clean_host
  run_stage 'Проверка DNS' 'Проверка DNS-записей' validate_dns
  record_managed_packages
  run_stage 'Установка пакетов' 'Установка системных пакетов' install_packages
  local database_password="" jwt_secret=""
  if [[ "$install_manager" == true ]]; then
    run_stage 'Подготовка ресурсов' 'Подготовка ресурсов для сборки SubManager' ensure_submanager_build_resources
    id -u "$service_user" >/dev/null 2>&1 || useradd --system --home-dir /var/lib/$service_name --create-home --shell /usr/sbin/nologin "$service_user"
    database_password=$(random_value 32 32)
    jwt_secret=$(random_value 96 96)
    run_stage 'Подготовка базы данных' 'Создание базы данных SubManager' prepare_database "$database_password"
    write_environment "$database_password" "$jwt_secret"
    run_stage 'Сборка приложения' 'Сборка SubManager на этом сервере' build_application "$database_password"
    run_stage 'Подготовка сервиса' 'Настройка systemd-сервиса SubManager' write_service
    systemctl start "$service_name.service"
  fi
  local fileup_port=""
  if [[ "$install_fileup" == true ]]; then
    fileup_port=$(free_port)
    run_stage 'Сборка FileUpShare' 'Сборка FileUpShare на этом сервере' bash "$source_dir/installer/fileupshare.sh" --panel-domain "$fileup_panel_domain" --public-domain "$fileup_public_domain" --app-port "$fileup_port"
  fi
  local -a integration_args=(--landing-page-mode "$landing_page_mode")
  [[ "$landing_page_mode" == custom ]] && integration_args+=(--landing-page-file "$landing_page_file")
  [[ "$install_panel" == true ]] && integration_args+=(--site-domain "$site_domain" --panel-domain "$panel_domain" --links-domain "$links_domain" --panel-version "$panel_version")
  [[ "$install_manager" == true ]] && integration_args+=(--manager-domain "$manager_domain" --admin-path "$admin_path" --app-port "$app_port")
  [[ "$install_fileup" == true ]] && integration_args+=(--fileup-panel-domain "$fileup_panel_domain" --fileup-public-domain "$fileup_public_domain" --fileup-port "$fileup_port")
  run_stage 'Настройка веб-доступа' 'Настройка публичного доступа' bash "$source_dir/installer/panel.sh" "${integration_args[@]}"
  [[ "$install_manager" == true ]] && initialize_admin
  write_access_summary
  install_management_tools
  [[ "$landing_page_mode" == custom ]] && rm -f "$landing_page_file"
  render_step 'Установка завершена'
  local result_panel_path="" result_panel_user="" result_panel_password="" result_panel_version="" result_links_path=""
  if [[ "$install_panel" == true ]]; then
    result_panel_path=$(awk -F= '/^PANEL_PATH=/{print $2}' /etc/subscription-server/panel.env)
    result_panel_user=$(awk -F= '/^PANEL_USER=/{print $2}' /etc/subscription-server/panel.env)
    result_panel_password=$(awk -F= '/^PANEL_PASSWORD=/{print $2}' /etc/subscription-server/panel.env)
    result_panel_version=$(awk -F= '/^PANEL_VERSION=/{print $2}' /etc/subscription-server/panel.env)
    result_links_path=$(awk -F= '/^LINKS_PATH=/{print $2}' /etc/subscription-server/panel.env)
    access_block '3x-ui: панель, заглушка и подписки' \
      "Сайт и заглушка: https://$site_domain/" \
      "Панель 3x-ui: https://$panel_domain/$result_panel_path/" \
      "Подписки клиентов: https://$links_domain/$result_links_path/<Sub-ID>" \
      "Логин: $result_panel_user" \
      "Пароль: $result_panel_password" \
      "Страница-заглушка: /var/www/3x-ui-packplus/index.html" \
      "Версия 3x-ui: $result_panel_version"
  fi
  [[ "$install_panel" == true && "$install_manager" == true ]] && line
  if [[ "$install_manager" == true ]]; then
    access_block 'SubManager: панель и заглушка' \
      "Сайт и заглушка: https://$manager_domain/" \
      "Панель SubManager: https://$manager_domain/$admin_path/" \
      "Логин: $admin_username" \
      "Пароль: $admin_password" \
      "Страница-заглушка: /var/www/3x-ui-packplus/index.html" \
      'Публичные ссылки: доступны после создания первой подписки'
  fi
  if [[ "$install_fileup" == true ]]; then
    access_block 'FileUpShare: панель управления' \
      "Панель FileUpShare: https://$fileup_panel_domain/" \
      'Логин и пароль: задаются при первом входе'
  fi
  printf '\n%sВнимание! Скопируйте и сохраните эти данные перед выходом.%s\n' "$c_warn" "$c_reset"
  printf 'Повторный показ данных — выполните на сервере: %ssudo packplus%s\n' "$c_bold" "$c_reset"
  printf 'Журнал установки: %s\n' "$log_file"
  [[ "$interactive" == true ]] && read -e -r -p 'Нажмите ENTER для возврата в терминал и выхода из установщика: ' _
}

main
