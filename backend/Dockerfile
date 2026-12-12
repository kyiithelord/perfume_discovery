FROM python:3.13-alpine

WORKDIR /app
COPY requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt
COPY scently ./scently
COPY server.py demo_catalog.json docker-entrypoint.sh backup.sh ./
RUN adduser -D scently \
    && mkdir -p /data/uploads /backups \
    && chown -R scently /data /app /backups \
    && chmod +x docker-entrypoint.sh
USER scently
ENV SCENTLY_UPLOAD_DIR=/data/uploads
VOLUME ["/data"]
EXPOSE 8787
ENTRYPOINT ["sh", "docker-entrypoint.sh"]
