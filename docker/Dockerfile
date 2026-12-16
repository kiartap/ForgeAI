# ForgeAI 无头服务镜像（Linux）
# 多阶段构建：编译独立可执行文件 → 最小运行时镜像
FROM dart:stable AS build

WORKDIR /src
COPY core ./core
COPY headless ./headless

RUN mkdir -p /out \
 && cd core && dart pub get \
 && cd ../headless && dart pub get \
 && dart compile exe bin/serve.dart -o /out/forgeai-headless

FROM debian:bookworm-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git bash \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --create-home --uid 10001 forgeai

COPY --from=build /out/forgeai-headless /app/forgeai-headless
COPY core/lib/src/headless/console.html /app/console.html
RUN chmod +x /app/forgeai-headless

ENV FORGEAI_DATA_DIR=/data
WORKDIR /app
RUN mkdir -p /data /workspace && chown -R forgeai:forgeai /data /workspace

USER forgeai
VOLUME ["/data", "/workspace"]
EXPOSE 8787

ENTRYPOINT ["/app/forgeai-headless", "--host", "0.0.0.0", "--confirm-lan", "--web-root", "/app", "--project-root", "/workspace"]
