# Stage 1: Build frontend assets (optional – keep only if you actually use Vite)
FROM node:24-alpine AS frontend

WORKDIR /app

COPY package.json package-lock.json ./
RUN npm ci --omit=dev

COPY . .
# Tailwind is loaded via CDN in Blade; Vite build is optional.
# Fail soft so the image still builds if frontend build is not critical.
RUN npm run build || (mkdir -p public/build && echo "{}" > public/build/manifest.json)


# Stage 2: Laravel + PHP + Apache
FROM php:8.2-apache

# Install system dependencies + PHP extensions in one layer
RUN apt-get update && apt-get install -y --no-install-recommends \
        git \
        unzip \
        libpq-dev \
        libzip-dev \
        libicu-dev \
        libonig-dev \
    && docker-php-ext-configure intl \
    && docker-php-ext-install -j$(nproc) \
        pdo_pgsql \
        mbstring \
        bcmath \
        intl \
        zip \
        opcache \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*

# Enable Apache rewrite
RUN a2enmod rewrite

# Point Apache at Laravel's public directory
ENV APACHE_DOCUMENT_ROOT=/var/www/html/public

RUN sed -ri -e 's!/var/www/html!${APACHE_DOCUMENT_ROOT}!g' \
        /etc/apache2/sites-available/*.conf \
        /etc/apache2/apache2.conf \
        /etc/apache2/conf-available/*.conf

# Render free tier expects the service to listen on port 10000
RUN sed -ri 's/Listen 80/Listen 10000/' /etc/apache2/ports.conf \
    && sed -ri 's/<VirtualHost \*:80>/<VirtualHost *:10000>/' \
        /etc/apache2/sites-available/000-default.conf

# Install Composer
COPY --from=composer:2 /usr/bin/composer /usr/bin/composer

WORKDIR /var/www/html

# Copy application code
COPY . .

# Fail the build early if critical logos are missing
RUN ls -la public \
    && test -f public/icons/logo.png \
    && test -f public/logo.png \
    && chmod 644 public/icons/logo.png public/logo.png \
    || (echo "ERROR: logo PNG missing — ensure public/icons/logo.png and public/logo.png are committed" && exit 1)

# Copy compiled frontend assets
COPY --from=frontend /app/public/build ./public/build

# Install production PHP dependencies
RUN composer install \
        --no-dev \
        --optimize-autoloader \
        --no-interaction \
        --prefer-dist \
        --no-scripts \
    && composer dump-autoload --optimize --no-dev

# Make storage & cache writable by Apache
RUN chown -R www-data:www-data storage bootstrap/cache \
    && chmod -R 775 storage bootstrap/cache

EXPOSE 10000

# Render: generate an ephemeral APP_KEY if one is not provided via environment
CMD ["sh", "-c", "\
  if [ -z \"$APP_KEY\" ]; then \
    export APP_KEY=base64:$(openssl rand -base64 32); \
    echo 'Generated ephemeral APP_KEY — set APP_KEY in Render Dashboard for stable sessions'; \
  fi; \
  php artisan config:clear; \
  php artisan route:clear; \
  php artisan view:clear; \
  apache2-foreground"]
