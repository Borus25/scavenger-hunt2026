#!/bin/bash

# Цвета для вывода
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

set -e

echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${GREEN}  🚀 SCAVENGER HUNT - ДЕПЛОЙ НА СЕРВЕР${NC}"
echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"

# Проверяем, что мы в корне проекта
if [ ! -f "docker-compose.yaml" ]; then
    echo -e "${RED}❌ Ошибка: Запустите скрипт из корня проекта!${NC}"
    exit 1
fi

# ──────────────────────────────────────────────
# 1. Сбор информации (только при первом запуске)
# ──────────────────────────────────────────────

if [ ! -f ".deploy.env" ]; then
    echo -e "\n${YELLOW}📋 Первый запуск — введите данные для деплоя:${NC}"
    echo "────────────────────────────────────────────────"

    read -p "🌐 Основной домен сайта (например: scavenger.ru): " MAIN_DOMAIN
    read -p "🤖 Домен для бота (например: bot.scavenger.ru): " BOT_DOMAIN
    read -p "📧 Email для Let's Encrypt: " EMAIL
    read -s -p "🔐 Пароль для PostgreSQL: " DB_PASSWORD
    echo ""
    read -s -p "🔐 Пароль для MongoDB: " MONGO_PASSWORD
    echo ""

    # Сохраняем для будущих запусков
    cat > .deploy.env << EOF
MAIN_DOMAIN=$MAIN_DOMAIN
BOT_DOMAIN=$BOT_DOMAIN
EMAIL=$EMAIL
DB_PASSWORD=$DB_PASSWORD
MONGO_PASSWORD=$MONGO_PASSWORD
EOF
else
    source .deploy.env
    echo -e "${GREEN}✅ Используем сохранённые настройки из .deploy.env${NC}"
fi

# ──────────────────────────────────────────────
# 2. Создание Docker-сети
# ──────────────────────────────────────────────

echo -e "\n${BLUE}🌐 Создание Docker-сети scavenger-shared-net...${NC}"
if ! docker network ls | grep -q "scavenger-shared-net"; then
    docker network create scavenger-shared-net
    echo -e "${GREEN}  ✅ Сеть создана${NC}"
else
    echo -e "${GREEN}  ✅ Сеть уже существует${NC}"
fi

# ──────────────────────────────────────────────
# 3. Создание .env файлов
# ──────────────────────────────────────────────

echo -e "\n${BLUE}📝 Создание .env файлов...${NC}"

# infra/.env
mkdir -p infra
cat > infra/.env << EOF
DB_USER=postgres
DB_PASSWORD=$DB_PASSWORD
MONGO_USER=admin
MONGO_PASSWORD=$MONGO_PASSWORD
MONGO_DB=scavenger_hunt_storage
EOF

# bot/.env
cat > bot/.env << EOF
DB_USER=postgres
DB_PASSWORD=$DB_PASSWORD
MONGO_USER=admin
MONGO_PASSWORD=$MONGO_PASSWORD
MONGO_DB=scavenger_hunt_storage
BOT_TOKEN=8538888011:AAGuMoklJUkJHAp_NApSVhTR24UvZ1E7rcY
ADMIN_TOKEN=CAPACITIVE_HEBEPHRENIC_GOVERNANCE_TALL_ABSOLUTION_JEAN_BELA_DIS
BOT_DOMAIN=$BOT_DOMAIN
EOF

# web/.env
mkdir -p web
cat > web/.env << EOF
DB_USER=postgres
DB_PASSWORD=$DB_PASSWORD
BOT_TOKEN=8538888011:AAGuMoklJUkJHAp_NApSVhTR24UvZ1E7rcY
CHAT_IDS=-695909740
WEB_DOMAIN=$MAIN_DOMAIN
EOF

echo -e "${GREEN}  ✅ .env файлы созданы${NC}"

# ──────────────────────────────────────────────
# 4. Запуск инфраструктуры
# ──────────────────────────────────────────────

echo -e "\n${BLUE}🗄️ Запуск инфраструктуры (PostgreSQL, PgBouncer, MongoDB)...${NC}"
cd infra
docker compose up -d
cd ..

echo -e "${GREEN}  ✅ Инфраструктура запущена${NC}"

# Ждем готовности БД
echo -e "${YELLOW}  ⏳ Ожидание готовности PostgreSQL...${NC}"
sleep 5
until docker exec scavenger_db pg_isready -U postgres &> /dev/null; do
    echo -n "."
    sleep 2
done
echo ""
echo -e "${GREEN}  ✅ PostgreSQL готов${NC}"

# ──────────────────────────────────────────────
# 5. Запуск Nginx (сначала только HTTP)
# ──────────────────────────────────────────────

echo -e "\n${BLUE}🔧 Настройка Nginx...${NC}"

# Создаём временные конфиги для получения сертификатов
mkdir -p nginx/conf.d

cat > nginx/conf.d/bot.conf << EOF
server {
    listen 80;
    server_name $BOT_DOMAIN;
    location /.well-known/acme-challenge/ { root /var/www/certbot; }
    location / { return 200 'OK'; }
}
EOF

cat > nginx/conf.d/web.conf << EOF
server {
    listen 80;
    server_name $MAIN_DOMAIN www.$MAIN_DOMAIN;
    location /.well-known/acme-challenge/ { root /var/www/certbot; }
    location / { return 200 'OK'; }
}
EOF

