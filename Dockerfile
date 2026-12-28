FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    OPENGM_DATA_DIR=/var/lib/opengm
WORKDIR /opt/opengm

COPY requirements.txt ./
RUN python -m pip install --disable-pip-version-check --no-cache-dir -r requirements.txt "gunicorn>=23,<27" tzdata \
    && groupadd --gid 10001 opengm \
    && useradd --uid 10001 --gid opengm --home-dir /var/lib/opengm --create-home --shell /usr/sbin/nologin opengm \
    && chmod 0700 /var/lib/opengm

COPY accounts.py adaptive_training.py api_client.py api_v1.py app.py coach.py coach_claude.py \
     community.py debug_routes.py gm_features.py gm_store.py history.py lan_transport.py mcp_server.py muscles.py \
     nearby_pairing.py services.py workout_builder.py LICENSE ./
COPY docs/CREDITS.md ./docs/
COPY contracts/voice-commands.json ./contracts/
COPY templates/ ./templates/
COPY static/ ./static/

USER opengm
VOLUME ["/var/lib/opengm"]
EXPOSE 5001
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
    CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:5001/api/v1/openapi.json', timeout=3).close()"]
# Keep the in-memory account locks and sign-in limits in one worker.
CMD ["gunicorn", "--workers", "1", "--threads", "8", "--bind", "0.0.0.0:5001", "app:app"]
