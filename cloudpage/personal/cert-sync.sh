#!/usr/bin/env bash
set -euo pipefail
umask 077
root=/opt/cloudpage
service=cloudpage-cert-sync.service
timer=cloudpage-cert-sync.timer
units=/etc/systemd/system
src=$(cd -- "$(dirname -- "$0")" && pwd -P)
die() { echo "$*" >&2; exit 1; }
[[ $EUID == 0 && -d $root && ! -L $root && $(stat -c '%u:%a' "$root") == 0:700 ]] ||
  die "Требуется штатная установка CloudPage и запуск от root."
case ${1:-} in
  enable)
    [[ $# == 3 && $2 == /* && $3 == /* && $2 != *$'\n'* && $3 != *$'\n'* ]] ||
      die "Укажите постоянные абсолютные пути к цепочке сертификата и ключу."
    [[ $(systemctl show -p SystemState --value) =~ ^(running|degraded|starting)$ ]] ||
      die "Для автоматического обновления сертификата требуется systemd."
    for unit in "$service" "$timer"; do
      if [[ -e $units/$unit || -L $units/$unit ]]; then
        [[ $(readlink "$units/$unit" || true) == "$root/$unit" ]] ||
          die "Имя $unit занято другим сервисом."
      fi
    done
    for file in cert-sync.sh recover.sh external-https.sh cert-bundle.sh compose.https.yaml compose.https.external.yaml "$service" "$timer"; do
      mode=0600
      [[ $file != *.sh ]] || mode=0700
      staged=$(mktemp "$root/.cert-sync.XXXXXX")
      install -m "$mode" "$src/$file" "$staged"
      mv -fT -- "$staged" "$root/$file"
    done
    staged=$(mktemp "$root/.cert-sync.XXXXXX")
    printf '%s\n' "$2" "$3" > "$staged"
    mv -fT -- "$staged" "$root/cert-sync.paths"
    systemctl link "$root/$service" "$root/$timer"
    systemctl enable --now "$timer"
    echo "CloudPage проверяет обновление сертификата каждые пять минут."
    ;;
  run)
    [[ -f $root/cert-sync.paths && ! -L $root/cert-sync.paths &&
       $(stat -c '%u:%a' "$root/cert-sync.paths") == 0:600 ]] || die "Файл источника сертификата недоступен."
    {
      IFS= read -r fullchain && IFS= read -r key && ! IFS= read -r extra
    } < "$root/cert-sync.paths" || die "Укажите цепочку сертификата и ключ."
    exec bash "$root/recover.sh" --sync-cert-if-changed "$fullchain" "$key"
    ;;
  disable)
    [[ $(readlink "$units/$timer" || true) == "$root/$timer" ]] || exit 0
    systemctl disable --now "$timer"
    if [[ $(readlink "$units/$service" || true) == "$root/$service" ]]; then
      systemctl stop "$service"
      rm -- "$units/$service"
    fi
    systemctl daemon-reload
    ;;
  *) exit 2 ;;
esac
