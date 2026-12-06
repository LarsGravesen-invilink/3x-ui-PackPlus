#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

site_domain=""
panel_domain=""
links_domain=""
manager_domain=""
fileup_panel_domain=""
fileup_public_domain=""
fileup_panel_path=""
fileup_port=""
admin_path=""
app_port=""
panel_version=""
panel_port=""
links_port=""
panel_backend_port=""
site_backend_port=""
links_backend_port=""
manager_backend_port=""
fileup_backend_port=""
panel_path=""
links_path=""
links_json_path=""
links_clash_path=""
panel_user=""
panel_password=""
landing_page_mode=default
landing_page_file=""
site_root=/var/www/3x-ui-packplus
manager_root=/var/www/3x-ui-packplus

fail() { printf '%s\n' "$*" >&2; exit 1; }

while (($#)); do
  case "$1" in
    --site-domain) site_domain=${2:-}; shift 2 ;;
    --panel-domain) panel_domain=${2:-}; shift 2 ;;
    --links-domain) links_domain=${2:-}; shift 2 ;;
    --manager-domain) manager_domain=${2:-}; shift 2 ;;
    --fileup-panel-domain) fileup_panel_domain=${2:-}; shift 2 ;;
    --fileup-public-domain) fileup_public_domain=${2:-}; shift 2 ;;
    --fileup-panel-path) fileup_panel_path=${2:-}; shift 2 ;;
    --fileup-port) fileup_port=${2:-}; shift 2 ;;
    --admin-path) admin_path=${2:-}; shift 2 ;;
    --app-port) app_port=${2:-}; shift 2 ;;
    --panel-version) panel_version=${2:-}; shift 2 ;;
    --landing-page-mode) landing_page_mode=${2:-}; shift 2 ;;
    --landing-page-file) landing_page_file=${2:-}; shift 2 ;;
    *) fail "Неизвестный параметр: $1" ;;
  esac
done

if [[ -n "$site_domain" || -n "$panel_domain" || -n "$links_domain" ]]; then
  [[ -n "$site_domain" && -n "$panel_domain" && -n "$links_domain" ]] || fail "При включённом 3x-ui требуются домены сайта, панели и подписок."
  [[ "$site_domain" != "$panel_domain" && "$site_domain" != "$links_domain" && "$panel_domain" != "$links_domain" ]] || fail "Домены 3x-ui должны отличаться друг от друга."
fi
if [[ -n "$manager_domain" || -n "$admin_path" || -n "$app_port" ]]; then
  [[ -n "$manager_domain" && "$admin_path" =~ ^[A-Za-z0-9_-]{8,64}$ && -n "$app_port" ]] || fail "При включённом SubManager требуются все параметры доступа."
  [[ "$manager_domain" != "$site_domain" && "$manager_domain" != "$panel_domain" && "$manager_domain" != "$links_domain" ]] || fail "Домен SubManager должен отличаться от доменов 3x-ui."
fi
if [[ -n "$fileup_panel_domain" || -n "$fileup_public_domain" || -n "$fileup_panel_path" || -n "$fileup_port" ]]; then
  [[ -n "$fileup_panel_domain" && -n "$fileup_public_domain" && "$fileup_panel_path" =~ ^[A-Za-z0-9_-]{8,64}$ && -n "$fileup_port" && "$fileup_panel_domain" != "$fileup_public_domain" ]] || fail "Для FileUpShare требуются разные домены, секретный путь панели и внутренний порт."
fi
[[ -n "$site_domain" || -n "$manager_domain" || -n "$fileup_panel_domain" ]] || fail "Выберите хотя бы один компонент."
[[ "$landing_page_mode" == default || "$landing_page_mode" == custom ]] || fail "Некорректный режим страницы-заглушки."
[[ "$landing_page_mode" == default || ( -n "$landing_page_file" && -s "$landing_page_file" ) ]] || fail "Для пользовательской страницы требуется непустой файл."

