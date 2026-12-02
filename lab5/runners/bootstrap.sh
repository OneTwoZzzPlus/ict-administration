#!/bin/sh
set -eu

G="docker exec gitlab"

if [ -s /tokens/static ] && [ -s /tokens/dynamic ]; then
  echo "tokens already exist, nothing to do"; exit 0
fi

echo "[1/3] creating temporary admin token..."
RUBY=$(cat <<'RB'
user = User.find_by_username("root")
abort("root user not found; existing users: #{User.pluck(:username).inspect}") unless user
user.personal_access_tokens.where(name: "bootstrap").destroy_all
attrs = { name: "bootstrap", scopes: [:api, :create_runner], expires_at: 1.day.from_now.to_date }
if PersonalAccessToken.column_names.include?("organization_id")
  attrs[:organization] = Organizations::Organization.first
end
pat = user.personal_access_tokens.create!(attrs)
puts "PAT=#{pat.token}"
RB
)
PAT=$($G gitlab-rails runner "$RUBY" | sed -n 's/^PAT=//p')
[ -n "$PAT" ] || { echo "failed to create admin token" >&2; exit 1; }

create_runner() {
  tag=$1
  if [ -s "/tokens/${tag}" ]; then echo "  ${tag}: token exists, skip"; return; fi
  # curl выполняется внутри gitlab: в обход nginx, по http на localhost
  resp=$($G curl -sS -X POST http://localhost/api/v4/user/runners \
    -H "Host: gitlab.local" -H "PRIVATE-TOKEN: ${PAT}" \
    --data "runner_type=instance_type" --data "tag_list=${tag}" \
    --data "run_untagged=false" --data "description=${tag}")
  runner_token=$(printf '%s' "$resp" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
  [ -n "$runner_token" ] || { echo "failed to create runner ${tag}: ${resp}" >&2; exit 1; }
  printf '%s' "$runner_token" > "/tokens/${tag}"
  echo "  ${tag}: created"
}

echo "[2/3] creating runners..."
create_runner static
create_runner dynamic

echo "[3/3] revoking temporary admin token..."
$G gitlab-rails runner 'User.find_by_username("root").personal_access_tokens.where(name: "bootstrap").destroy_all'