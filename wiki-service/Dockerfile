FROM python:3.13-slim

WORKDIR /app

# Copy pyproject.toml 
COPY pyproject.toml .

# Install dependencies directly using pip
RUN pip install --no-cache-dir fastapi uvicorn sqlalchemy aiosqlite asyncpg greenlet prometheus-client pydantic

# Copy app code
COPY app/ ./app/

# Verify uvicorn is installed
RUN which uvicorn && uvicorn --version

EXPOSE 8000

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
