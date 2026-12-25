# Dev/verification PHP image. Not part of the fixture app (the app stays Docker-free).
# Build another PHP line with: PHP_VERSION=8.2 docker compose build php-dev
# One stage for each PHP line, so that every base image is pinned by digest; only the one PHP_VERSION names is
# pulled and built.
ARG PHP_VERSION=8.3
FROM php:8.2-cli@sha256:6197fe799d89390ab85935e6a28e98b8c1d7357c1131e9b1b0299c09e86157dd AS php-8.2
FROM php:8.3-cli@sha256:673c289471a4d893eb3db7218e30c3ab9511aea68522dad603e47971a3795ce9 AS php-8.3
FROM php:8.4-cli@sha256:89d4a3c3b982e9d08fa2e470accd23b587623daf7ad34179b1761c39f3fa480d AS php-8.4
FROM php-${PHP_VERSION}

RUN apt-get update \
 && apt-get install -y --no-install-recommends git unzip libzip-dev linux-libc-dev \
 && docker-php-ext-install pdo_mysql zip \
 && rm -rf /var/lib/apt/lists/*

COPY --from=composer:2@sha256:e9b7acaf51666397cca0df2e570b7e1bf01a3bb8154737244025b6e215baaa0e /usr/bin/composer /usr/bin/composer

# Dev only: no memory cap, so peak-memory measurements at large N do not die on the CLI default (128M).
RUN echo "memory_limit=-1" > /usr/local/etc/php/conf.d/zz-dev.ini

WORKDIR /app
