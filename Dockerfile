FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        dbus-x11 \
        fonts-dejavu-core \
        gnupg \
        gosu \
        iproute2 \
        libasound2 \
        netbase \
        nftables \
        openbox \
        procps \
        tini \
        xauth \
        xpra \
    && mkdir -p /etc/apt/keyrings \
    && curl -fsSL https://download.max.ru/linux/deb/public.asc \
        | gpg --dearmor -o /etc/apt/keyrings/max.gpg \
    && printf '%s\n' \
        'deb [signed-by=/etc/apt/keyrings/max.gpg] https://download.max.ru/linux/deb stable main' \
        > /etc/apt/sources.list.d/max.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends max \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

RUN useradd --create-home --shell /bin/bash max \
    && mkdir -p /data/home \
    && chown -R max:max /data/home

COPY entrypoint.sh /usr/local/bin/entrypoint.sh

RUN chmod 0755 /usr/local/bin/entrypoint.sh

EXPOSE 14500

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/entrypoint.sh"]
