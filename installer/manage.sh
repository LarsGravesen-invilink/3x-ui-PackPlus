#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

config_dir=/etc/subscription-server
access_file=$config_dir/access.env
routing_file=$config_dir/routing.env
project_file=$config_dir/project.env
log_file=/var/log/packplus-update.log
landing_root=/var/www/3x-ui-packplus

reset='' title='' label='' ok='' warn='' error='' muted='' interactive=false
fileup_path_migration=false
fileup_app_backup=''
ui_init() {
  if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR:-} ]]; then
    interactive=true
    reset=$'\033[0m'; title=$'\033[1;38;5;51m'; label=$'\033[1;38;5;51m'; ok=$'\033[1;38;5;46m'; warn=$'\033[1;38;5;226m'; error=$'\033[1;38;5;203m'; muted=$'\033[38;5;159m'
  fi
}
line() { printf '%s' "$muted"; printf '─%.0s' {1..64}; printf '%s\n' "$reset"; }
header() { [[ "$interactive" == true ]] && printf '\033[2J\033[H'; printf '%s' "$title"; printf '═%.0s' {1..64}; printf '%s\n%s3x-ui PackPlus%s\n' "$reset" "$title" "$reset"; printf '%s' "$title"; printf '═%.0s' {1..64}; printf '%s\n' "$reset"; }
fail() { printf '%sОШИБКА%s %s\n' "$error" "$reset" "$*" >&2; exit 1; }
update_step() {
  local label_text=$1 pid last_log_line ticks=0
  shift
  printf '  %s•%s %s' "$label" "$reset" "$label_text"
  "$@" >>"$log_file" 2>&1 &
  pid=$!
  while kill -0 "$pid" >/dev/null 2>&1; do
    sleep 1
    ticks=$((ticks + 1))
    if ((ticks % 5 == 0)) && kill -0 "$pid" >/dev/null 2>&1; then
      printf '.'
    fi
  done
  if wait "$pid"; then
    printf ' %sготово%s\n' "$ok" "$reset"
    return
  fi
  printf ' %sошибка%s\n' "$error" "$reset"
  last_log_line=$(tail -n 1 "$log_file" 2>/dev/null || true)
  [[ -n "$last_log_line" ]] && fail "$label_text: $last_log_line. Журнал: $log_file"
  fail "$label_text. Журнал: $log_file"
}
need_root() { [[ ${EUID:-$(id -u)} -eq 0 ]] || fail 'Запустите команду через sudo.'; }
load_state() {
  [[ -r "$access_file" ]] || fail 'Установка 3x-ui PackPlus не найдена.'
  # Files are created by this installer with mode 600 and are root-owned.
  source "$access_file"
  if [[ -r "$routing_file" ]]; then
    source "$routing_file"
  fi
  if [[ -r "$project_file" ]]; then
    source "$project_file"
  fi
}
read_key() {
  local key rest
  IFS= read -rsn1 key
  if [[ "$key" == $'\e' ]]; then
    IFS= read -rsn2 -t 0.2 rest || true
    case "$rest" in '[A') printf up ;; '[B') printf down ;; *) printf other ;; esac
  elif [[ -z "$key" ]]; then
    printf enter
  elif [[ "$key" == q || "$key" == Q ]]; then
    printf exit
  else
    printf other
  fi
}
certificate_remove() {
  local domain=$1
  [[ -n "$domain" ]] || return 0
  if command -v certbot >/dev/null 2>&1; then
    certbot delete --non-interactive --cert-name "$domain" >>"$log_file" 2>&1 || true
  fi
  rm -rf -- "/etc/letsencrypt/live/$domain" "/etc/letsencrypt/archive/$domain"
  rm -f -- "/etc/letsencrypt/renewal/$domain.conf"
}
remove_nginx_site() {
  local domain=$1
  [[ -n "$domain" ]] || return 0
  rm -f -- "/etc/nginx/sites-enabled/$domain" "/etc/nginx/sites-available/$domain"
  certificate_remove "$domain"
}
port_from_site() {
  local domain=$1
  sed -nE 's/^[[:space:]]*listen 127\.0\.0\.1:([0-9]+) ssl proxy_protocol;.*/\1/p' "/etc/nginx/sites-available/$domain" 2>/dev/null | head -n1
}
load_routing_fallbacks() {
  : "${SITE_BACKEND_PORT:=$(port_from_site "${SITE_DOMAIN:-}")}"; : "${PANEL_BACKEND_PORT:=$(port_from_site "${PANEL_DOMAIN:-}")}"; : "${LINKS_BACKEND_PORT:=$(port_from_site "${LINKS_DOMAIN:-}")}"; : "${MANAGER_BACKEND_PORT:=$(port_from_site "${MANAGER_DOMAIN:-}")}"; : "${FILEUP_BACKEND_PORT:=$(port_from_site "${FILEUP_PANEL_DOMAIN:-}")}" 
  if [[ -z ${PANEL_PORT:-} && -n ${PANEL_DOMAIN:-} ]]; then PANEL_PORT=$(sed -nE 's/.*proxy_pass http:\/\/127\.0\.0\.1:([0-9]+);.*/\1/p' "/etc/nginx/sites-available/$PANEL_DOMAIN" | head -n1); fi
  if [[ -z ${LINKS_PORT:-} && -n ${LINKS_DOMAIN:-} ]]; then LINKS_PORT=$(sed -nE 's/.*proxy_pass http:\/\/127\.0\.0\.1:([0-9]+);.*/\1/p' "/etc/nginx/sites-available/$LINKS_DOMAIN" | head -n1); fi
  if [[ -z ${APP_PORT:-} && -n ${MANAGER_DOMAIN:-} ]]; then APP_PORT=$(sed -nE 's/.*proxy_pass http:\/\/127\.0\.0\.1:([0-9]+);.*/\1/p' "/etc/nginx/sites-available/$MANAGER_DOMAIN" | head -n1); fi
  if [[ -z ${FILEUP_PORT:-} && -n ${FILEUP_PANEL_DOMAIN:-} ]]; then FILEUP_PORT=$(sed -nE 's/.*proxy_pass http:\/\/127\.0\.0\.1:([0-9]+);.*/\1/p' "/etc/nginx/sites-available/$FILEUP_PANEL_DOMAIN" | head -n1); fi
}
rebuild_stream() {
  local enabled=false names=() domain
  [[ ${INSTALL_PANEL:-false} == true ]] && { enabled=true; names+=("$SITE_DOMAIN" "$PANEL_DOMAIN" "$LINKS_DOMAIN"); }
  [[ ${INSTALL_MANAGER:-false} == true ]] && { enabled=true; names+=("$MANAGER_DOMAIN"); }
  [[ ${INSTALL_FILEUP:-false} == true ]] && { enabled=true; names+=("$FILEUP_PANEL_DOMAIN" "$FILEUP_PUBLIC_DOMAIN"); }
  if [[ "$enabled" != true ]]; then
    rm -f /etc/nginx/stream-enabled/subscription-server.conf /etc/nginx/sites-enabled/00-subscription-server.conf /etc/nginx/sites-enabled/80-subscription-server.conf /etc/nginx/sites-available/00-subscription-server.conf /etc/nginx/sites-available/80-subscription-server.conf
    nginx -t && systemctl reload nginx || true
    return
  fi
  load_routing_fallbacks
  [[ -n ${SITE_BACKEND_PORT:-} || ${INSTALL_PANEL:-false} != true ]] || fail 'Не удалось определить маршруты 3x-ui для удаления.'
  [[ -n ${MANAGER_BACKEND_PORT:-} || ${INSTALL_MANAGER:-false} != true ]] || fail 'Не удалось определить маршруты SubManager для удаления.'
  [[ -n ${FILEUP_BACKEND_PORT:-} || ${INSTALL_FILEUP:-false} != true ]] || fail 'Не удалось определить маршруты FileUpShare для удаления.'
  install -d -m 755 /etc/nginx/stream-enabled /etc/nginx/sites-available /etc/nginx/sites-enabled
  cat >/etc/nginx/stream-enabled/subscription-server.conf <<EOF
map \$ssl_preread_server_name \$subscription_server_sni_backend {
EOF
  [[ ${INSTALL_PANEL:-false} == true ]] && printf '    "%s" site_tls_backend;\n    "%s" panel_tls_backend;\n    "%s" links_tls_backend;\n' "$SITE_DOMAIN" "$PANEL_DOMAIN" "$LINKS_DOMAIN" >>/etc/nginx/stream-enabled/subscription-server.conf
  [[ ${INSTALL_MANAGER:-false} == true ]] && printf '    "%s" manager_tls_backend;\n' "$MANAGER_DOMAIN" >>/etc/nginx/stream-enabled/subscription-server.conf
  [[ ${INSTALL_FILEUP:-false} == true ]] && printf '    "%s" fileup_panel_tls_backend;\n    "%s" fileup_public_tls_backend;\n' "$FILEUP_PANEL_DOMAIN" "$FILEUP_PUBLIC_DOMAIN" >>/etc/nginx/stream-enabled/subscription-server.conf
  cat >>/etc/nginx/stream-enabled/subscription-server.conf <<EOF
    default reject_unknown_sni;
}
EOF
  [[ ${INSTALL_PANEL:-false} == true ]] && printf 'upstream site_tls_backend { server 127.0.0.1:%s; }\nupstream panel_tls_backend { server 127.0.0.1:%s; }\nupstream links_tls_backend { server 127.0.0.1:%s; }\n' "$SITE_BACKEND_PORT" "$PANEL_BACKEND_PORT" "$LINKS_BACKEND_PORT" >>/etc/nginx/stream-enabled/subscription-server.conf
  [[ ${INSTALL_MANAGER:-false} == true ]] && printf 'upstream manager_tls_backend { server 127.0.0.1:%s; }\n' "$MANAGER_BACKEND_PORT" >>/etc/nginx/stream-enabled/subscription-server.conf
  [[ ${INSTALL_FILEUP:-false} == true ]] && printf 'upstream fileup_panel_tls_backend { server 127.0.0.1:%s; }\nupstream fileup_public_tls_backend { server 127.0.0.1:%s; }\n' "$FILEUP_BACKEND_PORT" "$FILEUP_BACKEND_PORT" >>/etc/nginx/stream-enabled/subscription-server.conf
  cat >>/etc/nginx/stream-enabled/subscription-server.conf <<'EOF'
upstream reject_unknown_sni { server unix:/run/subscription-server-reject.sock; }
server { listen 443; listen [::]:443; proxy_protocol on; ssl_preread on; proxy_pass $subscription_server_sni_backend; }
EOF
  cat >/etc/nginx/sites-available/00-subscription-server.conf <<'EOF'
map $http_upgrade $subscription_server_connection_upgrade { default upgrade; '' close; }
EOF
  printf 'server { listen 80; listen [::]:80; server_name %s; return 301 https://$host$request_uri; }\n' "${names[*]}" >/etc/nginx/sites-available/80-subscription-server.conf
  ln -sfn /etc/nginx/sites-available/00-subscription-server.conf /etc/nginx/sites-enabled/00-subscription-server.conf
  ln -sfn /etc/nginx/sites-available/80-subscription-server.conf /etc/nginx/sites-enabled/80-subscription-server.conf
  nginx -t
  systemctl reload nginx
}
purge_managed_packages() {
  local -a packages=()
  [[ -n ${PACKPLUS_PACKAGES:-} ]] && read -r -a packages <<<"$PACKPLUS_PACKAGES"
  if ((${#packages[@]})); then
    DEBIAN_FRONTEND=noninteractive apt-get purge -y "${packages[@]}" >>"$log_file" 2>&1 || true
  fi
  if [[ ${PACKPLUS_NODE_SOURCE:-false} == true ]]; then
    rm -f -- /etc/apt/sources.list.d/nodesource.list /etc/apt/keyrings/nodesource.gpg
  fi
}

write_access_state() {
  if [[ ${INSTALL_PANEL:-false} != true && ${INSTALL_MANAGER:-false} != true && ${INSTALL_FILEUP:-false} != true ]]; then
    purge_managed_packages
    rm -rf -- "$config_dir" /usr/local/lib/packplus /var/backups/packplus
    rm -f -- /var/log/packplus-update.log /usr/local/sbin/packplus /usr/local/sbin/packplus-update /usr/local/sbin/packplus-uninstall
    return
  fi
  {
    printf 'INSTALL_PANEL=%q\n' "${INSTALL_PANEL:-false}"
    printf 'INSTALL_MANAGER=%q\n' "${INSTALL_MANAGER:-false}"
    printf 'INSTALL_FILEUP=%q\n' "${INSTALL_FILEUP:-false}"
    printf 'SITE_DOMAIN=%q\n' "${SITE_DOMAIN:-}"
    printf 'PANEL_DOMAIN=%q\n' "${PANEL_DOMAIN:-}"
    printf 'LINKS_DOMAIN=%q\n' "${LINKS_DOMAIN:-}"
    printf 'LINKS_PATH=%q\n' "${LINKS_PATH:-}"
    printf 'PANEL_PATH=%q\n' "${PANEL_PATH:-}"
    printf 'PANEL_USER=%q\n' "${PANEL_USER:-}"
    printf 'PANEL_PASSWORD=%q\n' "${PANEL_PASSWORD:-}"
    printf 'MANAGER_DOMAIN=%q\n' "${MANAGER_DOMAIN:-}"
    printf 'FILEUP_PANEL_DOMAIN=%q\n' "${FILEUP_PANEL_DOMAIN:-}"
    printf 'FILEUP_PUBLIC_DOMAIN=%q\n' "${FILEUP_PUBLIC_DOMAIN:-}"
    printf 'FILEUP_PANEL_PATH=%q\n' "${FILEUP_PANEL_PATH:-}"
    printf 'ADMIN_PATH=%q\n' "${ADMIN_PATH:-}"
    printf 'ADMIN_USERNAME=%q\n' "${ADMIN_USERNAME:-}"
    printf 'ADMIN_PASSWORD=%q\n' "${ADMIN_PASSWORD:-}"
  } >"$access_file"
  chmod 600 "$access_file"
}
write_packplus_viewer() {
  cat >/usr/local/sbin/packplus <<'EOF'
#!/usr/bin/env bash
set -Eeuo pipefail

case "${1:-show}" in
  show|'') ;;
  update) exec /usr/local/lib/packplus/manage.sh update ;;
  uninstall|remove) exec /usr/local/lib/packplus/manage.sh uninstall ;;
  *) printf 'Использование: %s [show|update|uninstall]\n' "${0##*/}" >&2; exit 2 ;;
