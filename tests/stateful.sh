#!/bin/sh
set -eu
old="${1:?old Redis image required}"
new="${2:?new Redis image required}"
helper='golang@sha256:d545147393d9f53226bb60624f0f53a6173493c9d3eb456ec800e15b9152036e'
prefix="hhf-f3-redis-$PPID-$$-$(date +%s)"
data="$prefix-data"
backup="$prefix-backup"
restored="$prefix-restored"
memory="$prefix-memory"
replica="$prefix-replica"
tls="$prefix-tls"
network="$prefix-net"
oldid='' newid='' restoreid='' memid='' primaryid='' repid='' tlsid=''
volumes=''
cleanup() {
  for id in "$oldid" "$newid" "$restoreid" "$memid" "$primaryid" "$repid" "$tlsid"; do [ -z "$id" ] || docker rm -f -v "$id" >/dev/null 2>&1 || true; done
  [ -z "${network_created:-}" ] || docker network rm "$network" >/dev/null 2>&1 || true
  for v in $volumes; do docker volume rm "$v" >/dev/null 2>&1 || true; done
}
trap cleanup EXIT INT TERM
create_volume() {
 if docker volume inspect "$1" >/dev/null 2>&1; then echo "volume collision" >&2; exit 1; fi
 docker volume create "$1" >/dev/null
 volumes="$volumes $1"
}
for v in "$data" "$backup" "$restored" "$memory" "$replica" "$tls"; do create_volume "$v"; done
if docker network inspect "$network" >/dev/null 2>&1; then echo "network collision" >&2; exit 1; fi
docker network create --internal "$network" >/dev/null
network_created=1
# Synthetic, disposable password only; never output it.
export REDIS_PASSWORD='synthetic-hhf-redis-integration!'
run() {
 image="$1"; volume="$2"; net="$3"; shift 3
 docker run -d --network "$net" --read-only --security-opt no-new-privileges --cap-drop ALL --tmpfs /run/redis:uid=1000,gid=1000,mode=0700 -v "$volume:/redis/var" -e REDIS_PASSWORD "$@" "$image"
}
wait_ready() { n=0; until docker exec "$1" /usr/local/bin/entrypoint --health >/dev/null 2>&1; do n=$((n+1)); [ "$n" -lt 40 ] || { docker logs "$1" >&2; exit 1; }; sleep 1; done; }
cli(){ id="$1"; shift; docker exec "$id" /usr/local/bin/entrypoint --cmd "$@"; }
check_state(){
 [ "$(cli "$1" GET synthetic:scalar)" = hhf-redis-value ]
 [ "$(cli "$1" HGET synthetic:hash field)" = abc123 ]
 [ "$(cli "$1" LRANGE synthetic:list 0 -1)" = "$(printf 'a\nb\nc')" ]
}
[ "$(docker image inspect --format '{{.Config.User}}' "$new")" = 1000:1000 ]
docker run --rm --network none --entrypoint /usr/local/bin/redis-server "$new" --version | grep -F 'v=8.12.2 '
docker run --rm --network none --entrypoint /usr/local/bin/redis-server "$old" --version | grep -F 'v=8.12.1 '
if docker run --rm --network none --read-only --tmpfs /run/redis:uid=1000,gid=1000 "$new"; then echo "missing auth accepted" >&2;exit 1; fi
oldid=$(run "$old" "$data" none)
wait_ready "$oldid"
if docker exec "$oldid" /usr/local/bin/redis-cli -e PING >/dev/null 2>&1; then echo "anonymous auth accepted" >&2;exit 1; fi
if docker exec -e REDISCLI_AUTH=wrong-synthetic "$oldid" /usr/local/bin/redis-cli -e PING >/dev/null 2>&1; then echo "invalid auth accepted" >&2;exit 1; fi
[ "$(cli "$oldid" SET synthetic:scalar hhf-redis-value)" = OK ]
[ "$(cli "$oldid" HSET synthetic:hash field abc123)" = 1 ]
[ "$(cli "$oldid" RPUSH synthetic:list a b c)" = 3 ]
check_state "$oldid"
[ "$(cli "$oldid" CONFIG GET appendonly | tail -1)" = yes ]
[ "$(cli "$oldid" CONFIG GET protected-mode | tail -1)" = yes ]
docker stop "$oldid" >/dev/null
# Cold backup source volume mounted read-only, dedicated destination volume.
docker run --rm --network none --read-only -v "$data:/from:ro" -v "$backup:/backup" "$helper" sh -ec 'tar -cpf /backup/redis.tar -C /from .; sha256sum /backup/redis.tar; tar -tf /backup/redis.tar | grep -E "appendonly|dump.rdb" >/dev/null'
docker rm -v "$oldid" >/dev/null;oldid=''
newid=$(run "$new" "$data" none)
wait_ready "$newid"
check_state "$newid"
[ "$(cli "$newid" SET synthetic:new new-version-only)" = OK ]
docker stop "$newid" >/dev/null
docker start "$newid" >/dev/null
wait_ready "$newid"
[ "$(cli "$newid" GET synthetic:new)" = new-version-only ]
check_state "$newid"
docker stop "$newid" >/dev/null
docker run --rm --network none --read-only -v "$backup:/backup:ro" -v "$restored:/restore" "$helper" sh -ec 'tar -xpf /backup/redis.tar -C /restore; test -d /restore'
restoreid=$(run "$old" "$restored" none)
wait_ready "$restoreid"
check_state "$restoreid"
[ "$(cli "$restoreid" EXISTS synthetic:new)" = 0 ]
docker stop "$restoreid" >/dev/null
# In-memory mode loses only synthetic data; direct explicit mode.
memid=$(docker run -d --network none --read-only --security-opt no-new-privileges --cap-drop ALL --tmpfs /run/redis:uid=1000,gid=1000,mode=0700 -v "$memory:/redis/var" -e REDIS_PASSWORD "$new" --in-memory)
wait_ready "$memid"
[ "$(cli "$memid" SET synthetic:mem ephemeral)" = OK ]
[ "$(cli "$memid" CONFIG GET appendonly | tail -1)" = no ]
docker stop "$memid" >/dev/null
docker start "$memid" >/dev/null
wait_ready "$memid"
[ "$(cli "$memid" EXISTS synthetic:mem)" = 0 ]
# Internal-only DNS/replication; no exposed host ports.
docker rm -v "$newid" >/dev/null;newid=''
primaryid=$(run "$new" "$data" "$network" --network-alias redis-primary)
wait_ready "$primaryid"
repid=$(docker run -d --network "$network" --read-only --security-opt no-new-privileges --cap-drop ALL --tmpfs /run/redis:uid=1000,gid=1000,mode=0700 -v "$replica:/redis/var" -e REDIS_PASSWORD "$new" --replica redis-primary)
wait_ready "$repid"
[ "$(cli "$primaryid" SET synthetic:repl replicated)" = OK ]
n=0;until [ "$(cli "$repid" GET synthetic:repl)" = replicated ]; do n=$((n+1));[ "$n" -lt 30 ]||{ echo "replication failed" >&2;exit 1; };sleep 1;done
# Real TLS listener with synthetic private cert (test-only volume, no host exposure).
docker run --rm --network none --read-only --tmpfs /tmp:mode=1777 -v "$tls:/tls" "$helper" sh -ec 'openssl req -x509 -newkey rsa:2048 -nodes -subj /CN=localhost -addext "subjectAltName=IP:127.0.0.1,DNS:localhost" -days 1 -keyout /tls/key.pem -out /tls/cert.pem >/dev/null 2>&1; printf "tls-port 6380\ntls-cert-file /redis/etc/cert.pem\ntls-key-file /redis/etc/key.pem\ntls-ca-cert-file /redis/etc/cert.pem\ntls-auth-clients no\n" > /tls/redis.conf; chown 1000:1000 /tls/*; chmod 0600 /tls/key.pem'
tlsid=$(docker run -d --network none --read-only --security-opt no-new-privileges --cap-drop ALL --tmpfs /run/redis:uid=1000,gid=1000,mode=0700 -v "$tls:/redis/etc:ro" -e REDIS_PASSWORD "$new")
wait_ready "$tlsid"
[ "$(cli "$tlsid" --tls --cacert /redis/etc/cert.pem -p 6380 PING)" = PONG ]
echo 'PASS: rootless auth refusal, persistent string/hash/list, cold backup, patch upgrade, restart, restored rollback, memory-only behavior, internal DNS replication, TLS.'
