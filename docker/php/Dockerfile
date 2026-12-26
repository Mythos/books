FROM php:8.6.1-fpm-bookworm@sha256:fe7829b20fac2aa8cf4465eb1f8405f786ed6d597fba7e53040c0c74de3225fd

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        git \
        unzip \
        default-mysql-client \
        libfreetype6-dev \
        libicu-dev \
        libjpeg62-turbo-dev \
        libpng-dev \
        libwebp-dev \
        libzip-dev \
    && docker-php-ext-configure gd --with-freetype --with-jpeg --with-webp \
    && docker-php-ext-install -j"$(nproc)" \
        bcmath \
        exif \
        gd \
        intl \
        pcntl \
        pdo_mysql \
        zip \
    && curl -fsSL https://pecl.php.net/get/redis-6.4.0.tgz -o /tmp/redis.tgz \
    && echo 'd57629a0f312a0b5e6ff7c8b68c57774c743904682ee0e7ac13a2f050cd1a97a  /tmp/redis.tgz' | sha256sum -c - \
    && docker-php-source extract \
    && mkdir -p /usr/src/php/ext/redis \
    && tar -xzf /tmp/redis.tgz -C /usr/src/php/ext/redis --strip-components=1 redis-6.4.0 \
    && docker-php-ext-install -j"$(nproc)" redis \
    && docker-php-source delete \
    && rm -f /tmp/redis.tgz \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

COPY --from=composer/composer:2.11.4-bin@sha256:d3e0428ae2845c9a97ffc106720a3eacd8316729f976b760b29c226a84fce6af /composer /usr/bin/composer
COPY docker/php/php.ini /usr/local/etc/php/conf.d/books.ini

WORKDIR /var/www/html
