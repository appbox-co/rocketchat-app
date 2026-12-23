#!/usr/bin/env bash
set -euo pipefail
image_ref=${1:?Expected image reference}
[[ "$image_ref" = repo.cylo.net/rocketchat:8.9.3 ]] || exit 1
[[ "$(docker image inspect --format '{{.Os}}/{{.Architecture}}' "$image_ref")" = linux/amd64 ]]
run_id="rocketchat-893-gate-$$"
fresh="${run_id}-fresh"
old="${run_id}-old"
new="${run_id}-new"
volumes=("${run_id}-data" "${run_id}-logs" "${run_id}-config")
cleanup() {
  docker rm -f "$fresh" "$old" "$new" >/dev/null 2>&1 || true
  docker volume rm "${volumes[@]}" >/dev/null 2>&1 || true
}
trap cleanup EXIT
wait_version() {
  local container=$1 expected=$2 info attempt
  for attempt in $(seq 1 450); do
    [[ "$(docker inspect --format '{{.State.Running}}' "$container")" = true ]] || { echo "Test container exited: $container" >&2; return 1; }
    if ! docker exec "$container" test -f /etc/rc_installed 2>/dev/null; then sleep 2; continue; fi
    if [[ "$(docker exec "$container" sv status /etc/service/rocketchat /etc/service/mongodb 2>/dev/null | grep -c '^run:' || true)" != 2 ]]; then sleep 2; continue; fi
    info=$(docker exec "$container" curl -fsS http://127.0.0.1/api/info 2>/dev/null || true)
    if printf '%s' "$info" | python3 -c 'import json,sys; data=json.load(sys.stdin); sys.exit(0 if data.get("version") in {sys.argv[1],".".join(sys.argv[1].split(".")[:2])} else 1)' "$expected" 2>/dev/null; then
      echo "Verified $container serves Rocket.Chat $expected"
      sleep 15
      [[ "$(docker exec "$container" sv status /etc/service/rocketchat /etc/service/mongodb 2>/dev/null | grep -c '^run:' || true)" = 2 ]] || return 1
      [[ "$(docker inspect --format '{{.State.Running}}' "$container")" = true ]] || return 1
      return 0
    fi
    sleep 2
  done
  echo "Timed out waiting for $container" >&2
  return 1
}
mongo_eval() { docker exec "$1" bash -c 'exec mongosh --quiet --port "${MONGO_PORT:-27017}" -u "${DB_USER:-mongoUser}" -p "${DB_PASS:-mongoPass}" --authenticationDatabase admin rocketchat --eval "$1"' bash "$2" >/dev/null; }
run() { docker run -d --platform linux/amd64 --name "$1" "${@:3}" "$2" >/dev/null; }
# The callback service must clear the pending flag and stay up. The callback itself
# is skipped here; tests/test-installed-callback.sh covers what it sends.
callback_done() {
  local attempt
  for attempt in $(seq 1 60); do
    if ! docker exec "$1" test -e /etc/appbox_callback_pending; then
      docker exec "$1" sv status /etc/service/appbox-callback | grep -q '^run:'
      return
    fi
    sleep 2
  done
  echo "Installed callback still pending in $1" >&2
  return 1
}
admin_login() {
  docker exec "$1" curl -fsS -H 'Content-Type: application/json' \
    -d "{\"user\":\"$admin_user\",\"password\":\"$admin_pass\"}" http://127.0.0.1/api/v1/login \
    | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if d["status"]=="success" and "admin" in d["data"]["me"]["roles"] else 1)'
}
admin_user=gateadmin
admin_pass=$(python3 -c 'import secrets; print(secrets.token_hex(16))')
admin_env=(-e SKIP_APPBOX_CALLBACK=1 -e INSTANCE_ID=1 -e ADMIN_USERNAME="$admin_user" -e ADMIN_PASS="$admin_pass" -e ADMIN_EMAIL=gate@example.test)
"$(dirname "$0")/../tests/test-installed-callback.sh"
docker run --rm --entrypoint sh "$image_ref" -ec '
 test "$RC_VERSION" = 8.9.3
 test "$(node --version)" = v24.24.0
 mongod --version | grep -Fq v8.0.
 test "$(id -u appbox)" = 1000
 test -f /app/bundle/main.js
 command -v chpst >/dev/null
 ! test -e /home/appbox/rocketchat/.cache/node-gyp
 ! test -e /home/appbox/rocketchat/.npm
 ! grep -Eq "^set -x$" /etc/my_init.d/30_rocketchat.sh
'
fresh_install() {
  run "$fresh" "$image_ref" "${admin_env[@]}"
  wait_version "$fresh" 8.9.3
  callback_done "$fresh"
  admin_login "$fresh"
  docker restart "$fresh" >/dev/null
  wait_version "$fresh" 8.9.3
  admin_login "$fresh"
  docker stop --time 90 "$fresh" >/dev/null
}
upgrade() {
  docker pull repo.cylo.net/rocketchat:8.9.0 >/dev/null
  for volume in "${volumes[@]}"; do docker volume create "$volume" >/dev/null; done
  mounts=(-v "${volumes[0]}:/home/appbox/mongodb/data" -v "${volumes[1]}:/home/appbox/logs" -v "${volumes[2]}:/home/appbox/config")
  # 8.9.0 has no SKIP_APPBOX_CALLBACK, so its callback is turned off instead.
  run "$old" repo.cylo.net/rocketchat:8.9.0 -e APP_APEX_CALLBACK=false "${admin_env[@]}" "${mounts[@]}"
  wait_version "$old" 8.9.0
  admin_login "$old"
  mongo_eval "$old" 'db.appbox_release_canary.insertOne({_id:"upgrade",value:"persistent-data"}); db.rocketchat_settings.updateOne({_id:"uniqueID"},{$set:{value:"appbox-upgrade-identity-canary"}},{upsert:true});'
  docker stop --time 90 "$old" >/dev/null
  run "$new" "$image_ref" "${admin_env[@]}" "${mounts[@]}"
  wait_version "$new" 8.9.3
  callback_done "$new"
  admin_login "$new"
  mongo_eval "$new" 'quit(db.appbox_release_canary.findOne({_id:"upgrade"})?.value === "persistent-data" && db.rocketchat_settings.findOne({_id:"uniqueID"})?.value === "appbox-upgrade-identity-canary" ? 0 : 1)'
  docker restart "$new" >/dev/null
  wait_version "$new" 8.9.3
  admin_login "$new"
}
# The two paths share nothing, so they run side by side.
fresh_install & fresh_pid=$!
upgrade & upgrade_pid=$!
failed=0
wait "$fresh_pid" || { echo "Fresh install path failed" >&2; failed=1; }
wait "$upgrade_pid" || { echo "Upgrade path failed" >&2; failed=1; }
if [[ "$failed" != 0 ]]; then
  for container in "$fresh" "$old" "$new"; do
    echo "--- $container" >&2
    docker logs --tail 40 "$container" >&2 2>&1 || true
  done
  exit 1
fi
python3 "$(dirname "$0")/registry-check.py" "$image_ref"
echo "Fresh install, restart, admin login and 8.9.0 persistent-data upgrade passed"
