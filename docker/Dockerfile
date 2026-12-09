# Dev/verification PHP image. Not part of the fixture app (the app stays Docker-free).
# Build another PHP line with: PHP_VERSION=8.2 docker compose build php-dev
# One stage for each PHP line, so that every base image is pinned by digest; only the one PHP_VERSION names is
# pulled and built.
ARG PHP_VERSION=8.3
FROM php:8.2-cli@sha256:82eed64c00d19d2903de7f2ee86d37a9e960d4870947dc16c2f555594f472cbd AS php-8.2
FROM php:8.3-cli@sha256:a59cecda6bd7ba9b117d3f1047963fdd6e04f8a87012401831ef3caf44324f9a AS php-8.3
FROM php:8.4-cli@sha256:150f2510d8d74a01a9dffa2fcaf1ec59050b9b8d6cf5c29ffa32b668f4fa0f01 AS php-8.4
FROM php-${PHP_VERSION}

RUN apt-get update \
 && apt-get install -y --no-install-recommends git unzip libzip-dev linux-libc-dev \
 && docker-php-ext-install pdo_mysql zip \
 && rm -rf /var/lib/apt/lists/*

COPY --from=composer:2@sha256:5b2137f112f939a92788ceb5e55f54859d9dbf467a44037cf7760bdda949f365 /usr/bin/composer /usr/bin/composer

# Dev only: no memory cap, so peak-memory measurements at large N do not die on the CLI default (128M).
RUN echo "memory_limit=-1" > /usr/local/etc/php/conf.d/zz-dev.ini

WORKDIR /app