has_panel() { [[ -n "$site_domain" ]]; }
has_links() { [[ -n "$links_domain" ]]; }
has_manager() { [[ -n "$manager_domain" ]]; }
has_fileup() { [[ -n "$fileup_panel_domain" ]]; }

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

require_certificate() {
  local domain=$1 certificate_dir
  certificate_dir="/etc/letsencrypt/live/$domain"
  [[ -s "$certificate_dir/fullchain.pem" && -s "$certificate_dir/privkey.pem" ]] && return
  if [[ ${SANDBOX_TLS:-false} == true ]]; then
    install -d -m 700 "$certificate_dir"
    openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 7 -subj "/CN=$domain" -addext "subjectAltName=DNS:$domain" -keyout "$certificate_dir/privkey.pem" -out "$certificate_dir/fullchain.pem" >/dev/null 2>&1
    chmod 600 "$certificate_dir/privkey.pem"
    chmod 644 "$certificate_dir/fullchain.pem"
    return
  fi
  systemctl stop nginx 2>/dev/null || true
  certbot certonly --standalone --non-interactive --agree-tos --register-unsafely-without-email --cert-name "$domain" -d "$domain"
}

install_panel() {
  if [[ -z "$panel_version" ]]; then
    panel_version=$(curl -fsSL --retry 3 https://api.github.com/repos/MHSanaei/3x-ui/releases/latest | jq -r '.tag_name')
  fi
  [[ "$panel_version" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+([.-][A-Za-z0-9.-]+)?$ ]] || fail "Некорректный тег версии 3x-ui."
  [[ "$panel_version" == v* ]] || panel_version="v$panel_version"
  local installer
  installer=$(mktemp /tmp/3x-ui-installer.XXXXXX)
  if ! curl -fsSL --retry 3 "https://raw.githubusercontent.com/MHSanaei/3x-ui/$panel_version/install.sh" -o "$installer"; then
    rm -f -- "$installer"
    fail 'Не удалось загрузить официальный установщик 3x-ui.'
  fi
  if ! XUI_NONINTERACTIVE=1 XUI_SSL_MODE=none XUI_DB_TYPE=sqlite XUI_PANEL_PORT="$panel_port" XUI_USERNAME="$panel_user" XUI_PASSWORD="$panel_password" XUI_WEB_BASE_PATH="$panel_path" bash "$installer" "$panel_version"; then
    rm -f -- "$installer"
    fail 'Официальный установщик 3x-ui завершился с ошибкой.'
  fi
  rm -f -- "$installer"
  [[ -x /usr/local/x-ui/x-ui && -s /etc/x-ui/x-ui.db ]] || fail "3x-UI installation did not create the expected files."
}

stop_xui() {
  systemctl stop x-ui.service || true
  if systemctl is-active --quiet x-ui.service; then
    fail 'Не удалось остановить x-ui перед изменением его настроек.'
  fi
}

start_xui() {
  systemctl enable x-ui.service || true
  systemctl restart x-ui.service || true
  systemctl is-enabled --quiet x-ui.service || fail 'x-ui не включён для автоматического запуска.'
  systemctl is-active --quiet x-ui.service || fail 'x-ui не запустился после изменения настроек.'
}

configure_panel() {
  # 3x-ui can return a nonzero status after applying every requested setting.
  # The configured listener and public route are verified before installation succeeds.
  if ! /usr/local/x-ui/x-ui setting -username "$panel_user" -password "$panel_password" -port "$panel_port" -webBasePath "$panel_path" -listenIP 127.0.0.1; then
    :
  fi
  stop_xui
  sqlite3 -bail /etc/x-ui/x-ui.db <<SQL
BEGIN IMMEDIATE;
UPDATE settings SET value='' WHERE key IN ('webCertFile','webKeyFile');
INSERT OR REPLACE INTO settings(key,value) VALUES ('webDomain','$panel_domain');
COMMIT;
SQL
  start_xui
}

configure_links_service() {
  [[ -f /etc/x-ui/x-ui.db ]] || fail 'База данных 3x-ui не найдена.'
  stop_xui
  sqlite3 -bail /etc/x-ui/x-ui.db <<SQL
BEGIN IMMEDIATE;
DELETE FROM settings WHERE key IN (
  'subEnable',
  'subListen',
  'subPort',
  'subPath',
  'subDomain',
  'subCertFile',
  'subKeyFile',
  'subURI',
  'subJsonPath',
  'subJsonURI',
  'subClashPath',
  'subClashURI'
);
INSERT INTO settings(key,value) VALUES
('subEnable','true'),
('subListen','127.0.0.1'),
('subPort','$links_port'),
('subPath','/$links_path/'),
('subDomain','$links_domain'),
('subCertFile',''),
('subKeyFile',''),
('subURI','https://$links_domain/$links_path/'),
('subJsonPath','/$links_json_path/'),
('subJsonURI','https://$links_domain/$links_json_path/'),
('subClashPath','/$links_clash_path/'),
('subClashURI','https://$links_domain/$links_clash_path/');
COMMIT;
SQL
  [[ "$(sqlite3 /etc/x-ui/x-ui.db "SELECT COUNT(*) FROM settings WHERE key IN ('subEnable','subListen','subPort','subPath','subDomain','subCertFile','subKeyFile','subURI','subJsonPath','subJsonURI','subClashPath','subClashURI');")" == 12 && "$(sqlite3 /etc/x-ui/x-ui.db "SELECT value FROM settings WHERE key='subEnable';")" == true && "$(sqlite3 /etc/x-ui/x-ui.db "SELECT value FROM settings WHERE key='subListen';")" == 127.0.0.1 && "$(sqlite3 /etc/x-ui/x-ui.db "SELECT value FROM settings WHERE key='subPort';")" == "$links_port" && "$(sqlite3 /etc/x-ui/x-ui.db "SELECT value FROM settings WHERE key='subURI';")" == "https://$links_domain/$links_path/" ]] || fail 'Не удалось настроить сервер подписок 3x-ui.'
  start_xui
}

write_stream_config() {
  cat >/etc/nginx/stream-enabled/subscription-server.conf <<EOF
map \$ssl_preread_server_name \$subscription_server_sni_backend {
EOF
  if has_panel; then
    printf '    "%s" site_tls_backend;\n' "$site_domain" >>/etc/nginx/stream-enabled/subscription-server.conf
    printf '    "%s" panel_tls_backend;\n' "$panel_domain" >>/etc/nginx/stream-enabled/subscription-server.conf
    printf '    "%s" links_tls_backend;\n' "$links_domain" >>/etc/nginx/stream-enabled/subscription-server.conf
  fi
  if has_fileup; then
    printf '    "%s" fileup_panel_tls_backend;\n' "$fileup_panel_domain" >>/etc/nginx/stream-enabled/subscription-server.conf
    printf '    "%s" fileup_public_tls_backend;\n' "$fileup_public_domain" >>/etc/nginx/stream-enabled/subscription-server.conf
  fi
  if has_manager; then
    printf '    "%s" manager_tls_backend;\n' "$manager_domain" >>/etc/nginx/stream-enabled/subscription-server.conf
  fi
  cat >>/etc/nginx/stream-enabled/subscription-server.conf <<'EOF'
    default reject_unknown_sni;
}
EOF
  if has_panel; then
    cat >>/etc/nginx/stream-enabled/subscription-server.conf <<EOF
upstream site_tls_backend { server 127.0.0.1:$site_backend_port; }
upstream panel_tls_backend { server 127.0.0.1:$panel_backend_port; }
upstream links_tls_backend { server 127.0.0.1:$links_backend_port; }
EOF
  fi
  if has_fileup; then
    cat >>/etc/nginx/stream-enabled/subscription-server.conf <<EOF
upstream fileup_panel_tls_backend { server 127.0.0.1:$fileup_backend_port; }
upstream fileup_public_tls_backend { server 127.0.0.1:$fileup_backend_port; }
EOF
  fi
  if has_manager; then
    printf 'upstream manager_tls_backend { server 127.0.0.1:%s; }\n' "$manager_backend_port" >>/etc/nginx/stream-enabled/subscription-server.conf
  fi
  cat >>/etc/nginx/stream-enabled/subscription-server.conf <<'EOF'
upstream reject_unknown_sni { server unix:/run/subscription-server-reject.sock; }
server { listen 443; listen [::]:443; proxy_protocol on; ssl_preread on; proxy_pass $subscription_server_sni_backend; }
EOF
}

write_manager_config() {
  has_manager || return 0
  cat >"/etc/nginx/sites-available/$manager_domain" <<EOF
server {
    listen 127.0.0.1:$manager_backend_port ssl proxy_protocol;
    server_name $manager_domain;
    root $manager_root;
    index index.html;
    client_max_body_size 0;
    real_ip_header proxy_protocol;
    set_real_ip_from 127.0.0.1;
    ssl_certificate /etc/letsencrypt/live/$manager_domain/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$manager_domain/privkey.pem;

    location = /$admin_path {
        proxy_pass http://127.0.0.1:$app_port;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$subscription_server_connection_upgrade;
        proxy_read_timeout 120s;
        proxy_buffering off;
    }
    location ^~ /$admin_path/_next/static/ {
        alias /opt/subscription-server/.next/standalone/.next/static/;
        access_log off;
        expires 1y;
        add_header Cache-Control "public, max-age=31536000, immutable";
    }
    location ^~ /$admin_path/ {
        proxy_pass http://127.0.0.1:$app_port;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$subscription_server_connection_upgrade;
        proxy_read_timeout 120s;
        proxy_buffering off;
    }

    # The SubManager UI uses absolute /api paths. They are internally routed to its secret basePath.
    location = /api/cron/update { return 404; }
    location = /api/backup/import {
        rewrite ^ /$admin_path\$uri break;
        proxy_pass http://127.0.0.1:$app_port;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_request_buffering off;
        proxy_buffering off;
    }
    location ^~ /api/subscriptions/ {
        rewrite ^ /$admin_path\$uri break;
        proxy_pass http://127.0.0.1:$app_port;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_read_timeout 900s;
        proxy_send_timeout 900s;
        proxy_buffering off;
    }
    location ^~ /api/ {
        rewrite ^ /$admin_path\$uri break;
        proxy_pass http://127.0.0.1:$app_port;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_read_timeout 120s;
        proxy_buffering off;
    }
    location ^~ /s/ {
        rewrite ^ /$admin_path\$uri break;
        proxy_pass http://127.0.0.1:$app_port;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_read_timeout 120s;
        proxy_buffering off;
    }
    location = /invilink-default-logo.webp {
        rewrite ^ /$admin_path\$uri break;
        proxy_pass http://127.0.0.1:$app_port;
    }
    location = /amneziawg.webp {
        rewrite ^ /$admin_path\$uri break;
        proxy_pass http://127.0.0.1:$app_port;
    }
    location / { try_files \$uri \$uri/ /index.html; }
}
EOF
}

write_fileup_config() {
  has_fileup || return 0
  cat >"/etc/nginx/sites-available/$fileup_panel_domain" <<EOF
server {
    listen 127.0.0.1:$fileup_backend_port ssl proxy_protocol;
    server_name $fileup_panel_domain;
    real_ip_header proxy_protocol;
    set_real_ip_from 127.0.0.1;
    ssl_certificate /etc/letsencrypt/live/$fileup_panel_domain/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$fileup_panel_domain/privkey.pem;
    root $site_root;
    index index.html;
    client_max_body_size 0;
    absolute_redirect off;
    location = / { try_files /index.html =404; }
    location = /$fileup_panel_path { return 308 /$fileup_panel_path/; }
    location ^~ /$fileup_panel_path/ {
        proxy_pass http://127.0.0.1:$fileup_port/;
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
  cat >"/etc/nginx/sites-available/$fileup_public_domain" <<EOF
server {
    listen 127.0.0.1:$fileup_backend_port ssl proxy_protocol;
    server_name $fileup_public_domain;
    real_ip_header proxy_protocol;
    set_real_ip_from 127.0.0.1;
    ssl_certificate /etc/letsencrypt/live/$fileup_public_domain/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$fileup_public_domain/privkey.pem;
    client_max_body_size 0;
    location ~ ^/(s|u)/ { proxy_pass http://127.0.0.1:$fileup_port; proxy_set_header Host \$host; proxy_set_header X-Forwarded-Proto https; }
    location ~ ^/api/(public|file|download)/ { proxy_pass http://127.0.0.1:$fileup_port; proxy_set_header Host \$host; proxy_set_header X-Forwarded-Proto https; proxy_request_buffering off; }
    location = /api/og-image { proxy_pass http://127.0.0.1:$fileup_port; proxy_set_header Host \$host; proxy_set_header X-Forwarded-Proto https; }
    location / { return 404; }
}
EOF
}

write_landing_pages() {
  local root
  local -a roots=()
  has_panel && roots+=("$site_root")
  has_manager && roots+=("$manager_root")
  has_fileup && roots+=("$site_root")
  for root in "${roots[@]}"; do
    install -d -m 755 "$root"
    if [[ "$landing_page_mode" == custom ]]; then
      install -m 644 "$landing_page_file" "$root/index.html"
    else
      cat >"$root/index.html" <<'EOF'
<!doctype html>
<html lang="ru">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Сайт в разработке</title><style>:root{color-scheme:dark;font-family:Inter,system-ui,sans-serif;background:#080b12;color:#eff5ff}*{box-sizing:border-box}body{min-height:100vh;margin:0;display:grid;place-items:center;padding:2rem;background:radial-gradient(circle at 15% 15%,#164668,transparent 34rem),radial-gradient(circle at 85% 85%,#30256e,transparent 34rem),#080b12}.card{width:min(100%,46rem);padding:clamp(2rem,7vw,5rem);border:1px solid #31516d;background:#0d1522cc;box-shadow:0 2rem 6rem #0008}.mark{width:.7rem;height:.7rem;border-radius:50%;background:#8df2bc;box-shadow:0 0 1rem #8df2bc;margin-bottom:2rem}p{color:#b7c4d9;line-height:1.7}h1{font-size:clamp(2.5rem,8vw,5rem);line-height:.95;margin:0 0 1.5rem;letter-spacing:-.06em}</style></head>
<body><main class="card"><div class="mark"></div><h1>Сайт<br>в разработке.</h1><p>Мы готовим новый цифровой опыт. Скоро здесь появится всё самое важное.</p></main></body>
</html>
EOF
       chmod 644 "$root/index.html"
     fi
  done
}

write_nginx() {
  local -a http_domains=()
  local server_names sandbox_https_port=""
  [[ ${SANDBOX_TLS:-false} == true ]] && sandbox_https_port=:8443
  has_panel && http_domains+=("$site_domain" "$panel_domain" "$links_domain")
  has_manager && http_domains+=("$manager_domain")
  has_fileup && http_domains+=("$fileup_panel_domain" "$fileup_public_domain")
  server_names=${http_domains[*]}
  install -d -m 755 /etc/nginx/stream-enabled /etc/nginx/sites-available /etc/nginx/sites-enabled /var/www/3x-ui-packplus
  write_landing_pages
  write_stream_config
  cat >/etc/nginx/sites-available/00-subscription-server.conf <<'EOF'
map $http_upgrade $subscription_server_connection_upgrade { default upgrade; '' close; }
EOF
  cat >/etc/nginx/sites-available/80-subscription-server.conf <<EOF
server { listen 80; listen [::]:80; server_name $server_names; return 301 https://\$host$sandbox_https_port\$request_uri; }
EOF
  if has_panel; then
    cat >"/etc/nginx/sites-available/$site_domain" <<EOF
server {
    listen 127.0.0.1:$site_backend_port ssl proxy_protocol;
    server_name $site_domain;
    root $site_root;
    index index.html;
    real_ip_header proxy_protocol;
    set_real_ip_from 127.0.0.1;
    ssl_certificate /etc/letsencrypt/live/$site_domain/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$site_domain/privkey.pem;
    location / { try_files \$uri \$uri/ /index.html; }
}
EOF
    cat >"/etc/nginx/sites-available/$panel_domain" <<EOF
server {
    listen 127.0.0.1:$panel_backend_port ssl proxy_protocol;
    server_name $panel_domain;
    root $site_root;
    index index.html;
    real_ip_header proxy_protocol;
    set_real_ip_from 127.0.0.1;
    ssl_certificate /etc/letsencrypt/live/$panel_domain/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$panel_domain/privkey.pem;
    absolute_redirect off;
    location /$panel_path/ {
        proxy_pass http://127.0.0.1:$panel_port;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$subscription_server_connection_upgrade;
    }
    location = /$panel_path { return 308 /$panel_path/; }
    location / { try_files \$uri \$uri/ /index.html; }
}
EOF
    cat >"/etc/nginx/sites-available/$links_domain" <<EOF
server {
    listen 127.0.0.1:$links_backend_port ssl proxy_protocol;
    server_name $links_domain;
    real_ip_header proxy_protocol;
    set_real_ip_from 127.0.0.1;
    ssl_certificate /etc/letsencrypt/live/$links_domain/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$links_domain/privkey.pem;
    location / {
        proxy_pass http://127.0.0.1:$links_port;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
    }
}
EOF
  fi
  write_fileup_config
  write_manager_config
  ln -sfn /etc/nginx/sites-available/00-subscription-server.conf /etc/nginx/sites-enabled/00-subscription-server.conf
  ln -sfn /etc/nginx/sites-available/80-subscription-server.conf /etc/nginx/sites-enabled/80-subscription-server.conf
  if has_panel; then
    ln -sfn "/etc/nginx/sites-available/$site_domain" "/etc/nginx/sites-enabled/$site_domain"
    ln -sfn "/etc/nginx/sites-available/$panel_domain" "/etc/nginx/sites-enabled/$panel_domain"
    ln -sfn "/etc/nginx/sites-available/$links_domain" "/etc/nginx/sites-enabled/$links_domain"
  fi
  if has_fileup; then
    ln -sfn "/etc/nginx/sites-available/$fileup_panel_domain" "/etc/nginx/sites-enabled/$fileup_panel_domain"
    ln -sfn "/etc/nginx/sites-available/$fileup_public_domain" "/etc/nginx/sites-enabled/$fileup_public_domain"
  fi
  if has_manager; then
    ln -sfn "/etc/nginx/sites-available/$manager_domain" "/etc/nginx/sites-enabled/$manager_domain"
  fi
  rm -f /etc/nginx/sites-enabled/default
  grep -qxF 'stream { include /etc/nginx/stream-enabled/*.conf; }' /etc/nginx/nginx.conf || printf '\nstream { include /etc/nginx/stream-enabled/*.conf; }\n' >>/etc/nginx/nginx.conf
  nginx -t
  systemctl enable nginx
  systemctl restart nginx
}

write_routing_state() {
  install -d -m 700 /etc/subscription-server
  {
    printf 'SITE_BACKEND_PORT=%q\n' "$site_backend_port"
    printf 'PANEL_BACKEND_PORT=%q\n' "$panel_backend_port"
    printf 'LINKS_BACKEND_PORT=%q\n' "$links_backend_port"
    printf 'MANAGER_BACKEND_PORT=%q\n' "$manager_backend_port"
    printf 'FILEUP_BACKEND_PORT=%q\n' "$fileup_backend_port"
    printf 'PANEL_PORT=%q\n' "$panel_port"
    printf 'LINKS_PORT=%q\n' "$links_port"
    printf 'APP_PORT=%q\n' "$app_port"
    printf 'FILEUP_PORT=%q\n' "$fileup_port"
  } >/etc/subscription-server/routing.env
  chmod 600 /etc/subscription-server/routing.env
}

verify_routes() {
  local site_code panel_code links_code manager_code manager_panel_code fileup_panel_code fileup_root_code fileup_api_code fileup_public_root_code
  if has_panel; then
    site_code=$(curl -ksS --noproxy '*' --resolve "$site_domain:443:127.0.0.1" -o /dev/null -w '%{http_code}' "https://$site_domain/")
    panel_code=$(curl -ksS --noproxy '*' --resolve "$panel_domain:443:127.0.0.1" -o /dev/null -w '%{http_code}' "https://$panel_domain/$panel_path/")
    [[ "$site_code" == 200 && "$panel_code" == 200 ]] || fail "Проверка маршрутов сайта или 3x-ui завершилась ошибкой."
    for _ in $(seq 1 30); do
      ss -ltnH | awk -v endpoint="127.0.0.1:$links_port" '$4 == endpoint { found=1 } END { exit !found }' && break
      sleep 1
    done
    ss -ltnH | awk -v endpoint="127.0.0.1:$links_port" '$4 == endpoint { found=1 } END { exit !found }' || fail "Сервер подписок 3x-ui не привязан к 127.0.0.1:$links_port."
    links_code=$(curl -ksS --noproxy '*' --resolve "$links_domain:443:127.0.0.1" -o /dev/null -w '%{http_code}' "https://$links_domain/$links_path/__subscription_probe__")
    [[ "$links_code" == 404 ]] || fail "Проверка маршрута подписок 3x-ui завершилась ошибкой."
  fi
  if has_fileup; then
    fileup_panel_code=$(curl -ksS --noproxy '*' --resolve "$fileup_panel_domain:443:127.0.0.1" -o /dev/null -w '%{http_code}' "https://$fileup_panel_domain/$fileup_panel_path/")
    fileup_root_code=$(curl -ksS --noproxy '*' --resolve "$fileup_panel_domain:443:127.0.0.1" -o /dev/null -w '%{http_code}' "https://$fileup_panel_domain/")
    fileup_api_code=$(curl -ksS --noproxy '*' --resolve "$fileup_panel_domain:443:127.0.0.1" -o /dev/null -w '%{http_code}' "https://$fileup_panel_domain/api/state")
    fileup_public_root_code=$(curl -ksS --noproxy '*' --resolve "$fileup_public_domain:443:127.0.0.1" -o /dev/null -w '%{http_code}' "https://$fileup_public_domain/")
    [[ "$fileup_panel_code" == 200 && "$fileup_root_code" == 404 && "$fileup_api_code" == 404 && "$fileup_public_root_code" == 404 ]] || fail "Проверка скрытого маршрута FileUpShare завершилась ошибкой."
  fi
  if has_manager; then
    manager_code=$(curl -ksS --noproxy '*' --resolve "$manager_domain:443:127.0.0.1" -o /dev/null -w '%{http_code}' "https://$manager_domain/")
    manager_panel_code=$(curl -ksSL --noproxy '*' --resolve "$manager_domain:443:127.0.0.1" -o /dev/null -w '%{http_code}' "https://$manager_domain/$admin_path/")
    [[ "$manager_code" == 200 && "$manager_panel_code" == 200 ]] || fail "Проверка маршрутов SubManager завершилась ошибкой."
  fi
}

main() {
  if has_panel; then
    panel_port=$(free_port)
    links_port=$(free_port)
    while [[ "$links_port" == "$panel_port" ]]; do links_port=$(free_port); done
    panel_backend_port=$(free_port)
    while [[ "$panel_backend_port" == "$panel_port" || "$panel_backend_port" == "$links_port" ]]; do panel_backend_port=$(free_port); done
    site_backend_port=$(free_port)
    while [[ "$site_backend_port" == "$panel_port" || "$site_backend_port" == "$links_port" || "$site_backend_port" == "$panel_backend_port" ]]; do site_backend_port=$(free_port); done
    links_backend_port=$(free_port)
    while [[ "$links_backend_port" == "$panel_port" || "$links_backend_port" == "$links_port" || "$links_backend_port" == "$panel_backend_port" || "$links_backend_port" == "$site_backend_port" ]]; do links_backend_port=$(free_port); done
    panel_path=$(random_value 24 18)
    links_path=$(random_value 24 18)
    while [[ "$links_path" == "$panel_path" ]]; do links_path=$(random_value 24 18); done
    links_json_path=$(random_value 24 18)
    while [[ "$links_json_path" == "$panel_path" || "$links_json_path" == "$links_path" ]]; do links_json_path=$(random_value 24 18); done
    links_clash_path=$(random_value 24 18)
    while [[ "$links_clash_path" == "$panel_path" || "$links_clash_path" == "$links_path" || "$links_clash_path" == "$links_json_path" ]]; do links_clash_path=$(random_value 24 18); done
    panel_user=$(random_value 16 12)
    panel_password=$(random_value 32 24)
    require_certificate "$site_domain"
    require_certificate "$panel_domain"
    require_certificate "$links_domain"
    install_panel
    configure_panel
    configure_links_service
  fi
  if has_fileup; then
    fileup_backend_port=$(free_port)
    while [[ "$fileup_backend_port" == "$panel_port" || "$fileup_backend_port" == "$links_port" || "$fileup_backend_port" == "$panel_backend_port" || "$fileup_backend_port" == "$site_backend_port" || "$fileup_backend_port" == "$links_backend_port" ]]; do fileup_backend_port=$(free_port); done
    require_certificate "$fileup_panel_domain"
    require_certificate "$fileup_public_domain"
  fi
  if has_manager; then
    manager_backend_port=$(free_port)
    while [[ "$manager_backend_port" == "$panel_port" || "$manager_backend_port" == "$links_port" || "$manager_backend_port" == "$panel_backend_port" || "$manager_backend_port" == "$site_backend_port" || "$manager_backend_port" == "$links_backend_port" ]]; do manager_backend_port=$(free_port); done
    require_certificate "$manager_domain"
  fi
  write_nginx
  write_routing_state
  verify_routes
  if has_panel; then
    install -d -m 700 /etc/subscription-server
    cat >/etc/subscription-server/panel.env <<EOF
SITE_DOMAIN=$site_domain
PANEL_DOMAIN=$panel_domain
LINKS_DOMAIN=$links_domain
MANAGER_DOMAIN=$manager_domain
PANEL_PORT=$panel_port
LINKS_PORT=$links_port
PANEL_BACKEND_PORT=$panel_backend_port
SITE_BACKEND_PORT=$site_backend_port
LINKS_BACKEND_PORT=$links_backend_port
MANAGER_BACKEND_PORT=$manager_backend_port
PANEL_PATH=$panel_path
LINKS_PATH=$links_path
LINKS_JSON_PATH=$links_json_path
LINKS_CLASH_PATH=$links_clash_path
PANEL_USER=$panel_user
PANEL_PASSWORD=$panel_password
PANEL_VERSION=$panel_version
EOF
    chmod 600 /etc/subscription-server/panel.env
  fi
}

main