cat > nginx/conf.d/default.conf << EOF
server {
    listen 80 default_server;
    server_name _;
    location /.well-known/acme-challenge/ { root /var/www/certbot; }
    location / { return 404; }
}
EOF

cd nginx
docker compose up -d nginx
cd ..

echo -e "${GREEN}  ✅ Nginx запущен${NC}"

# ──────────────────────────────────────────────
# 6. Получение SSL-сертификатов
# ──────────────────────────────────────────────

echo -e "\n${BLUE}🔐 Проверка SSL-сертификатов...${NC}"

cd nginx

# Функция для получения сертификата с таймаутом и проверкой
get_cert() {
    local domain=$1
    local email=$2

    # Проверяем, существует ли сертификат
    if [ -d "./certbot/conf/live/$domain" ] && [ -f "./certbot/conf/live/$domain/fullchain.pem" ]; then
        echo -e "${GREEN}  ✅ Сертификат для $domain уже существует, пропускаем${NC}"
        return 0
    fi

    echo -e "${YELLOW}  Получаем сертификат для $domain...${NC}"

    # Запускаем certbot НЕ в интерактивном режиме и с таймаутом
    timeout 120 docker compose run --rm -T certbot certonly \
        --webroot \
        --webroot-path=/var/www/certbot \
        --email "$email" \
        --agree-tos \
        --no-eff-email \
        --non-interactive \
        -d "$domain" 2>&1

    local status=$?
    if [ $status -eq 124 ]; then
        echo -e "${RED}  ❌ Ошибка: Таймаут при получении сертификата для $domain. Проверьте DNS или доступность порта 80.${NC}"
        return 1
    elif [ $status -ne 0 ]; then
        echo -e "${RED}  ❌ Ошибка при получении сертификата для $domain.${NC}"
        return 1
    fi

    echo -e "${GREEN}  ✅ Сертификат для $domain успешно получен!${NC}"
    return 0
}

# Получаем сертификат для бота
get_cert "$BOT_DOMAIN" "$EMAIL"

# Получаем сертификат для основного домена
get_cert "$MAIN_DOMAIN" "$EMAIL"

cd ..

echo -e "${GREEN}  ✅ Сертификаты получены${NC}"

# ──────────────────────────────────────────────
# 7. Обновление конфигов Nginx с HTTPS
# ──────────────────────────────────────────────

echo -e "\n${BLUE}🔒 Настройка HTTPS...${NC}"

cat > nginx/conf.d/bot.conf << EOF
server {
    listen 443 ssl;
    server_name $BOT_DOMAIN;
    ssl_certificate /etc/letsencrypt/live/$BOT_DOMAIN/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$BOT_DOMAIN/privkey.pem;
    add_header Strict-Transport-Security "max-age=31536000" always;
    location / {
        proxy_pass http://scavenger_bot:8000;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
server {
    listen 80;
    server_name $BOT_DOMAIN;
    return 301 https://\$host\$request_uri;
}
EOF

cat > nginx/conf.d/web.conf << EOF
server {
    listen 443 ssl;
    server_name $MAIN_DOMAIN www.$MAIN_DOMAIN;
    ssl_certificate /etc/letsencrypt/live/$MAIN_DOMAIN/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$MAIN_DOMAIN/privkey.pem;
    add_header Strict-Transport-Security "max-age=31536000" always;
    location /api/ {
        proxy_pass http://scavenger_web:8000/;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
    location / {
        proxy_pass http://scavenger_front:80;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
server {
    listen 80;
    server_name $MAIN_DOMAIN www.$MAIN_DOMAIN;
    return 301 https://\$host\$request_uri;
}
EOF

cd nginx
docker compose restart nginx
cd ..

echo -e "${GREEN}  ✅ Nginx перезапущен с HTTPS${NC}"

# ──────────────────────────────────────────────
# 8. Запуск бота и веб-приложения
# ──────────────────────────────────────────────

echo -e "\n${BLUE}🤖 Запуск бота...${NC}"
cd bot
docker compose up -d --build
cd ..

echo -e "\n${BLUE}🌍 Запуск веб-приложения...${NC}"
cd web
docker compose up -d --build
cd ..

# ──────────────────────────────────────────────
# 9. Финальная проверка
# ──────────────────────────────────────────────

echo -e "\n${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${GREEN}  ✅ ДЕПЛОЙ ЗАВЕРШЕН!${NC}"
echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"

echo -e "\n${YELLOW}📊 Статус контейнеров:${NC}"
docker ps --format "table {{.Names}}\t{{.Status}}" | grep -E "scavenger|nginx"

echo -e "\n${GREEN}🌐 Доступные адреса:${NC}"
echo "  • Сайт:      https://$MAIN_DOMAIN"
echo "  • Бот API:   https://$BOT_DOMAIN"
echo ""
echo -e "${YELLOW}⚠️  ПРОВЕРЬТЕ:${NC}"
echo "  1. Что DNS-записи $MAIN_DOMAIN и $BOT_DOMAIN указывают на IP сервера"
echo "  2. Логи бота: docker logs scavenger_bot"
echo "  3. Webhook бота установлен на: https://$BOT_DOMAIN/webhook"