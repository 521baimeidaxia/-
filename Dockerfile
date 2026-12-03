# syntax=docker/dockerfile:1

# ---------- 下载阶段：用构建机原生架构下载，避免 arm64 在 QEMU 下龟速解压 ----------
FROM --platform=$BUILDPLATFORM alpine:3.22 AS fetch

ARG TARGETARCH
ARG SINGBOX_VERSION=1.14.6
ARG CLOUDFLARED_VERSION=2026.12.0

RUN apk add --no-cache curl tar

# sing-box：Alpine 用 musl 变体（默认包是 glibc 动态链接，在 musl 上会 not found）
RUN set -eux; \
    case "${TARGETARCH}" in amd64|arm64) ;; *) echo "unsupported arch: ${TARGETARCH}"; exit 1 ;; esac; \
    mkdir -p /out /tmp/sb; got=""; \
    for flavor in "-musl" ""; do \
      case "${TARGETARCH}:${flavor}" in \
        amd64:-musl) expected=002ddb6a750f9de0b4d3b6bfc57e4df1e94a14462754e9f3475ed3d2df95f0ab ;; \
        arm64:-musl) expected=60c04cc75eabc33a5fa4ca48ec2a73b6276be7e2d295615cc16f516efaec0f8a ;; \
        amd64:) expected=273e16c1c7881bee94d71e2e38f5bbb5e14971995fd8dd4e145394bf6d23311b ;; \
        arm64:) expected=7c38264607307de3d2d715f231833b329d84720da4cfd820400ff7ec7ca0d5ea ;; \
        *) echo "unsupported sing-box asset: ${TARGETARCH}:${flavor}"; exit 1 ;; \
      esac; \
      url="https://github.com/SagerNet/sing-box/releases/download/v${SINGBOX_VERSION}/sing-box-${SINGBOX_VERSION}-linux-${TARGETARCH}${flavor}.tar.gz"; \
      if curl -fsSL -o /tmp/sb.tgz "$url"; then \
        echo "$expected  /tmp/sb.tgz" | sha256sum -c -; \
        got="$url"; break; \
      fi; \
      echo "download failed: $url"; \
    done; \
    test -n "$got" || { echo "no usable sing-box archive"; exit 1; }; \
    tar -xzf /tmp/sb.tgz -C /tmp/sb; \
    install -m 0755 "$(find /tmp/sb -type f -name sing-box | head -n 1)" /out/sing-box

RUN set -eux; \
    case "${TARGETARCH}" in \
      amd64) expected=55a73f40dfac9bee4a3bde83d8e8ff9364ba35816c4921adca949dc4fb9ba3ef ;; \
      arm64) expected=113022beb797eb4bb1fa4a32f451aac7ea013dbfad1a55ee22b59c424bf2d373 ;; \
      *) echo "unsupported arch: ${TARGETARCH}"; exit 1 ;; \
    esac; \
    curl -fsSL -o /out/cloudflared \
      "https://github.com/cloudflare/cloudflared/releases/download/${CLOUDFLARED_VERSION}/cloudflared-linux-${TARGETARCH}"; \
    echo "$expected  /out/cloudflared" | sha256sum -c -; \
    chmod 0755 /out/cloudflared

# ---------- 运行阶段 ----------
FROM alpine:3.22

LABEL org.opencontainers.image.title="web" \
      org.opencontainers.image.description="web service" \
      org.opencontainers.image.licenses="MIT"

RUN apk add --no-cache \
      ca-certificates \
      gcompat \
      nodejs \
      tzdata \
      wget \
 && addgroup -S -g 10001 app \
 && adduser -S -u 10001 -G app -h /app app

COPY --from=fetch /out/sing-box /usr/local/bin/sing-box
COPY --from=fetch /out/cloudflared /usr/local/bin/cloudflared

# 在目标架构下自检：musl/架构不匹配会在这里就失败，而不是等容器启动
RUN sing-box version && cloudflared --version

WORKDIR /app
COPY index.js ./
RUN chown -R app:app /app

ENV NODE_ENV=production \
    TZ=Asia/Shanghai \
    NODE_OPTIONS=--max-old-space-size=64

USER app
EXPOSE 3000

# 用 ${PORT} 而不是写死 3000：Railway / Koyeb 会注入动态端口
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD wget -q -O /dev/null "http://127.0.0.1:${PORT:-3000}/healthz" || exit 1

CMD ["node", "/app/index.js"]
