# syntax=docker/dockerfile:1

# ---------------------------------------------------------------------------
# Stage 1 — dependency installation
# Uses a full slim image so we can compile any C-extension wheels cleanly,
# then we copy only the resulting site-packages into the final stage.
# ---------------------------------------------------------------------------
FROM python:3.12-slim AS builder

WORKDIR /build

# Copy only the requirements file first so Docker can cache this layer
# independently of application code changes.
COPY requirements.txt .

RUN pip install --upgrade pip --no-cache-dir \
 && pip install --no-cache-dir --prefix=/install -r requirements.txt


# ---------------------------------------------------------------------------
# Stage 2 — final runtime image
# ---------------------------------------------------------------------------
FROM python:3.12-slim AS runtime

# Create a non-root user and group to run the application.
# Running as root inside a container is a security anti-pattern.
RUN groupadd --gid 1001 appgroup \
 && useradd --uid 1001 --gid appgroup --no-create-home appuser

WORKDIR /app

# Copy installed packages from the builder stage.
COPY --from=builder /install /usr/local

# Copy application source.
COPY main.py .

# Switch to the non-root user before the process starts.
USER appuser

# Expose the port uvicorn listens on (documented intent, not a firewall rule).
EXPOSE 8000

# Use exec form so signals (SIGTERM) reach the uvicorn process directly,
# enabling graceful shutdown inside Kubernetes.
CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000"]
