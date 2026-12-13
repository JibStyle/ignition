FROM debian:bookworm-slim

RUN apt-get update                                \
    && apt-get install -y --no-install-recommends \
        bash ca-certificates curl tar gzip        \
        lib32gcc-s1 lib32stdc++6 libstdc++6       \
        python3 python3-venv                      \
    && rm -rf /var/lib/apt/lists/*

ARG IGNITION_UID=10001
ARG IGNITION_GID=10001

RUN groupadd -g "$IGNITION_GID" ignition                               \
    && useradd -m -u "$IGNITION_UID" -g ignition -s /bin/bash ignition \
    && mkdir -p /game                                                  \
    && chown ignition:ignition /game                                   \
    && chmod 0755 /game

USER ignition
ENV HOME=/home/ignition
WORKDIR /home/ignition

RUN mkdir steam                                                               \
    && curl -fsSL                                                             \
        https://client-update.steamstatic.com/installer/steamcmd_linux.tar.gz \
        -o /tmp/steamcmd.tar.gz                                               \
    && tar -xzf /tmp/steamcmd.tar.gz -C steam                                 \
    && rm /tmp/steamcmd.tar.gz

COPY --chown=ignition:ignition scripts /home/ignition

RUN python3 -m venv .venv \
    && .venv/bin/pip install --no-cache-dir pyyaml

VOLUME /game /config
EXPOSE 2302/udp 2303/udp 2304/udp 2305/udp 2306/udp

ENTRYPOINT ["bash", "app.bash"]
