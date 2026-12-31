# Adapted from 11notes/docker-redis MIT. App selected under AGPLv3, core-only.
ARG BUILDER=golang@sha256:d545147393d9f53226bb60624f0f53a6173493c9d3eb456ec800e15b9152036e
ARG REDIS_VERSION=8.12.2
ARG REDIS_SOURCE=https://codeload.github.com/redis/redis/tar.gz/048c952b2e2625af56ed152431a18556804a322d
ARG REDIS_SHA=sha256:432216f8c0ed576c0c7064223503d529ca2de3b8c2659c1dd60920db8964a778
FROM ${BUILDER} AS build
ARG REDIS_VERSION REDIS_SOURCE REDIS_SHA TARGETARCH
USER 0
ADD --checksum=sha256:c5f948bf6cd6e8e6e8539364bed3280ff67bc2e058de484a1f6cce8d5afcc90e https://deb.debian.org/debian-security/pool/updates/main/o/openssl/libssl-dev_3.0.22-1~deb12u2_amd64.deb /tmp/libssl-dev-amd64.deb
ADD --checksum=sha256:d141686eacc7e271630bf9032cd19cebe984b6864e59c02ac85554ff62941d00 https://deb.debian.org/debian-security/pool/updates/main/o/openssl/libssl-dev_3.0.22-1~deb12u2_arm64.deb /tmp/libssl-dev-arm64.deb
ADD --checksum=${REDIS_SHA} ${REDIS_SOURCE} /tmp/redis.tar.gz
WORKDIR /src
RUN --network=none set -eux; dpkg -i "/tmp/libssl-dev-${TARGETARCH}.deb"; tar -xzf /tmp/redis.tar.gz --strip-components=1 -C /src; make -C src -j4 BUILD_TLS=yes MALLOC=jemalloc OPTIMIZATION=-O2 redis-server redis-cli; src/redis-server --version | grep -F "v=${REDIS_VERSION} "
COPY build/entrypoint/main.go /tmp/entrypoint.go
RUN --network=none CGO_ENABLED=0 GOTOOLCHAIN=local go build -trimpath -ldflags="-s -w" -o /tmp/entrypoint /tmp/entrypoint.go
RUN --network=none set -eux; mkdir -p /out/usr/local/bin /out/etc/ssl/certs /out/usr/share/licenses/redis /out/redis/etc /out/redis/var /out/run/redis /out/tmp; chmod 1777 /out/tmp; cp src/redis-server src/redis-cli /tmp/entrypoint /out/usr/local/bin/; ldd src/redis-server src/redis-cli | awk '{for(i=1;i<=NF;i++) if ($i ~ /^\/[^ ]+\.so(\.[0-9]+)*$/) print $i}' | sort -u > /tmp/liblist; test -s /tmp/liblist; while read -r p; do mkdir -p "/out$(dirname "$p")"; cp -L "$p" "/out$p"; done < /tmp/liblist; for p in /lib/*/libnss_dns.so.2 /lib/*/libnss_files.so.2; do if [ -f "$p" ]; then mkdir -p "/out$(dirname "$p")"; cp -L "$p" "/out$p"; fi; done; cp /etc/ssl/certs/ca-certificates.crt /out/etc/ssl/certs/; printf 'root:x:0:0:root:/root:/sbin/nologin\nredis:x:1000:1000:Redis:/redis:/sbin/nologin\n' > /out/etc/passwd; printf 'root:x:0:\nredis:x:1000:\n' > /out/etc/group; cp LICENSE.txt /out/usr/share/licenses/redis/; if [ -f REDISCONTRIBUTIONS.txt ]; then cp REDISCONTRIBUTIONS.txt /out/usr/share/licenses/redis/; fi; find deps -type f \( -iname 'license*' -o -iname 'copying*' -o -iname 'notice*' -o -iname 'copyright*' \) | while read -r p; do mkdir -p "/out/usr/share/licenses/redis/$(dirname "$p")"; cp "$p" "/out/usr/share/licenses/redis/$p"; done; cp -a /usr/share/doc/libssl3 /usr/share/doc/libc6 /out/usr/share/licenses/redis/; chown 1000:1000 /out/redis/etc /out/redis/var /out/run/redis
FROM scratch
ARG REDIS_VERSION REDIS_SHA
LABEL org.opencontainers.image.title="HHF Redis core" org.opencontainers.image.version="${REDIS_VERSION}" org.opencontainers.image.licenses="AGPL-3.0-only AND MIT" org.opencontainers.image.description="Rootless Redis core, no separately deployed Redis modules"
ENV HOME=/redis REDIS_IP=0.0.0.0 REDIS_PORT=6379 REDISCLI_HISTFILE=/dev/null APP_ROOT=/redis
COPY --from=build /out/ /
COPY --chown=1000:1000 rootfs/redis/etc/redis.conf /redis/etc/redis.conf
COPY LICENSE /usr/share/licenses/hhf-recipe/LICENSE
COPY --from=build /usr/local/go/LICENSE /usr/share/licenses/hhf-runtime/GO-LICENSE
COPY --from=build /usr/local/go/PATENTS /usr/share/licenses/hhf-runtime/GO-PATENTS
COPY --from=build /usr/share/doc/ca-certificates/copyright /usr/share/licenses/hhf-runtime/CA-CERTIFICATES-COPYRIGHT
VOLUME ["/redis/etc","/redis/var"]
USER 1000:1000
EXPOSE 6379
HEALTHCHECK --interval=5s --timeout=2s --start-period=15s CMD ["/usr/local/bin/entrypoint","--health"]
ENTRYPOINT ["/usr/local/bin/entrypoint"]
