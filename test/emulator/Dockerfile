FROM --platform=linux/amd64 ubuntu:24.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
      xvfb xauth ca-certificates curl xz-utils libsdl2-2.0-0 >/dev/null && rm -rf /var/lib/apt/lists/*
ARG KOREADER=v2026.07.1
RUN curl -fsSL "https://github.com/koreader/koreader/releases/download/${KOREADER}/koreader-linux-x86_64-${KOREADER}.tar.xz" | tar -xJ -C /opt \
 && find /opt -maxdepth 4 -name reader.lua | head -3
