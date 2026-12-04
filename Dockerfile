ARG BACKREST_VERSION=v1.14.1
FROM garethgeorge/backrest:${BACKREST_VERSION}

# bash, curl and the docker CLI come with the Backrest image
RUN apk add --no-cache jq

ENV BACKREST_DATA=/data \
    BACKREST_CONFIG=/config/config.json \
    XDG_CACHE_HOME=/cache

COPY --chmod=755 rootfs/ /

ENTRYPOINT ["/sbin/tini", "--", "/usr/local/bin/entrypoint.sh"]
CMD ["/backrest"]
