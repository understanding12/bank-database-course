FROM python:3.12-slim
WORKDIR /app
COPY requirements.lock requirements.lock
RUN pip install --no-cache-dir -r requirements.lock
COPY . .
ENV PYTHONUNBUFFERED=1
RUN useradd --create-home bank && chown -R bank:bank /app
USER bank
CMD ["uvicorn","app.main:app","--host","0.0.0.0","--port","8000"]
