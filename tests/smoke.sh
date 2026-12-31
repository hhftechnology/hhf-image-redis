#!/bin/sh
set -eu
image="${1:?candidate image required}"
[ "$(docker image inspect --format '{{.Config.User}}' "$image")" = "1000:1000" ]
if docker run --rm --network none --read-only --tmpfs /run/redis:uid=1000,gid=1000 "$image";then echo 'missing authentication accepted' >&2;exit 1;fi
export REDIS_PASSWORD='synthetic-hhf-smoke-only'
id=$(docker run -d --network none --read-only --security-opt no-new-privileges --cap-drop ALL --tmpfs /run/redis:uid=1000,gid=1000,mode=0700 -e REDIS_PASSWORD "$image")
trap 'docker rm -f -v "$id" >/dev/null 2>&1 || true' EXIT
n=0;until docker exec "$id" /usr/local/bin/entrypoint --health >/dev/null 2>&1;do n=$((n+1));[ "$n" -lt 40 ]||{ docker logs "$id" >&2;exit 1;};sleep 1;done
if docker exec "$id" /usr/local/bin/redis-cli -e PING >/dev/null 2>&1;then echo 'anonymous command accepted' >&2;exit 1;fi
[ "$(docker exec "$id" /usr/local/bin/entrypoint --cmd SET synthetic:smoke value)" = OK ]
[ "$(docker exec "$id" /usr/local/bin/entrypoint --cmd GET synthetic:smoke)" = value ]
docker stop "$id" >/dev/null
docker start "$id" >/dev/null
n=0;until docker exec "$id" /usr/local/bin/entrypoint --health >/dev/null 2>&1;do n=$((n+1));[ "$n" -lt 40 ]||exit 1;sleep 1;done
[ "$(docker exec "$id" /usr/local/bin/entrypoint --cmd GET synthetic:smoke)" = value ]
echo 'PASS: authenticated health, command round trip, persisted synthetic key after restart.'
