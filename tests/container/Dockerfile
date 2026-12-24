ARG VERSION=26.04
FROM ubuntu:${VERSION}
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq && apt-get install -y -qq sudo curl ca-certificates >/dev/null \
 && useradd -m -s /bin/bash dev && echo 'dev:dev' | chpasswd \
 && echo 'dev ALL=(ALL) NOPASSWD:ALL' >/etc/sudoers.d/dev
