FROM python:3.13-alpine

WORKDIR /app
COPY scently ./scently
COPY server.py demo_catalog.json docker-entrypoint.sh ./
RUN adduser -D scently \
    && mkdir -p /data/uploads \
    && chown -R scently /data /app \
    && chmod +x docker-entrypoint.sh
USER scently
ENV SCENTLY_UPLOAD_DIR=/data/uploads
VOLUME ["/data"]
EXPOSE 8787
ENTRYPOINT ["sh", "docker-entrypoint.sh"]
