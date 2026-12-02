#!/usr/bin/env bash
set -euo pipefail
root=/opt/cloudpage
marker=/var/lib/cloudpage-docker-managed
[[ $EUID == 0 ]] || { echo "Удаление Docker выполняется от root."; exit 1; }
[[ ! -e $root && ! -L $root ]] || { echo "Сначала удалите CloudPage отдельно."; exit 1; }
[[ -f $marker && ! -L $marker && $(stat -c '%u:%a' "$marker") == 0:600 ]] || { echo "Docker установлен отдельно или его происхождение неизвестно. Для CloudPage есть отдельный пункт 10 в меню установленной панели."; exit 1; }
unset DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH
export DOCKER_HOST=unix:///var/run/docker.sock
exec 9< /var/lib
flock -n 9 || exit 1
check_resources() {
  local all volumes networks images
  all=$(docker ps -aq | sort) || return 1
  volumes=$(docker volume ls -q) || return 1
  networks=$(docker network ls --format '{{.Name}}') || return 1
  images=$(docker image ls --digests --format '{{.Repository}}:{{.Tag}}@{{.Digest}}') || return 1
  [[ -z $all && -z $volumes ]] &&
    ! grep -qvxE 'bridge|host|none' <<<"$networks" &&
    ! grep -qvxE 'cloudpage:local@[^ ]+|caddy:(2-alpine|<none>)@sha256:003a97808e781aa9f7e75cc2f43d34d461099031faf5e20faefb9f61126836f0|^$' <<<"$images" &&
    [[ $(docker info --format '{{.DockerRootDir}}') == /var/lib/docker ]]
}
if ! check_resources; then
  echo "Docker содержит чужие или неизвестные ресурсы. Ничего не удалено."
  exit 1
fi
umask 077
packages=()
while IFS= read -r package; do packages+=("$package"); done < "$marker"
(( ${#packages[@]} > 0 )) || exit 1
for package in "${packages[@]}"; do
  [[ $package =~ ^[a-z0-9][a-z0-9.+-]+(:[a-z0-9]+)?$ ]] || exit 1
done
plan=$(LC_ALL=C apt-get -s purge "${packages[@]}")
while read -r package; do
  grep -Fxq -- "$package" "$marker" || { echo "APT затронет другой пакет: $package. Отмена."; exit 1; }
done < <(awk '/^(Remv|Purg) / { print $2 }' <<<"$plan")
printf 'Будут удалены пакеты Docker, установленные CloudPage. Каталоги данных Docker сохраняются.\n'
if ! read -rp 'Удалить? [да/нет]: ' confirmation ||
   [[ $confirmation != да && $confirmation != Да && $confirmation != ДА ]]; then
  echo "Удаление отменено."
  exit 0
fi
check_resources || { echo "Состав Docker изменился. Отмена."; exit 1; }
apt-get -y purge "${packages[@]}" </dev/null
if systemctl is-active --quiet docker.socket; then systemctl stop docker.socket; fi
if systemctl is-active --quiet docker.service || systemctl is-active --quiet containerd.service; then
  echo "Docker всё ещё активен. Его данные сохранены."; exit 1
fi
rm -f -- "$marker"
echo "Пакеты Docker удалены. Каталоги данных Docker сохранены."
