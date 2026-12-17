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

# 运行时自带常用命令行工具：Agent 不必在"缺 unzip / 缺 python3"上反复试探。
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl wget git bash openssh-client \
      unzip zip xz-utils tar gzip bzip2 file \
      python3 python3-pip python3-venv \
      nodejs npm \
      ripgrep jq less procps make gcc g++ pkg-config \
      sudo \
 && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /data/bin /data/npm/bin \
 && useradd --create-home --uid 10001 forgeai \
 && echo 'forgeai ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/forgeai \
 && chmod 0440 /etc/sudoers.d/forgeai

COPY --from=build /out/forgeai-headless /app/forgeai-headless
COPY core/lib/src/headless/console.html /app/console.html
RUN chmod +x /app/forgeai-headless

ENV FORGEAI_DATA_DIR=/data
# /data/bin 里丢静态二进制即可补工具；forgeai 有免密 sudo，能自己 apt 装包。
ENV PATH=/data/bin:/data/npm/bin:/home/forgeai/.local/bin:$PATH
# npm -g / pip --user 都落到持久卷，重建容器不丢。
ENV NPM_CONFIG_PREFIX=/data/npm
ENV PIP_BREAK_SYSTEM_PACKAGES=1
ENV PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /app
RUN mkdir -p /data /workspace && chown -R forgeai:forgeai /data /workspace

USER forgeai
VOLUME ["/data", "/workspace"]
EXPOSE 8787

ENTRYPOINT ["/app/forgeai-headless", "--host", "0.0.0.0", "--confirm-lan", "--web-root", "/app", "--project-root", "/workspace"]
