#!/usr/bin/env bash
# Проводит эксперимент static против dynamic целиком.
#
#   scripts/bench.sh [--cold]          # RUNS=3 по умолчанию, RUNS=5 scripts/bench.sh
#
# Для каждого запуска: собирает стенд (код app/ + scripts/bench.gitlab-ci.yml),
# публикует его в проект root/test-service, ждёт пайплайн, снимает тайминги из API
# и считает пик подов k3s. В конце печатает таблицу и сохраняет workspace/bench-report.md.
#
# --cold  перед первым запуском сбрасывает кэши: сборочный кэш Docker хоста
#         (команда затрагивает все проекты на хосте) и неиспользуемые образы в k3s.
#
# Перед прогонами prep разрешает force push на защищённой ветке main проекта
# root/test-service: каждый запуск собирается в новом репозитории без общей
# истории с GitLab, поэтому push возможен только с --force.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUNS="${RUNS:-3}"
COLD=0
for a in "$@"; do [[ "$a" == "--cold" ]] && COLD=1; done

ca="$root/nginx/certs/server.crt"
workdir="$root/workspace"
tmp="$(mktemp -d)"
stand="$tmp/stand"          # сборка стенда и её git-репозиторий живут во временном каталоге
repo="$tmp/repo"
project_path="root/test-service"
mon=""

mkdir -p "$workdir"

cleanup() {
  [[ -n "$mon" ]] && kill "$mon" 2>/dev/null || true
  # отзываем временный токен
  docker exec gitlab gitlab-rails runner \
    'User.find_by_username("root").personal_access_tokens.where(name: "bench").destroy_all' >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT
trap 'rc=$?; echo "ERROR: line $LINENO: $BASH_COMMAND (exit $rc)" >&2' ERR

# ---------- токен для чтения API (короткоживущий, только read_api) ----------
echo "[prep] creating temporary read_api token"
RUBY=$(cat <<'RB'
user = User.find_by_username("root")
abort("root user not found") unless user
user.personal_access_tokens.where(name: "bench").destroy_all
attrs = { name: "bench", scopes: [:read_api], expires_at: 1.day.from_now.to_date }
if PersonalAccessToken.column_names.include?("organization_id")
  attrs[:organization] = Organizations::Organization.first
end
# bench публикует каждый запуск из нового репозитория: история не имеет общих
# коммитов с тем, что уже в GitLab, поэтому push идёт с --force. GitLab по
# умолчанию запрещает force push на защищённую ветку (даже для root), поэтому
# включаем allow_force_push для main, если ветка ещё защищена.
project = Project.find_by_full_path("root/test-service")
if project && (branch = project.protected_branches.find_by(name: "main"))
  branch.update!(allow_force_push: true) unless branch.allow_force_push?
end
puts "PAT=#{user.personal_access_tokens.create!(attrs).token}"
RB
)
PAT=$(docker exec gitlab gitlab-rails runner "$RUBY" | sed -n 's/^PAT=//p')
[[ -n "$PAT" ]] || { echo "failed to create token" >&2; exit 1; }

api() { curl -fsS --cacert "$ca" -H "PRIVATE-TOKEN: $PAT" "https://gitlab.local/api/v4/$1"; }
jget() { python3 -c "import sys,json; d=json.load(sys.stdin); print($1)"; }

if (( COLD )); then
  echo "[prep] cold start: pruning Docker build cache and unused k3s images"
  docker builder prune -af >/dev/null
  docker exec k3s k3s crictl rmi --prune >/dev/null 2>&1 || true
fi

# ---------- монитор подов k3s: каждые 2 с пишет число подов раннера ----------
monitor() {
  local out=$1
  : > "$out"
  while true; do
    docker exec k3s kubectl get pods --no-headers 2>/dev/null | grep -c '^runner-' >> "$out" || true
    sleep 2
  done
}

for i in $(seq 1 "$RUNS"); do
  if (( i == 1 )); then
    (( COLD )) && label="cold" || label="first"
  else
    label="warm"
  fi
  echo "[run $i/$RUNS] ($label)"
  echo "$label" > "$tmp/label$i"

  # собираем стенд: код сервиса, стендовый пайплайн, метка запуска
  rm -rf "$stand"; mkdir -p "$stand"
  find "$root/app" -mindepth 1 -maxdepth 1 ! -name .gitlab-ci.yml -exec cp -a {} "$stand/" \;
  cp "$root/scripts/bench.gitlab-ci.yml" "$stand/.gitlab-ci.yml"
  date +%s%N > "$stand/.bench-run"

  monitor "$tmp/peak$i" & mon=$!

  # репозиторий свежий на каждый запуск; FORCE=1 перезаписывает старую историю стенда в GitLab
  FORCE=1 SRC="$stand" DEST="$repo" PROJECT="$project_path" \
    "$root/scripts/publish-app.sh" "bench run $i ($label)" >/dev/null
  sha=$(git -C "$repo" -c safe.directory="$repo" rev-parse HEAD)
  pid_enc="${project_path//\//%2F}"

  # ждём появления пайплайна для коммита
  pipeline=""
  for _ in $(seq 1 30); do
    pipeline=$(api "projects/$pid_enc/pipelines?sha=$sha" | jget 'd[0]["id"] if d else ""')
    [[ -n "$pipeline" ]] && break
    sleep 2
  done
  [[ -n "$pipeline" ]] || { echo "pipeline for $sha not found" >&2; exit 1; }
  echo "  pipeline #$pipeline: https://gitlab.local/$project_path/-/pipelines/$pipeline"

  # ждём завершения (до 30 минут)
  echo "  (проект приватный, принадлежит root: в браузере заходите под root)"
  status=""
  for n in $(seq 1 360); do
    status=$(api "projects/$pid_enc/pipelines/$pipeline" | jget 'd["status"]')
    case "$status" in success|failed|canceled|skipped) break ;; esac
    if (( n % 3 == 1 )); then   # примерно раз в 15 секунд
      summary=$(api "projects/$pid_enc/pipelines/$pipeline/jobs?per_page=100" \
        | jget '", ".join(f"{k} {v}" for k, v in sorted(__import__("collections").Counter(j["status"] for j in d).items()))')
      echo "  ... $status ($summary)"
    fi
    sleep 5
  done
  echo "  finished: $status"

  kill "$mon" 2>/dev/null || true; wait "$mon" 2>/dev/null || true; mon=""
  api "projects/$pid_enc/pipelines/$pipeline/jobs?per_page=100" > "$tmp/run$i.json"
done

python3 "$root/scripts/bench_report.py" "$tmp" "$workdir/bench-report.md"
echo
echo "Report saved: workspace/bench-report.md"