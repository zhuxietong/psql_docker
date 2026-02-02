#!/usr/bin/env bash
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

echo "===================================="
echo "PostgreSQL Docker Service Setup"
echo "===================================="
echo ""
echo -e "${BLUE}This script will help you configure your PostgreSQL Docker service.${NC}"
echo ""

# Check if docker-compose.yml already exists
if [ -f "docker-compose.yml" ]; then
    echo -e "${YELLOW}Warning: docker-compose.yml already exists!${NC}"
    read -p "Do you want to overwrite it? [y/N]: " overwrite
    if [[ ! "$overwrite" =~ ^[Yy]$ ]]; then
        echo "Setup cancelled."
        exit 0
    fi
    echo ""
fi

# Get configuration from user
echo "Please provide the following configuration:"
echo ""

# Database User
read -p "PostgreSQL User [default: root]: " PG_USER
PG_USER=${PG_USER:-root}

# Database Password
read -p "PostgreSQL Password [default: admin123]: " PG_PASSWORD
PG_PASSWORD=${PG_PASSWORD:-admin123}

# Database Name
read -p "Database Name [default: base]: " PG_DB
PG_DB=${PG_DB:-base}

# Port
read -p "Port to expose [default: 5432]: " PG_PORT
PG_PORT=${PG_PORT:-5432}

# Container Name
read -p "Container Name [default: postgres_server]: " CONTAINER_NAME
CONTAINER_NAME=${CONTAINER_NAME:-postgres_server}

# PostgreSQL Version
read -p "PostgreSQL Version [default: 16]: " PG_VERSION
PG_VERSION=${PG_VERSION:-16}

# Remote Access
echo ""
read -p "Allow remote access from all IPs? [Y/n]: " ALLOW_REMOTE
ALLOW_REMOTE=${ALLOW_REMOTE:-Y}

echo ""
echo "===================================="
echo "Configuration Summary:"
echo "===================================="
echo "  User:          $PG_USER"
echo "  Password:      $PG_PASSWORD"
echo "  Database:      $PG_DB"
echo "  Port:          $PG_PORT"
echo "  Container:     $CONTAINER_NAME"
echo "  Version:       $PG_VERSION"
echo "  Remote Access: $ALLOW_REMOTE"
echo ""
read -p "Proceed with this configuration? [Y/n]: " confirm
confirm=${confirm:-Y}

if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
    echo "Setup cancelled."
    exit 0
fi

echo ""
echo "Creating configuration files..."

# Create docker-compose.yml
cat > docker-compose.yml <<EOF

services:
  postgres:
    image: postgres:${PG_VERSION}-alpine
    container_name: ${CONTAINER_NAME}
    restart: unless-stopped
    ports:
      - "${PG_PORT}:5432"
    environment:
      POSTGRES_USER: "${PG_USER}"
      POSTGRES_PASSWORD: "${PG_PASSWORD}"
      POSTGRES_DB: "${PG_DB}"
    volumes:
      - postgres_data:/var/lib/postgresql/data
      - ./pg_hba.conf:/etc/postgresql/pg_hba.conf
    command:
      - "postgres"
      - "-c"
      - "listen_addresses=*"
      - "-c"
      - "hba_file=/etc/postgresql/pg_hba.conf"

volumes:
  postgres_data:
    driver: local
EOF

echo -e "${GREEN}✓ docker-compose.yml created${NC}"

# Create pg_hba.conf based on remote access choice
if [[ "$ALLOW_REMOTE" =~ ^[Yy]$ ]]; then
    cat > pg_hba.conf <<'EOF'
# PostgreSQL Client Authentication Configuration File
# ===================================================

# TYPE  DATABASE        USER            ADDRESS                 METHOD

# "local" is for Unix domain socket connections only
local   all             all                                     trust

# IPv4 local connections:
host    all             all             127.0.0.1/32            md5

# IPv6 local connections:
host    all             all             ::1/128                 md5

# Allow connections from anywhere (for remote access)
host    all             all             0.0.0.0/0               md5

# Allow IPv6 connections from anywhere
host    all             all             ::/0                    md5
EOF
    echo -e "${GREEN}✓ pg_hba.conf created (allows remote access)${NC}"
else
    cat > pg_hba.conf <<'EOF'
# PostgreSQL Client Authentication Configuration File
# ===================================================

# TYPE  DATABASE        USER            ADDRESS                 METHOD

# "local" is for Unix domain socket connections only
local   all             all                                     trust

# IPv4 local connections:
host    all             all             127.0.0.1/32            md5

# IPv6 local connections:
host    all             all             ::1/128                 md5
EOF
    echo -e "${GREEN}✓ pg_hba.conf created (local access only)${NC}"
fi

# Create .env file (optional, for reference)
cat > .env.example <<EOF
# PostgreSQL Configuration
POSTGRES_USER=${PG_USER}
POSTGRES_PASSWORD=${PG_PASSWORD}
POSTGRES_DB=${PG_DB}
POSTGRES_PORT=${PG_PORT}
EOF

echo -e "${GREEN}✓ .env.example created${NC}"

echo ""
echo "===================================="
echo -e "${GREEN}Setup Complete!${NC}"
echo "===================================="
echo ""
echo "Configuration files created:"
echo "  - docker-compose.yml"
echo "  - pg_hba.conf"
echo "  - .env.example"
echo ""
echo "Next steps:"
echo "  1. Review the configuration files if needed"
echo "  2. Run: ./deploy.sh to deploy the service"
echo ""
