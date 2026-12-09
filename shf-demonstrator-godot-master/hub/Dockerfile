FROM python:3.12-slim
WORKDIR /hub
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY hub.py .
ENV PYTHONUNBUFFERED=1
CMD ["python", "hub.py"]
