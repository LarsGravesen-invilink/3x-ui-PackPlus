#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

panel_domain=""
public_domain=""
app_port=""

while (($#)); do
  case "$1" in
    --panel-domain) panel_domain=${2:-}; shift 2 ;;
    --public-domain) public_domain=${2:-}; shift 2 ;;
    --app-port) app_port=${2:-}; shift 2 ;;
    *) printf 'Неизвестный параметр: %s\n' "$1" >&2; exit 2 ;;
  esac
done

[[ ${EUID:-$(id -u)} -eq 0 ]] || { printf 'Запустите установщик от root.\n' >&2; exit 1; }
[[ "$panel_domain" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ && "$public_domain" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ && "$panel_domain" != "$public_domain" && "$app_port" =~ ^[0-9]+$ ]] || { printf 'Требуются разные корректные домены и внутренний порт FileUpShare.\n' >&2; exit 1; }

install_dir=/opt/fileupshare
data_dir=/var/lib/fileupshare
service_name=fileupshare
repository=https://github.com/LarsGravesen-invilink/File-Up-Share.git

rm -rf "$install_dir"
git clone --depth 1 "$repository" "$install_dir"
(
  cd "$install_dir"
  npm install --no-audit --no-fund
  printf 'VITE_PUBLIC_BASE_URL=https://%s\n' "$public_domain" >.env.production
  node -e 'const fs=require("fs"); const files=["src/components/pages/CreateSharePage.tsx","src/components/pages/CreateUploadPage.tsx","src/components/pages/MySharesPage.tsx","src/components/pages/MyUploadsPage.tsx"]; for (const file of files) { const source=fs.readFileSync(file,"utf8"); const next=source.replaceAll("window.location.origin +", "(import.meta.env.VITE_PUBLIC_BASE_URL || window.location.origin) +"); if (next===source) throw new Error(`Public URL marker was not found in ${file}`); fs.writeFileSync(file,next); } const file="server/index.cjs"; const source=fs.readFileSync(file,"utf8"); const next=source.replace("app.listen(PORT, '\''0.0.0.0'\'', function()", "app.listen(PORT, '\''127.0.0.1'\'', function()"); if (next===source) throw new Error("FileUpShare listener marker was not found"); fs.writeFileSync(file,next);'
  npm run build
)
install -d -m 700 "$data_dir/shares" "$data_dir/received"
cat >"/etc/systemd/system/$service_name.service" <<EOF
[Unit]
Description=FileUpShare
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=$install_dir
Environment=PORT=$app_port
Environment=DATA_DIR=$data_dir
Environment=NODE_ENV=production
ExecStart=/usr/bin/node $install_dir/server/index.cjs
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now "$service_name.service"
for _ in $(seq 1 30); do
  curl -fsS "http://127.0.0.1:$app_port/api/state" >/dev/null 2>&1 && exit 0
  sleep 1
done
printf 'FileUpShare не запустился.\n' >&2
exit 1
