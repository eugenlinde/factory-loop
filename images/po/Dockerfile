FROM node:24.24.0-bookworm-slim

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

RUN apt-get update \
  && apt-get install -y --no-install-recommends bash ca-certificates coreutils curl git jq procps \
  && rm -rf /var/lib/apt/lists/*

ARG FORGE_URL
ARG CORE_URL
ARG CORE_REF
COPY bin/lib.sh /build/bin/lib.sh
COPY images/fetch-core.sh /build/images/fetch-core.sh
RUN CORE_URL="$CORE_URL" CORE_REF="$CORE_REF" /build/images/fetch-core.sh /core \
  && mkdir -p /etc/loop \
  && FORGE_URL="$FORGE_URL" bash -c '. /build/bin/lib.sh && loop_env_check FORGE_URL && printf "%s\n" "$FORGE_URL"' > /etc/loop/forge-url \
  && chmod 644 /etc/loop/forge-url \
  && rm -rf /build

COPY images/CLAUDE_CODE_VERSION /tmp/versions/
COPY po/PLAYWRIGHT_MCP_VERSION /tmp/versions/
RUN claude_code=$(head -n 1 /tmp/versions/CLAUDE_CODE_VERSION) \
  && playwright_mcp=$(head -n 1 /tmp/versions/PLAYWRIGHT_MCP_VERSION) \
  && [[ $claude_code =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
  && [[ $playwright_mcp =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
  && npm install --global --no-fund --no-audit \
    --allow-scripts=@anthropic-ai/claude-code \
    "@anthropic-ai/claude-code@$claude_code" \
    "@playwright/mcp@$playwright_mcp" \
  && npm config set update-notifier false --location=global \
  && npm cache clean --force \
  && rm -rf /tmp/versions

ENV PLAYWRIGHT_BROWSERS_PATH=/ms-playwright
RUN playwright-mcp install-browser --with-deps chromium \
  && rm -rf /var/lib/apt/lists/* \
  && chmod -R a+rX /ms-playwright

RUN useradd --uid 10001 --no-create-home --home-dir /home/po --shell /bin/bash po \
  && mkdir -p /home/po/.claude /po/journal /state /po-logs /logs /status /opt/loop \
  && touch /home/po/.bashrc /home/po/.bash_profile /home/po/.bash_login /home/po/.bash_logout /home/po/.profile \
  && chown root:root /home/po /home/po/.bashrc /home/po/.bash_profile /home/po/.bash_login /home/po/.bash_logout /home/po/.profile \
  && chmod 755 /home/po \
  && chmod 644 /home/po/.bashrc /home/po/.bash_profile /home/po/.bash_login /home/po/.bash_logout /home/po/.profile \
  && chown po:po /home/po/.claude /po/journal /state /po-logs \
  && chmod 700 /home/po/.claude

COPY bin /opt/loop/bin
COPY report /opt/loop/report
COPY po /po
COPY stacks /build/stacks
COPY bin/lib.sh /build/bin/lib.sh
COPY images/po/render.sh /build/images/po/render.sh
ARG STACK
ARG EGRESS_HOSTS
RUN STACK="$STACK" EGRESS_HOSTS="$EGRESS_HOSTS" bash /build/images/po/render.sh /po /build/stacks \
  && rm -rf /build
COPY images/po/entrypoint.sh /opt/loop/entrypoint.sh
COPY images/po/managed-settings.json /etc/claude-code/managed-settings.json
COPY images/po/managed-mcp.json /etc/claude-code/managed-mcp.json
ARG APP_REPO
RUN APP_REPO="$APP_REPO" bash -c '. /opt/loop/bin/lib.sh && loop_env_check APP_REPO && printf "%s\n" "$APP_REPO" > /etc/loop/app-repo' \
  && chmod 644 /etc/loop/app-repo \
  && ln -s /po /opt/loop/po \
  && chown -R root:root /po /opt/loop \
  && chmod -R go-w /po /opt/loop \
  && chown po:po /po/journal

ENV LOOP_BIN=/opt/loop/bin \
  PATH=/opt/loop/bin:$PATH \
  HOME=/home/po \
  CLAUDE_CONFIG_DIR=/home/po/.claude

USER po
WORKDIR /opt/loop
ENTRYPOINT ["/opt/loop/entrypoint.sh"]
