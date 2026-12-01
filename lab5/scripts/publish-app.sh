#!/usr/bin/env bash
# Публикует содержимое app/ в локальный GitLab.
#
#   scripts/publish-app.sh "сообщение коммита"
#   DEBUG=1 scripts/publish-app.sh "..."     # печатать каждую команду
#
# 1. Зеркалит app/ в рабочий репозиторий (всё, кроме .git, заменяется).
# 2. Если репозитория ещё нет, создаёт его.
# 3. git add, git commit, git push в gitlab.local.
#
# Проект в GitLab создаётся самим первым push (push-to-create), интерфейс не нужен.
# Переопределяется переменными: SRC, DEST, PROJECT; FORCE=1 включает принудительный push.
set -euo pipefail

# при любой ошибке: какая строка, какая команда, какой код возврата
trap 'rc=$?; echo "ERROR: line $LINENO: $BASH_COMMAND (exit $rc)" >&2' ERR
[[ "${DEBUG:-}" == "1" ]] && set -x

if [[ $# -lt 1 || -z "$1" ]]; then
  echo "Usage: $0 \"commit message\"" >&2
  exit 1
fi
message="$1"

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
set -a; source "$root/.env"; set +a

src="${SRC:-$root/app}"
dest="${DEST:-$root/workspace/app-service}"
project="${PROJECT:-root/app-service}"
ca="$root/nginx/certs/server.crt"

# git для рабочего репозитория. safe.directory передаём только в командной строке:
# каталог на смонтированном диске часто принадлежит "другому" пользователю, и git
# отказывается с ним работать. Глобальные настройки при этом не трогаем.
g() { git -C "$dest" -c safe.directory="$dest" "$@"; }

echo "[1/4] mirroring $src -> $dest"
mkdir -p "$dest"
# удаляем всё, кроме .git, и копируем заново (включая dotfiles, например
# .gitlab-ci.yml; удалённые в app/ файлы исчезнут и из репозитория)
find "$dest" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
cp -a "$src/." "$dest/"

echo "[2/4] preparing repository"
if [[ ! -d "$dest/.git" ]]; then
  g init -b main
fi
g config http.sslCAInfo "$ca"
g config user.name  >/dev/null || g config user.name  "lab"
g config user.email >/dev/null || g config user.email "lab@gitlab.local"
g remote get-url origin >/dev/null 2>&1 \
  || g remote add origin "https://gitlab.local/${project}.git"

echo "[3/4] commit"
g add .
if g diff --cached --quiet; then
  echo "No changes to commit, pushing existing history"
else
  g commit -m "$message"
fi

echo "[4/4] push to https://gitlab.local/${project}"
# пароль отдаём через временный credential helper: в .git/config он не попадает
push_args=(-u origin main)
[[ "${FORCE:-}" == "1" ]] && push_args=(--force "${push_args[@]}")   # FORCE=1: перезаписать историю в GitLab
g -c credential.helper='!f() { echo username=root; echo "password=${GITLAB_ROOT_PASSWORD}"; }; f' \
  push "${push_args[@]}"

echo "Pushed: https://gitlab.local/${project}"