esac

access_file=/etc/subscription-server/access.env
[[ ${EUID:-$(id -u)} -eq 0 ]] || { printf 'Запустите команду через sudo: sudo packplus\n' >&2; exit 1; }
[[ -r "$access_file" ]] || { printf 'Данные доступа 3x-ui PackPlus не найдены.\n' >&2; exit 1; }
source "$access_file"

line() { printf '════════════════════════════════════════════════════════════════\n'; }
block() {
  local heading=$1
  shift
  printf '\n'; line; printf '%s\n' "$heading"; printf '────────────────────────────────────────────────────────────────\n'
  while (($#)); do printf '  %s\n' "$1"; shift; done
  line
}

printf '3x-ui PackPlus — данные доступа\n'; line
if [[ ${INSTALL_PANEL:-false} == true ]]; then
  block '3x-ui: панель, заглушка и подписки' \
    "Сайт и заглушка: https://$SITE_DOMAIN/" \
    "Панель 3x-ui: https://$PANEL_DOMAIN/$PANEL_PATH/" \
    "Подписки клиентов: https://$LINKS_DOMAIN/$LINKS_PATH/<Sub-ID>" \
    "Логин: $PANEL_USER" \
    "Пароль: $PANEL_PASSWORD" \
    'Страница-заглушка: /var/www/3x-ui-packplus/index.html'
fi
if [[ ${INSTALL_MANAGER:-false} == true ]]; then
  block 'SubManager: панель и заглушка' \
    "Сайт и заглушка: https://$MANAGER_DOMAIN/" \
    "Панель SubManager: https://$MANAGER_DOMAIN/$ADMIN_PATH/" \
    "Логин: $ADMIN_USERNAME" \
    "Пароль: $ADMIN_PASSWORD" \
    'Страница-заглушка: /var/www/3x-ui-packplus/index.html'
fi
if [[ ${INSTALL_FILEUP:-false} == true ]]; then
  fileup_url="https://$FILEUP_PANEL_DOMAIN/"
  [[ -n ${FILEUP_PANEL_PATH:-} ]] && fileup_url="https://$FILEUP_PANEL_DOMAIN/$FILEUP_PANEL_PATH/"
  block 'FileUpShare: панель управления' \
    "Панель FileUpShare: $fileup_url" \
    'Логин и пароль: задаются при первом входе'
fi
printf '\nВнимание! Скопируйте и сохраните эти данные перед выходом.\n'
EOF
  chmod 700 /usr/local/sbin/packplus
}
remove_panel() {
  systemctl disable --now x-ui.service >>"$log_file" 2>&1 || true
  remove_nginx_site "$SITE_DOMAIN"; remove_nginx_site "$PANEL_DOMAIN"; remove_nginx_site "$LINKS_DOMAIN"
  rm -rf -- /etc/x-ui /usr/local/x-ui /etc/3x-ui-plus.env
  rm -f -- /etc/systemd/system/x-ui.service /lib/systemd/system/x-ui.service
  rm -f -- "$config_dir/panel.env"
  INSTALL_PANEL=false; SITE_DOMAIN=''; PANEL_DOMAIN=''; LINKS_DOMAIN=''; LINKS_PATH=''; PANEL_PATH=''; PANEL_USER=''; PANEL_PASSWORD=''; SITE_BACKEND_PORT=''; PANEL_BACKEND_PORT=''; LINKS_BACKEND_PORT=''; PANEL_PORT=''; LINKS_PORT=''
}
remove_manager() {
  systemctl disable --now subscription-server.service >>"$log_file" 2>&1 || true
  remove_nginx_site "$MANAGER_DOMAIN"
  rm -f -- /etc/systemd/system/subscription-server.service
  rm -rf -- /opt/subscription-server /var/lib/subscription-server
  runuser -u postgres -- dropdb --if-exists subscription_server >>"$log_file" 2>&1 || true
  runuser -u postgres -- dropuser --if-exists subscription_server >>"$log_file" 2>&1 || true
  id -u subscription-server >/dev/null 2>&1 && userdel subscription-server >>"$log_file" 2>&1 || true
  swapoff /swapfile.packplus >>"$log_file" 2>&1 || true
  rm -f -- /swapfile.packplus
  sed -i '\|^/swapfile\.packplus[[:space:]]|d' /etc/fstab
  rm -f -- "$config_dir/server.env"
  INSTALL_MANAGER=false; MANAGER_DOMAIN=''; ADMIN_PATH=''; ADMIN_USERNAME=''; ADMIN_PASSWORD=''; MANAGER_BACKEND_PORT=''; APP_PORT=''
}
remove_fileup() {
  systemctl disable --now fileupshare.service >>"$log_file" 2>&1 || true
  remove_nginx_site "$FILEUP_PANEL_DOMAIN"; remove_nginx_site "$FILEUP_PUBLIC_DOMAIN"
  rm -f -- /etc/systemd/system/fileupshare.service
  rm -rf -- /opt/fileupshare /var/lib/fileupshare /etc/fileupshare
  INSTALL_FILEUP=false; FILEUP_PANEL_DOMAIN=''; FILEUP_PUBLIC_DOMAIN=''; FILEUP_PANEL_PATH=''; FILEUP_BACKEND_PORT=''; FILEUP_PORT=''
}
remove_selected() {
  local item
  touch "$log_file"; chmod 600 "$log_file"
  for item in "$@"; do
    case "$item" in panel) remove_panel ;; manager) remove_manager ;; fileup) remove_fileup ;; esac
  done
  systemctl daemon-reload
  [[ ${INSTALL_PANEL:-false} == true || ${INSTALL_MANAGER:-false} == true ]] || rm -rf -- /var/www/3x-ui-packplus
  rebuild_stream
  write_access_state
}
choose_uninstall() {
  local choices=() selected=0 key item
  [[ ${INSTALL_PANEL:-false} == true ]] && choices+=(panel)
  [[ ${INSTALL_MANAGER:-false} == true ]] && choices+=(manager)
  [[ ${INSTALL_FILEUP:-false} == true ]] && choices+=(fileup)
  ((${#choices[@]})) || fail 'Нет установленных компонентов PackPlus.'
  while :; do
    header; printf '%sУдаление компонентов%s\n' "$title" "$reset"; line; printf '%sВыберите компонент для полного удаления:%s\n\n' "$warn" "$reset"
    local index=0 marker cursor
    for item in "${choices[@]}"; do
      [[ $selected -eq $index ]] && cursor="${ok}❯${reset}" || cursor=' '
      case "$item" in panel) marker='3x-ui: панель, сайт и подписки' ;; manager) marker='SubManager: панель и база данных' ;; fileup) marker='FileUpShare: приложение и загруженные файлы' ;; esac
      printf '%s  %s%s%s\n' "$cursor" "$label" "$marker" "$reset"; index=$((index + 1))
    done
    [[ $selected -eq $index ]] && cursor="${ok}❯${reset}" || cursor=' '; printf '%s  %sУдалить всё%s\n' "$cursor" "$label" "$reset"; index=$((index + 1))
    [[ $selected -eq $index ]] && cursor="${ok}❯${reset}" || cursor=' '; printf '%s  %sОтмена%s\n' "$cursor" "$label" "$reset"
    printf '\n%s↑ ↓ — перемещение    Enter — выбрать    Q — выход%s\n' "$muted" "$reset"
    key=$(read_key)
    case "$key" in up) selected=$(((selected + index) % (index + 1))) ;; down) selected=$(((selected + 1) % (index + 1))) ;; exit) exit 0 ;; enter) break ;; esac
  done
  if [[ $selected -eq $(( ${#choices[@]} + 1 )) ]]; then
    UNINSTALL_SELECTION=''
    return 0
  fi
  if [[ $selected -eq ${#choices[@]} ]]; then
    UNINSTALL_SELECTION="${choices[*]}"
  else
    UNINSTALL_SELECTION="${choices[$selected]}"
  fi
}
confirm_remove() {
  local selected=0 key
  while :; do
    header; printf '%sПодтверждение удаления%s\n' "$title" "$reset"; line; printf '%sБудут безвозвратно удалены данные выбранных компонентов. Продолжить?%s\n\n' "$error" "$reset"
    [[ $selected -eq 0 ]] && printf '%s❯%s  %sОтмена%s\n' "$ok" "$reset" "$label" "$reset" || printf '   %sОтмена%s\n' "$label" "$reset"
    [[ $selected -eq 1 ]] && printf '%s❯%s  %sУдалить выбранное%s\n' "$ok" "$reset" "$label" "$reset" || printf '   %sУдалить выбранное%s\n' "$label" "$reset"
    key=$(read_key); case "$key" in up|down) selected=$((1-selected)) ;; exit) exit 0 ;; enter) [[ $selected -eq 1 ]] && return 0 || exit 0 ;; esac
  done
}
update_panel_subscription_route() {
  [[ -s /etc/x-ui/x-ui.db && -n ${LINKS_DOMAIN:-} && -n ${LINKS_PATH:-} && -n ${LINKS_PORT:-} ]] || return 1
  sqlite3 -bail /etc/x-ui/x-ui.db <<SQL
BEGIN IMMEDIATE;
DELETE FROM settings WHERE key IN ('subEnable','subListen','subPort','subPath','subDomain','subURI');
INSERT INTO settings(key,value) VALUES
('subEnable','true'),
('subListen','127.0.0.1'),
('subPort','$LINKS_PORT'),
('subPath','/$LINKS_PATH/'),
('subDomain','$LINKS_DOMAIN'),
('subURI','https://$LINKS_DOMAIN/$LINKS_PATH/');
COMMIT;
SQL
  [[ "$(sqlite3 /etc/x-ui/x-ui.db "SELECT COUNT(*) FROM settings WHERE key IN ('subEnable','subListen','subPort','subPath','subDomain','subURI');")" == 6 && "$(sqlite3 /etc/x-ui/x-ui.db "SELECT value FROM settings WHERE key='subEnable';")" == true && "$(sqlite3 /etc/x-ui/x-ui.db "SELECT value FROM settings WHERE key='subListen';")" == 127.0.0.1 && "$(sqlite3 /etc/x-ui/x-ui.db "SELECT value FROM settings WHERE key='subPort';")" == "$LINKS_PORT" && "$(sqlite3 /etc/x-ui/x-ui.db "SELECT value FROM settings WHERE key='subURI';")" == "https://$LINKS_DOMAIN/$LINKS_PATH/" ]]
}
update_panel() {
  [[ ${INSTALL_PANEL:-false} == true ]] || return
  [[ -x /usr/local/x-ui/x-ui && -s /etc/x-ui/x-ui.db ]] || { printf '3x-ui пропущен: служебные файлы не найдены.\n' >>"$log_file"; return; }
  install -d -m 700 /var/backups/packplus
  local backup
  backup="/var/backups/packplus/x-ui.db.$(date +%s)"
  cp -a /etc/x-ui/x-ui.db "$backup"
  if ! timeout 900 /usr/local/x-ui/x-ui update >>"$log_file" 2>&1; then
    cp -a "$backup" /etc/x-ui/x-ui.db
    systemctl restart x-ui.service || true
    fail 'Не удалось безопасно обновить 3x-ui: восстановлена прежняя база конфигурации.'
  fi
  if ! update_panel_subscription_route; then
    cp -a "$backup" /etc/x-ui/x-ui.db
    systemctl restart x-ui.service || true
    fail 'Не удалось восстановить маршрут подписок 3x-ui после обновления: восстановлена прежняя база конфигурации.'
  fi
  systemctl restart x-ui.service
}
prepare_submanager_stage() {
  local source=$1 stage=$2 drizzle_config
  install -d -m 750 -o root -g subscription-server "$stage"
  tar --exclude-vcs --exclude=node_modules --exclude=.next -C "$source/submanager" -cf - . | tar -C "$stage" -xf -
  cp /etc/subscription-server/server.env "$stage/.env"
  local admin_path; admin_path=$(sed -nE 's/^ADMIN_PATH=(.*)$/\1/p' /etc/subscription-server/server.env | head -n1)
  node -e 'const fs=require("fs"); const [file,path]=process.argv.slice(1); const marker="const nextConfig: NextConfig = {"; const source=fs.readFileSync(file,"utf8"); if (!source.includes(marker)) throw new Error("SubManager next.config.ts marker не найден"); const prefix=`const configuredPath = process.env.ADMIN_PATH?.trim() ?? "";\nconst adminPath = configuredPath ? \`/\${configuredPath.replace(/^\\/+|\\/+$/g, "")}\` : "";\n\n`; fs.writeFileSync(file, source.replace(marker, prefix + marker + "\n  basePath: adminPath,"));' "$stage/next.config.ts" "$admin_path"
  (cd "$stage"; NODE_OPTIONS='--dns-result-order=ipv4first --max-old-space-size=768' npm ci --include=dev --no-audit --no-fund; set -a; . ./.env; set +a; drizzle_config=$(mktemp /tmp/submanager-update.XXXXXX.json); jq -n --arg schema "$stage/src/db/schema.ts" --arg url "$DATABASE_URL" '{dialect:"postgresql",schema:$schema,dbCredentials:{url:$url}}' >"$drizzle_config"; ./node_modules/.bin/drizzle-kit push --config "$drizzle_config" --force; rm -f "$drizzle_config"; NODE_OPTIONS='--dns-result-order=ipv4first --max-old-space-size=768' npm run build)
  install -d -m 750 -o root -g subscription-server "$stage/.next/standalone/.next"
  cp -a "$stage/.next/static" "$stage/.next/standalone/.next/static"
  install -d -m 750 -o root -g subscription-server "$stage/.next/standalone/public"
  cp -a "$stage/public/." "$stage/.next/standalone/public/"
  chown -R root:subscription-server "$stage"; chmod -R u=rwX,g=rX,o= "$stage"; chmod o+x "$stage" "$stage/.next" "$stage/.next/standalone" "$stage/.next/standalone/.next"
  find "$stage/.next/standalone/.next/static" -type d -exec chmod 755 {} +
  find "$stage/.next/standalone/.next/static" -type f -exec chmod 644 {} +
}
update_manager() {
  [[ ${INSTALL_MANAGER:-false} == true ]] || return
  local source=$1 stage backup port path
  [[ -r /etc/subscription-server/server.env ]] || fail 'Файл конфигурации SubManager не найден.'
  stage=$(mktemp -d /opt/.subscription-server.update.XXXXXX); backup=/opt/.subscription-server.rollback
  trap 'rm -rf -- "$stage"' RETURN
  prepare_submanager_stage "$source" "$stage" >>"$log_file" 2>&1
  port=$(sed -nE 's/^PORT=(.*)$/\1/p' /etc/subscription-server/server.env | head -n1); path=$(sed -nE 's/^ADMIN_PATH=(.*)$/\1/p' /etc/subscription-server/server.env | head -n1)
  systemctl stop subscription-server.service; rm -rf -- "$backup"; mv /opt/subscription-server "$backup"; mv "$stage" /opt/subscription-server
  if ! systemctl start subscription-server.service || ! timeout 45 bash -c "until curl -fsS http://127.0.0.1:$port/$path/api/health >/dev/null 2>&1; do sleep 1; done"; then
    systemctl stop subscription-server.service || true; rm -rf -- /opt/subscription-server; mv "$backup" /opt/subscription-server; systemctl start subscription-server.service || true; fail 'Обновление SubManager отменено: восстановлена предыдущая версия.'
  fi
  rm -rf -- "$backup"; trap - RETURN
}
configure_manager_backup_import() {
  [[ ${INSTALL_MANAGER:-false} == true ]] || return
  local target tmp
  target="/etc/nginx/sites-available/$MANAGER_DOMAIN"
  [[ -f "$target" && -n ${ADMIN_PATH:-} && -n ${APP_PORT:-} ]] || fail 'Не удалось определить Nginx-маршрут SubManager для настройки импорта.'

  if ! grep -Fqx '    client_max_body_size 0;' "$target"; then
    tmp=$(mktemp "${target}.new.XXXXXX")
    awk '
      /^[[:space:]]*client_max_body_size [^;]+;$/ { next }
      { print }
      /^[[:space:]]*index index\.html;$/ { print "    client_max_body_size 0;" }
    ' "$target" >"$tmp"
    mv "$tmp" "$target"
  fi

  local add_import=1 add_subscription_routes=1
  grep -Fqx '    location = /api/backup/import {' "$target" && add_import=0
  grep -Fqx '    location ^~ /api/subscriptions/ {' "$target" && add_subscription_routes=0
  if (( ! add_import && ! add_subscription_routes )); then
    return 0
  fi

  tmp=$(mktemp "${target}.new.XXXXXX")
  if ! awk -v admin_path="$ADMIN_PATH" -v app_port="$APP_PORT" -v add_import="$add_import" -v add_subscription_routes="$add_subscription_routes" '
    /^[[:space:]]*location \^~ \/api\/ \{/ && !inserted {
      if (add_import) {
        print "    location = /api/backup/import {"
        print "        rewrite ^ /" admin_path "$uri break;"
        print "        proxy_pass http://127.0.0.1:" app_port ";"
        print "        proxy_http_version 1.1;"
        print "        proxy_set_header Host $host;"
        print "        proxy_set_header X-Real-IP $remote_addr;"
        print "        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;"
        print "        proxy_set_header X-Forwarded-Proto https;"
        print "        proxy_read_timeout 3600s;"
        print "        proxy_send_timeout 3600s;"
        print "        proxy_request_buffering off;"
        print "        proxy_buffering off;"
        print "    }"
      }
      if (add_subscription_routes) {
        print "    location ^~ /api/subscriptions/ {"
        print "        rewrite ^ /" admin_path "$uri break;"
        print "        proxy_pass http://127.0.0.1:" app_port ";"
        print "        proxy_http_version 1.1;"
        print "        proxy_set_header Host $host;"
        print "        proxy_set_header X-Real-IP $remote_addr;"
        print "        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;"
        print "        proxy_set_header X-Forwarded-Proto https;"
        print "        proxy_read_timeout 900s;"
        print "        proxy_send_timeout 900s;"
        print "        proxy_buffering off;"
        print "    }"
      }
      inserted = 1
    }
    { print }
    END { exit !inserted }
  ' "$target" >"$tmp"; then
    rm -f -- "$tmp"
    fail 'Не удалось добавить маршруты восстановления и обновления источников SubManager в Nginx.'
  fi
  mv "$tmp" "$target"
}
update_fileup() {
  [[ ${INSTALL_FILEUP:-false} == true ]] || return
  local stage backup port panel_path
  port=${FILEUP_PORT:-}; [[ -n "$port" ]] || fail 'Не удалось определить внутренний порт FileUpShare.'
  panel_path=""
  [[ -n ${FILEUP_PANEL_PATH:-} ]] && panel_path="/$FILEUP_PANEL_PATH"
  stage=$(mktemp -d /opt/.fileupshare.update.XXXXXX); backup=/opt/.fileupshare.rollback
  trap 'rm -rf -- "$stage"' RETURN
  git clone --depth 1 https://github.com/LarsGravesen-invilink/File-Up-Share.git "$stage/app" >>"$log_file" 2>&1
  (cd "$stage/app"; npm install --no-audit --no-fund; printf 'VITE_PUBLIC_BASE_URL=https://%s\nVITE_PANEL_DOMAIN=%s\nVITE_PANEL_PATH=%s\n' "$FILEUP_PUBLIC_DOMAIN" "$FILEUP_PANEL_DOMAIN" "$panel_path" >.env.production; node -e 'const fs=require("fs"); const files=["src/components/pages/CreateSharePage.tsx","src/components/pages/CreateUploadPage.tsx","src/components/pages/MySharesPage.tsx","src/components/pages/MyUploadsPage.tsx"]; for (const file of files) { const source=fs.readFileSync(file,"utf8"); const next=source.replaceAll("window.location.origin +", "(import.meta.env.VITE_PUBLIC_BASE_URL || window.location.origin) +"); if (next===source) throw new Error(`Public URL marker was not found in ${file}`); fs.writeFileSync(file,next); } const apiFile="src/api.ts"; const apiSource=fs.readFileSync(apiFile,"utf8"); const apiNext=apiSource.replace("const API_BASE = '\''/api'\'';", "const isPanelHost = window.location.hostname === import.meta.env.VITE_PANEL_DOMAIN;\nconst API_BASE = isPanelHost ? import.meta.env.VITE_PANEL_PATH + '\''/api'\'' : '\''/api'\'';"); if (apiNext===apiSource) throw new Error("FileUpShare API base marker was not found"); fs.writeFileSync(apiFile,apiNext); const file="server/index.cjs"; const source=fs.readFileSync(file,"utf8"); const next=source.replace("app.listen(PORT, '\''0.0.0.0'\'', function()", "app.listen(PORT, '\''127.0.0.1'\'', function()"); if (next===source) throw new Error("FileUpShare listener marker was not found"); fs.writeFileSync(file,next);'; npm run build) >>"$log_file" 2>&1
  systemctl stop fileupshare.service; rm -rf -- "$backup"; mv /opt/fileupshare "$backup"; mv "$stage/app" /opt/fileupshare
  if ! systemctl start fileupshare.service || ! timeout 45 bash -c "until curl -fsS http://127.0.0.1:$port/api/state >/dev/null 2>&1; do sleep 1; done"; then
    systemctl stop fileupshare.service || true; rm -rf -- /opt/fileupshare; mv "$backup" /opt/fileupshare; systemctl start fileupshare.service || true; fail 'Обновление FileUpShare отменено: восстановлена предыдущая версия.'
  fi
  if [[ "$fileup_path_migration" == true ]]; then
    fileup_app_backup=$backup
  else
    rm -rf -- "$backup"
  fi
  trap - RETURN
}
random_path() {
  openssl rand -hex 12
}
prepare_fileup_path_migration() {
  [[ ${INSTALL_FILEUP:-false} == true ]] || return
  if [[ -n ${FILEUP_PANEL_PATH:-} ]]; then
    [[ "$FILEUP_PANEL_PATH" =~ ^[A-Za-z0-9_-]{8,64}$ ]] || fail 'Сохранённый секретный путь FileUpShare имеет некорректный формат.'
    return
  fi
  command -v openssl >/dev/null 2>&1 || fail 'Для безопасной миграции FileUpShare требуется openssl.'
  FILEUP_PANEL_PATH=$(random_path)
  [[ "$FILEUP_PANEL_PATH" =~ ^[A-Za-z0-9_-]{8,64}$ ]] || fail 'Не удалось сгенерировать секретный путь FileUpShare.'
  fileup_path_migration=true
  printf '[%s] generated FileUpShare secret path\n' "$(date -Is)" >>"$log_file"
}
ensure_fileup_landing() {
  [[ -s "$landing_root/index.html" ]] && return
  install -d -m 755 "$landing_root"
  cat >"$landing_root/index.html" <<'EOF'
<!doctype html>
<html lang="ru">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Сайт в разработке</title><style>:root{color-scheme:dark;font-family:Inter,system-ui,sans-serif;background:#080b12;color:#eff5ff}*{box-sizing:border-box}body{min-height:100vh;margin:0;display:grid;place-items:center;padding:2rem;background:radial-gradient(circle at 15% 15%,#164668,transparent 34rem),radial-gradient(circle at 85% 85%,#30256e,transparent 34rem),#080b12}.card{width:min(100%,46rem);padding:clamp(2rem,7vw,5rem);border:1px solid #31516d;background:#0d1522cc;box-shadow:0 2rem 6rem #0008}.mark{width:.7rem;height:.7rem;border-radius:50%;background:#8df2bc;box-shadow:0 0 1rem #8df2bc;margin-bottom:2rem}p{color:#b7c4d9;line-height:1.7}h1{font-size:clamp(2.5rem,8vw,5rem);line-height:.95;margin:0 0 1.5rem;letter-spacing:-.06em}</style></head>
<body><main class="card"><div class="mark"></div><h1>Сайт<br>в разработке.</h1><p>Мы готовим новый цифровой опыт. Скоро здесь появится всё самое важное.</p></main></body>
</html>
EOF
  chmod 644 "$landing_root/index.html"
}
write_fileup_panel_site() {
  local target=$1
  cat >"$target" <<EOF
server {
    listen 127.0.0.1:$FILEUP_BACKEND_PORT ssl proxy_protocol;
    server_name $FILEUP_PANEL_DOMAIN;
    real_ip_header proxy_protocol;
    set_real_ip_from 127.0.0.1;
    ssl_certificate /etc/letsencrypt/live/$FILEUP_PANEL_DOMAIN/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$FILEUP_PANEL_DOMAIN/privkey.pem;
    root $landing_root;
    index index.html;
    client_max_body_size 0;
    absolute_redirect off;
    location = / { try_files /index.html =404; }
    location = /$FILEUP_PANEL_PATH { return 308 /$FILEUP_PANEL_PATH/; }
    location ^~ /$FILEUP_PANEL_PATH/ {
        proxy_pass http://127.0.0.1:$FILEUP_PORT/;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$subscription_server_connection_upgrade;
        proxy_read_timeout 86400s;
        proxy_send_timeout 86400s;
        proxy_request_buffering off;
    }
    location / { return 404; }
}
EOF
}
rollback_fileup_application() {
  [[ -n "$fileup_app_backup" && -d "$fileup_app_backup" ]] || return
  systemctl stop fileupshare.service || true
  rm -rf -- /opt/fileupshare
  mv "$fileup_app_backup" /opt/fileupshare
  systemctl start fileupshare.service || true
  fileup_app_backup=''
}
activate_fileup_path_migration() {
  [[ ${INSTALL_FILEUP:-false} == true ]] || return
  load_routing_fallbacks
  [[ -n ${FILEUP_BACKEND_PORT:-} && -n ${FILEUP_PORT:-} && "$FILEUP_PANEL_DOMAIN" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]] || fail 'Не удалось определить существующий маршрут FileUpShare.'
  local target backup candidate
  target="/etc/nginx/sites-available/$FILEUP_PANEL_DOMAIN"
  [[ -f "$target" ]] || fail 'Конфигурация Nginx панели FileUpShare не найдена.'
  backup=$(mktemp "${target}.rollback.XXXXXX")
  candidate=$(mktemp "${target}.new.XXXXXX")
  cp -a "$target" "$backup"
  ensure_fileup_landing
  write_fileup_panel_site "$candidate"
  mv "$candidate" "$target"
  if ! nginx -t >>"$log_file" 2>&1 || ! systemctl reload nginx; then
    mv "$backup" "$target"
    nginx -t >>"$log_file" 2>&1 && systemctl reload nginx || true
    rollback_fileup_application
    fail 'Миграция скрытого пути FileUpShare отменена: восстановлены прежние приложение и Nginx-конфигурация.'
  fi
  rm -f -- "$backup"
  rm -rf -- "$fileup_app_backup"
  fileup_app_backup=''
  printf '[%s] migrated FileUpShare panel to its secret path\n' "$(date -Is)" >>"$log_file"
}
validate_update_state() {
  local flag enabled=0
  for flag in INSTALL_PANEL INSTALL_MANAGER INSTALL_FILEUP; do
    case "${!flag:-false}" in
      true) enabled=$((enabled + 1)) ;;
      false) ;;
      *) fail "Некорректное состояние компонента $flag." ;;
    esac
  done
  ((enabled > 0)) || fail 'В сохранённой конфигурации нет установленных компонентов.'

  if [[ ${INSTALL_PANEL:-false} == true ]]; then
    [[ -x /usr/local/x-ui/x-ui && -s /etc/x-ui/x-ui.db && -r "$config_dir/panel.env" ]] || fail '3x-ui отмечен как установленный, но его служебные файлы не найдены. Обновление остановлено без изменений.'
    systemctl cat x-ui.service >/dev/null 2>&1 || fail '3x-ui отмечен как установленный, но служба x-ui не найдена. Обновление остановлено без изменений.'
  fi
  if [[ ${INSTALL_MANAGER:-false} == true ]]; then
    [[ -d /opt/subscription-server && -r "$config_dir/server.env" ]] || fail 'SubManager отмечен как установленный, но его служебные файлы не найдены. Обновление остановлено без изменений.'
    systemctl cat subscription-server.service >/dev/null 2>&1 || fail 'SubManager отмечен как установленный, но его служба не найдена. Обновление остановлено без изменений.'
  fi
  if [[ ${INSTALL_FILEUP:-false} == true ]]; then
    [[ -d /opt/fileupshare && -n ${FILEUP_PORT:-} && -n ${FILEUP_PANEL_DOMAIN:-} && -n ${FILEUP_PUBLIC_DOMAIN:-} ]] || fail 'FileUpShare отмечен как установленный, но его служебные файлы не найдены. Обновление остановлено без изменений.'
    systemctl cat fileupshare.service >/dev/null 2>&1 || fail 'FileUpShare отмечен как установленный, но его служба не найдена. Обновление остановлено без изменений.'
  fi
}
update_scope() {
  printf 'Будут обновлены только установленные компоненты:\n'
  [[ ${INSTALL_PANEL:-false} == true ]] && printf '  • 3x-ui\n'
  [[ ${INSTALL_MANAGER:-false} == true ]] && printf '  • SubManager\n'
  [[ ${INSTALL_FILEUP:-false} == true ]] && printf '  • FileUpShare\n'
  printf '\n'
}
update_all() {
  load_state
  validate_update_state
  [[ -r "$project_file" ]] || fail 'Не найден источник проекта для обновления. Переустановите PackPlus из публичного репозитория.'; source "$project_file"
  [[ ${PROJECT_REPO:-} =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ && ${PROJECT_REF:-} =~ ^[A-Za-z0-9._/-]{1,128}$ ]] || fail 'Некорректные данные источника обновления.'
  touch "$log_file"; chmod 600 "$log_file"; printf '\n[%s] update started\n' "$(date -Is)" >>"$log_file"
  header
  printf '%sОбновление PackPlus%s\n' "$title" "$reset"
  line
  update_scope
  printf 'Подробный журнал: %s\n\n' "$log_file"
  local source; source=$(mktemp -d /tmp/packplus-update.XXXXXX); trap 'rm -rf -- "$source"' RETURN
  update_step 'Загрузка выбранной версии из GitHub' git clone --depth 1 --branch "$PROJECT_REF" "https://github.com/$PROJECT_REPO.git" "$source/project"
  [[ -d "$source/project/submanager" && -f "$source/project/installer/manage.sh" ]] || fail 'Загружен неполный исходный код обновления.'
  if ! cmp -s "$source/project/installer/manage.sh" /usr/local/lib/packplus/manage.sh; then
    printf '  %s•%s Обновление updater %sперезапуск%s\n' "$label" "$reset" "$ok" "$reset"
    install -m 700 "$source/project/installer/manage.sh" /usr/local/lib/packplus/manage.sh
    trap - RETURN
    rm -rf -- "$source"
    exec /usr/local/lib/packplus/manage.sh update
  fi
  if [[ ${INSTALL_PANEL:-false} == true ]]; then
    update_step 'Проверка и обновление 3x-ui' update_panel
  fi
  if [[ ${INSTALL_MANAGER:-false} == true ]]; then
    update_step 'Сборка и переключение SubManager' update_manager "$source/project"
    update_step 'Настройка импорта резервных копий' configure_manager_backup_import
  fi
  if [[ ${INSTALL_FILEUP:-false} == true ]]; then
    printf '  %s•%s Подготовка маршрута FileUpShare' "$label" "$reset"
    prepare_fileup_path_migration
    if [[ "$fileup_path_migration" == true ]]; then
      fileup_app_backup=/opt/.fileupshare.rollback
    fi
    printf ' %sготово%s\n' "$ok" "$reset"
    update_step 'Сборка и переключение FileUpShare' update_fileup
    printf '  %s•%s Применение маршрута FileUpShare' "$label" "$reset"
    activate_fileup_path_migration
    printf ' %sготово%s\n' "$ok" "$reset"
  fi
  printf '  %s•%s Проверка и перезагрузка Nginx' "$label" "$reset"
  if ! nginx -t >>"$log_file" 2>&1; then
    rollback_fileup_application
    fail 'Проверка Nginx после обновления завершилась ошибкой.'
  fi
  systemctl reload nginx
  printf ' %sготово%s\n' "$ok" "$reset"
  printf '  %s•%s Сохранение конфигурации и updater' "$label" "$reset"
  write_access_state
  write_packplus_viewer
  install -d -m 700 /usr/local/lib/packplus
  install -m 700 "$source/project/installer/manage.sh" /usr/local/lib/packplus/manage.sh
  printf ' %sготово%s\n' "$ok" "$reset"
  printf '[%s] update completed\n' "$(date -Is)" >>"$log_file"
  printf '\n%sОбновление завершено.%s Данные доступа: sudo packplus\n' "$ok" "$reset"
  trap - RETURN; rm -rf -- "$source"
}
main() {
  need_root; ui_init
  case "${1:-}" in
    uninstall|remove)
      load_state
      UNINSTALL_SELECTION=''
      choose_uninstall
      [[ -n "$UNINSTALL_SELECTION" ]] || exit 0
      confirm_remove
      read -r -a selected_items <<<"$UNINSTALL_SELECTION"
      remove_selected "${selected_items[@]}"
      header
      printf '%sУдаление завершено%s\n' "$ok" "$reset"
      ;;
    update) update_all ;;
    *) printf 'Использование: %s {update|uninstall}\n' "${0##*/}" >&2; exit 2 ;;
  esac
}
main "$@"
