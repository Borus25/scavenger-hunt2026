# ---- Base python ----
FROM python:3.11 AS base
RUN apt-get update
RUN mkdir /app
WORKDIR /app

# ---- Dependencies ----
FROM base AS dependencies
#RUN DEBIAN_FRONTEND=noninteractive apt install -y gcc python3-dev libpq-dev
RUN apt-get update && apt-get install -y \
    gcc \
    python3-dev \
    libpq-dev \
    && rm -rf /var/lib/apt/lists/*

# ---- Release ----
FROM dependencies AS build
WORKDIR /app
ENV PYTHONDONTWRITEBYTECODE 1
ENV PYTHONUNBUFFERED 1
COPY requirements.txt /app
RUN pip3 install --no-cache-dir -r requirements.txt
COPY ./ /app
RUN chmod +x /app/entrypoint.sh
ENTRYPOINT ["/app/entrypoint.sh"]
