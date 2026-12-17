# ╔═════════════════════════════════════════════════════╗
# ║                       SETUP                         ║
# ╚═════════════════════════════════════════════════════╝
# GLOBAL
  ARG APP_UID=1000 \
      APP_GID=1000

# :: FOREIGN IMAGES
  FROM 11notes/util AS util
  FROM 11notes/util:bin AS util-bin
  FROM 11notes/distroless AS distroless


# ╔═════════════════════════════════════════════════════╗
# ║                       BUILD                         ║
# ╚═════════════════════════════════════════════════════╝
# :: BIND
  FROM alpine AS build
  ARG APP_VERSION
  COPY --from=util-bin / /

  RUN set -ex; \
    apk --update --no-cache add \
      git \
      alpine-sdk \
      autoconf \
      automake \
      libtool \
      build-base \
      linux-headers \
      make \
      cmake \
      g++ \
      bash \
      ca-certificates \
      fstrm-dev \
      krb5-dev \
      libcap-dev \
      libuv-dev \
      libidn2-dev \
      libxml2-dev~2.13 \
      jemalloc-dev \
      json-c-dev \
      nghttp2-dev \
      openldap-dev \
      "openssl-dev>3" \
      perl \
      protobuf-c-dev \
      userspace-rcu-dev \
      dnssec-root \
      libmaxminddb-dev \
      libmaxminddb-static;

  RUN set -ex; \
    git clone --depth 1 https://gitlab.isc.org/isc-projects/bind9.git -b v${APP_VERSION};

  RUN set -ex; \
    cd /bind9; \
    autoreconf --install; \
    ./configure \
      --prefix=/opt/bind \
      --sysconfdir=/bind/etc \
      --localstatedir=/var \
      --mandir=/usr/share/man \
      --infodir=/usr/share/info \
      --with-gssapi \
      --with-libxml2 \
      --with-json-c \
      --with-openssl \
      --with-jemalloc \
      --with-libidn2 \
      --with-maxminddb \
      --enable-dnstap \
      --enable-largefile \
      --enable-shared \
      --enable-geoip \
      --disable-static \
      --enable-full-report; \
    make -s -j $(nproc) > /dev/null; \
    make install;

  RUN set -ex; \
    mkdir -p /distroless/opt/bind; \
    cp -a /opt/bind/bin /opt/bind/sbin /opt/bind/lib /distroless/opt/bind; \
    find /distroless/opt/bind/lib -name '*.la' -delete; \
    for f in $(find /opt/bind/bin /opt/bind/sbin /opt/bind/lib -type f); do \
      ldd $f 2>/dev/null || true; \
    done \
      | awk '$2 == "=>" && $3 ~ /^\// {print $3} $1 ~ /^\// && $2 ~ /^\(/ {print $1}' \
      | sort -u > /tmp/libs; \
    while read -r lib; do \
      mkdir -p /distroless$(dirname $lib); \
      cp -L $lib /distroless$lib; \
    done < /tmp/libs; \
    if [ -d /usr/lib/ossl-modules ]; then \
      mkdir -p /distroless/usr/lib; \
      cp -a /usr/lib/ossl-modules /distroless/usr/lib; \
    fi;


# :: FILE SYSTEM
  FROM alpine AS file-system
  ARG APP_ROOT

  RUN set -ex; \
    apk --update --no-cache add \
      cmd:dig;

  RUN set -ex; \
    mkdir -p \
      /distroless${APP_ROOT}/etc \
      /distroless${APP_ROOT}/var \
      /distroless/var/run/named;

  RUN set -ex; \
    cat > /distroless${APP_ROOT}/etc/named.conf <<'EOF'
options {
  listen-on { any; };
  directory "/bind/etc";
  recursion no;
  version "0.0";
  auth-nxdomain no;
  max-cache-size 0;
  dnssec-validation auto;
  notify no;
  allow-transfer { none; };
  also-notify { none; };
  prefetch 2 9;
  recursive-clients 4096;
  pid-file none;
};

server ::/0 { bogus yes; };

logging {
  channel console {
    stderr;
    severity info;
    print-time iso8601;
    print-category yes;
    print-severity yes;
  };

  category default { console; };
  category queries { console; };
};

acl acl-rfc1918 {
  127.0.0.1;
  10.0.0.0/8;
  172.16.0.0/12;
  192.168.0.0/16;
};

statistics-channels {
  inet 0.0.0.0 port 8053 allow { acl-rfc1918; };
};

view "resolver" {
  recursion yes;

  match-clients { acl-rfc1918; };
  allow-query { acl-rfc1918; };
  allow-recursion { acl-rfc1918; };
  allow-query-cache { acl-rfc1918; };

  zone "." { type hint; file "/bind/var/root.db"; };
};
EOF

  RUN set -ex; \
    dig +bufsize=1200 +norec NS . @a.root-servers.net | egrep -v ';|^$' | egrep -v '\S.+AAAA.+|^$' | sort > /distroless${APP_ROOT}/var/root.db;


# ╔═════════════════════════════════════════════════════╗
# ║                       IMAGE                         ║
# ╚═════════════════════════════════════════════════════╝
# :: HEADER
  FROM scratch

  # :: default arguments
    ARG TARGETPLATFORM \
        TARGETOS \
        TARGETARCH \
        TARGETVARIANT \
        APP_IMAGE \
        APP_NAME \
        APP_VERSION \
        APP_ROOT \
        APP_UID \
        APP_GID \
        APP_NO_CACHE

  # :: default environment
    ENV APP_IMAGE=${APP_IMAGE} \
        APP_NAME=${APP_NAME} \
        APP_VERSION=${APP_VERSION} \
        APP_ROOT=${APP_ROOT}

  # :: multi-stage
    COPY --from=distroless / /
    COPY --from=build /distroless/ /
    COPY --from=file-system --chown=${APP_UID}:${APP_GID} /distroless/ /

# :: PERSISTENT DATA
  VOLUME ["${APP_ROOT}/etc", "${APP_ROOT}/var"]

# :: MONITORING
  HEALTHCHECK --interval=5s --timeout=2s --start-period=5s \
    CMD ["/opt/bind/bin/dig", "+time=2", "+tries=1", "+header-only", "@127.0.0.1"]

# :: EXECUTE
  USER ${APP_UID}:${APP_GID}
  ENTRYPOINT ["/opt/bind/sbin/named"]
  CMD ["-f", "-c", "/bind/etc/named.conf"]
