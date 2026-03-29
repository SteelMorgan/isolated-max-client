FROM debian:12-slim

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        libguestfs-tools \
        qemu-utils \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /work
COPY files/ /opt/max-image-builder/files/
COPY build-base-image.sh /opt/max-image-builder/build-base-image.sh
RUN chmod +x /opt/max-image-builder/build-base-image.sh /opt/max-image-builder/files/*.sh

ENTRYPOINT ["/opt/max-image-builder/build-base-image.sh"]
