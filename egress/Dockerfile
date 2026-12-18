FROM alpine:3.23
RUN apk add --no-cache tinyproxy bash
COPY tinyproxy.conf /etc/tinyproxy/tinyproxy.conf
COPY filter.sh /build/filter.sh
ARG EGRESS_HOSTS
RUN /build/filter.sh "$EGRESS_HOSTS" > /etc/tinyproxy/filter && rm -rf /build
EXPOSE 8888
USER tinyproxy
CMD ["tinyproxy", "-d", "-c", "/etc/tinyproxy/tinyproxy.conf"]
