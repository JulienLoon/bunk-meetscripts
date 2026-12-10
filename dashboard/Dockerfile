FROM python:3.12-alpine
WORKDIR /app
COPY --chmod=644 server.py index.html chart.umd.min.js jszip.min.js ./
USER nobody
EXPOSE 8080
HEALTHCHECK --interval=60s --timeout=3s CMD wget -qO- http://127.0.0.1:8080/healthz || exit 1
CMD ["python3", "-u", "server.py"]
