#!/usr/bin/env bash
set -euo pipefail
umask 077
root=/opt/cloudpage
menu=/usr/local/bin/cloudpage
die() { echo "$*" >&2; exit 1; }

[[ $PWD == "$root" && $EUID == 0 && ! -L $root && $(stat -c '%u:%a' "$root") == 0:700 &&
   -f compose.yaml && -f admin.json && -f .env ]] ||
  die "Откройте меню штатной установки CloudPage от root."
unset DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH HOMEPAGE_PORT CLOUDPAGE_HTTP_PORT CLOUDPAGE_HTTPS_PORT
for var in ${!COMPOSE_@}; do unset "$var"; done
export DOCKER_HOST=unix:///var/run/docker.sock
exec 9< .
flock -n 9 || die "Другая операция CloudPage уже запущена."
exec 8>>.admin.lock
flock -n 8 || die "Другая операция с настройками уже запущена."

args=(--project-name cloudpage --env-file .env -f compose.yaml)
if [[ -f compose.override.yaml ]]; then
  args+=(-f compose.override.yaml)
fi
compose() { docker compose "${args[@]}" "$@"; }
check_project() {
  local ids id workdir membership owner
  ids=$(docker ps -aq --filter label=com.docker.compose.project=cloudpage) || return 1
  for id in $ids; do
    workdir=$(docker inspect --format '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' "$id") || return 1
    [[ $workdir == "$root" ]] || return 1
  done
  membership=$(docker network ls -q --filter name='^cloudpage_private$') || return 1
  if [[ -n $membership ]]; then
    owner=$(docker network inspect --format '{{index .Labels "com.docker.compose.project"}}/{{index .Labels "com.docker.compose.network"}}' "$membership") || return 1
    [[ $owner == cloudpage/private ]] || return 1
    membership=$(docker network inspect --format '{{range $id, $_ := .Containers}}{{println $id}}{{end}}' "$membership") || return 1
    for id in $membership; do
      workdir=$(docker inspect --format '{{index .Config.Labels "com.docker.compose.project"}}/{{index .Config.Labels "com.docker.compose.project.working_dir"}}' "$id") || return 1
      [[ $workdir == "cloudpage/$root" ]] || return 1
    done
  fi
}
check_project || die "Найдены чужие или непроверенные ресурсы в проекте CloudPage."
if ! read -rp 'Удалить CloudPage и сохранить резервную копию? [да/нет]: ' confirmation ||
   [[ $confirmation != да && $confirmation != Да && $confirmation != ДА ]]; then
  echo "Удаление отменено."
  exit 0
fi
check_project || die "Состав ресурсов изменился. Удаление отменено."
backup=$(mktemp -d /opt/.cloudpage-removed.XXXXXX)
tar -C /opt -czf "$backup/installation.tgz" cloudpage
tar -tzf "$backup/installation.tgz" >/dev/null
image=$(docker image ls -q cloudpage:local)
if [[ -n $image ]]; then
  [[ $(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.title"}}' cloudpage:local) == cloudpage ]] ||
    die "Происхождение образа cloudpage:local не подтверждено."
  docker image save cloudpage:local | gzip > "$backup/image.tgz"
  gzip -t "$backup/image.tgz"
fi
printf 'Резервная копия: %s\n' "$backup"
compose down </dev/null
if [[ -f $root/cert-sync.sh ]]; then
  bash "$root/cert-sync.sh" disable
fi
cd /
mv -T -- "$root" "$backup/cloudpage"
if [[ $(readlink "$menu" || true) == "$root/menu" ]]; then
  mv -T -- "$menu" "$backup/menu-link"
fi
if [[ -n $image ]] && ! docker image rm cloudpage:local; then
  echo "Установка удалена. Docker сохранил образ cloudpage:local."
else
  echo "CloudPage удалён. Docker сохранён."
fi
