#!/usr/bin/env bash
# Called under the CloudPage lock after recover.sh verifies the project.
set -euo pipefail
umask 077
die() { echo "$*" >&2; exit 1; }
src=$(cd -- "$(dirname -- "$0")" && pwd -P)
origin=$1
action=$2
shift 2
if [[ $action == --configure-external-https ]]; then
  http_port=$(python3 - "$src" "$origin" "$1" <<'PY'
import socket
import sys
from pathlib import Path
from urllib.parse import urlsplit

sys.path.insert(0, sys.argv[1])
from access import public_http_port

try:
    port = public_http_port(sys.argv[3], urlsplit(sys.argv[2]).port or 443)
    local = int(next(line.split("=")[1] for line in Path(".env").read_text().splitlines()
                     if line.startswith("HOMEPAGE_PORT=")))
    if port in (80, local):
        raise ValueError("Выберите порт, отличный от 80 и локального порта приложения.")
    with socket.socket() as sock:
        sock.bind(("0.0.0.0", port))
except (OSError, ValueError) as error:
    sys.exit(f"HTTP-порт CloudPage недоступен: {error}")
print(port)
PY
)
  published=$(docker ps --format '{{.Ports}}')
  if grep -Eq ":$http_port->[0-9]+/tcp" <<<"$published"; then
    die "HTTP-порт уже опубликован другим контейнером."
  fi
  shift
fi
fullchain=$1
key=$2
shift 3
compose() { docker compose "${args[@]}" "$@"; }
args=("$@")
if [[ $action == --sync-cert-if-changed && -z $(compose ps --status running -q proxy) ]]; then
  exit 0
fi
files=(external-tls/server.pem)
if [[ $action == --configure-external-https ]]; then
  [[ -n $(compose ps --status running -q proxy) ]] || die "Для штатного переноса включите прокси CloudPage."
  files=(Caddyfile compose.override.yaml .env)
  if [[ ! -e external-tls && ! -L external-tls ]]; then
    install -d -m 0750 -g 1000 external-tls
  fi
  [[ -d external-tls && ! -L external-tls && $(stat -c '%u:%g:%a' external-tls) == 0:1000:750 &&
     ! -e external-tls/server.pem && ! -L external-tls/server.pem ]] ||
    die "Проверьте тип, владельца и права каталога external-tls."
fi
backup=$(mktemp -d .https-backup.XXXXXX)
cp -p -- "${files[@]}" "$backup/"
printf 'Резервная копия: %s/%s\n' "$PWD" "$backup"
mkdir "$backup/new"
if ! bash "$src/cert-bundle.sh" "$origin" "$fullchain" "$key" "$backup/new/server.pem"; then
  rm -rf -- "$backup"
  exit 1
fi
if [[ $action == --sync-cert-if-changed ]] &&
   cmp -s "$backup/new/server.pem" external-tls/server.pem &&
   [[ $(sha256sum < "$backup/new/server.pem") == "$(cat .cert-sync-loaded 2>/dev/null || true)" ]]; then
  rm -rf -- "$backup"
  exit 0
fi
if [[ $action == --configure-external-https ]]; then
  python3 "$src/access.py" caddy "$origin" --external-cert > "$backup/new/Caddyfile"
  chown 1000:1000 "$backup/new/Caddyfile"
  chmod 0400 "$backup/new/Caddyfile"
  install -m 0600 "$src/compose.https.external.yaml" "$backup/new/compose.override.yaml"
  install -m 0600 .env "$backup/new/.env"
  printf 'CLOUDPAGE_HTTP_PORT=%s\n' "$http_port" >> "$backup/new/.env"
fi

recreate=false
rollback() {
  local status=$? file saved
  (( status != 0 )) || return 0
  trap - EXIT
  for file in "${files[@]}"; do
    saved=$backup/${file##*/}
    if ! cp -p -- "$saved" "$backup/restore" || ! mv -f -- "$backup/restore" "$file"; then
      die "Не удалось восстановить $file. Резервная копия: $PWD/$backup"
    fi
  done
  if [[ $action == --configure-external-https ]]; then
    rm -f -- external-tls/server.pem
  fi
  if [[ $recreate == true ]] && ! compose up -d --no-deps --force-recreate --wait --wait-timeout 30 proxy; then
    die "Не удалось запустить прокси после отката. Резервная копия: $PWD/$backup"
  fi
  echo "Прежняя конфигурация прокси восстановлена." >&2
  exit "$status"
}
trap rollback EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mv -f -- "$backup/new/server.pem" external-tls/server.pem
if [[ $action == --configure-external-https ]]; then
  for file in "${files[@]}"; do
    mv -f -- "$backup/new/$file" "$file"
  done
fi
compose config --quiet
compose run --no-deps --rm -T proxy caddy validate --config /etc/caddy/Caddyfile </dev/null
recreate=true
compose up -d --no-deps --force-recreate --wait --wait-timeout 30 proxy
python3 - "$origin" "${http_port:-}" <<'PY'
import http.client
import re
import socket
import ssl
import sys
import time
from pathlib import Path
from urllib.parse import urlsplit

origin, http_port = sys.argv[1:]
endpoint = urlsplit(origin)
pem = Path("external-tls/server.pem").read_text()
expected = ssl.PEM_cert_to_DER_cert(re.search(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", pem, re.S)[0])
context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
# Compare the live leaf against the provisioned certificate. No credentials are sent.
context.check_hostname = False
context.verify_mode = ssl.CERT_NONE
for attempt in range(15):
    try:
        with socket.create_connection(("127.0.0.1", endpoint.port or 443), timeout=2) as sock:
            with context.wrap_socket(sock, server_hostname=endpoint.hostname) as tls:
                if tls.getpeercert(binary_form=True) != expected:
                    raise ValueError("Прокси вернул другой сертификат.")
        if http_port:
            conn = http.client.HTTPConnection("127.0.0.1", int(http_port), timeout=2)
            try:
                conn.request("GET", "/?cloudpage-check=1", headers={"Host": endpoint.netloc})
                response = conn.getresponse()
                if (response.status, response.getheader("Location")) != (308, origin + "/?cloudpage-check=1"):
                    raise ValueError("Редирект с нового HTTP-порта не подтверждён.")
            finally:
                conn.close()
        break
    except (OSError, ValueError, http.client.HTTPException) as error:
        if attempt == 14:
            sys.exit(str(error))
        time.sleep(1)
PY
sha256sum < external-tls/server.pem > "$backup/loaded"
mv -fT -- "$backup/loaded" .cert-sync-loaded
if [[ $action != --configure-external-https ]]; then
  rm -rf -- "$backup"
fi
printf 'HTTPS CloudPage проверен: %s\n' "$origin"
