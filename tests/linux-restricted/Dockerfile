ARG UBUNTU=26.04
FROM ubuntu:${UBUNTU} AS compiler
RUN apt-get update && apt-get install -y --no-install-recommends gcc libc6-dev
COPY deny.c /tmp/deny.c
RUN gcc -Wall -Wextra -Werror -shared -fPIC /tmp/deny.c -o /tmp/deny.so

FROM ubuntu:${UBUNTU}
ARG UBUNTU
RUN case "$UBUNTU" in 24.04) icu=libicu74;; 26.04) icu=libicu78;; *) exit 1;; esac \
    && apt-get update \
    && apt-get install -y --no-install-recommends libc6 libgcc-s1 libstdc++6 zlib1g libgssapi-krb5-2 libssl3t64 "$icu" \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /gate
COPY --from=compiler /tmp/deny.so /gate/deny.so
COPY dotcheck passed.trx check.sh /gate/
RUN chmod 0755 /gate/dotcheck
CMD ["bash", "/gate/check.sh"]
