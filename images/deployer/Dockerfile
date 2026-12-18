FROM docker:29.10.1-cli

RUN apk add --no-cache bash ca-certificates coreutils curl git jq procps-ng

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

ARG FORGE_URL
ARG CORE_URL
ARG CORE_REF
COPY bin/lib.sh /build/bin/lib.sh
COPY images/fetch-core.sh /build/images/fetch-core.sh
RUN CORE_URL="$CORE_URL" CORE_REF="$CORE_REF" /build/images/fetch-core.sh /core \
  && rm -rf /build

RUN mkdir -p /logs /status /state /src /loop \
  && chown 10001:10001 /state

COPY bin /opt/loop/bin
COPY deployer /opt/loop/deployer
COPY logwatch /opt/loop/logwatch

WORKDIR /opt/loop
ENTRYPOINT []
CMD ["/opt/loop/deployer/deploy.sh"]
