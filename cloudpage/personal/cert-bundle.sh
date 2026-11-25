#!/usr/bin/env bash
set -euo pipefail
umask 077
export LC_ALL=C
origin=$1
fullchain=$2
key=$3
target=$4
[[ $fullchain == /* && -f $fullchain && $key == /* && -f $key ]] || {
  echo "Укажите абсолютные пути к полной цепочке и закрытому ключу." >&2
  exit 1
}
stage=$(mktemp -- "${target}.XXXXXX")
trap 'rm -f -- "$stage"' EXIT
{
  cat -- "$fullchain"
  printf '\n'
  cat -- "$key"
} > "$stage"
python3 - "$origin" "$stage" <<'PY'
import ssl
import subprocess
import sys
from urllib.parse import urlsplit

host = urlsplit(sys.argv[1]).hostname
try:
    ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER).load_cert_chain(sys.argv[2], password="")
except (OSError, ValueError):
    sys.exit("Проверьте формат PEM, соответствие и отсутствие пароля у закрытого ключа.")
check = "-checkip" if host.replace(".", "").isdigit() else "-checkhost"
result = subprocess.run(
    ["openssl", "x509", "-in", sys.argv[2], "-noout", check, host],
    check=True, capture_output=True, text=True,
)
if "does match certificate" not in result.stdout:
    sys.exit("Сертификат не покрывает адрес CloudPage.")
if subprocess.run(["openssl", "x509", "-in", sys.argv[2], "-noout", "-checkend", "0"],
                  stdout=subprocess.DEVNULL).returncode:
    sys.exit("Сертификат уже истёк или не читается.")
PY
chgrp 1000 "$stage"
chmod 0440 "$stage"
mv -f -- "$stage" "$target"
