# The class app. deploy.sh copies ../data into ./data before it builds.
FROM public.ecr.aws/docker/library/python:3.12-slim
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 DATA_DIR=/app/data
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir --disable-pip-version-check -r requirements.txt
COPY classapp ./classapp
COPY data/*.json ./data/
RUN useradd --system --uid 10001 app
USER app
EXPOSE 8080
CMD ["uvicorn", "classapp.api:app", "--host", "0.0.0.0", "--port", "8080", "--no-access-log"]
