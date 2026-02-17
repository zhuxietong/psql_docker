#!/usr/bin/env bash
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

echo "===================================="
echo "PostgreSQL Docker Service Deployer"
echo "===================================="
echo ""

# Step 0: Auto-detect host IP
echo "Detecting server IP address..."
HOST_IP=$(curl -s ifconfig.me || curl -s icanhazip.com || curl -s ipinfo.io/ip || hostname -I | awk '{print $1}' || echo "localhost")
echo -e "${GREEN}Detected IP: ${HOST_IP}${NC}"
echo ""

# Step 0.5: Check if docker-compose.yml exists
if [ ! -f "docker-compose.yml" ]; then
    echo -e "${YELLOW}docker-compose.yml not found!${NC}"
    echo "Running setup first..."
    echo ""
    
    if [ -f "setup.sh" ]; then
        chmod +x setup.sh
        ./setup.sh
        echo ""
        echo "Setup completed. Continuing with deployment..."
        echo ""
    else
        echo -e "${RED}Error: setup.sh not found!${NC}"
        echo "Please create docker-compose.yml manually or restore setup.sh"
        exit 1
    fi
fi

# Step 0.6: Check if configuration changed (requires full cleanup)
if docker compose ps --format json 2>/dev/null | grep -q "postgres"; then
    # Get current running config
    RUNNING_USER=$(docker compose exec -T postgres printenv POSTGRES_USER 2>/dev/null || echo "")
    RUNNING_PASSWORD=$(docker compose exec -T postgres printenv POSTGRES_PASSWORD 2>/dev/null || echo "")
    RUNNING_DB=$(docker compose exec -T postgres printenv POSTGRES_DB 2>/dev/null || echo "")
    
    # Get new config from docker-compose.yml
    NEW_USER=$(grep POSTGRES_USER docker-compose.yml | awk -F'"' '{print $2}')
    NEW_PASSWORD=$(grep POSTGRES_PASSWORD docker-compose.yml | awk -F'"' '{print $2}')
    NEW_DB=$(grep POSTGRES_DB docker-compose.yml | awk -F'"' '{print $2}')
    
    # Check if any configuration changed
    if [ "$RUNNING_USER" != "$NEW_USER" ] || [ "$RUNNING_PASSWORD" != "$NEW_PASSWORD" ] || [ "$RUNNING_DB" != "$NEW_DB" ]; then
        echo -e "${YELLOW}Configuration change detected!${NC}"
        echo ""
        echo "Current:  User=$RUNNING_USER, Password=***, Database=$RUNNING_DB"
        echo "New:      User=$NEW_USER, Password=***, Database=$NEW_DB"
        echo ""
        echo -e "${YELLOW}WARNING: Changing configuration requires removing existing data volume!${NC}"
        echo "This will delete all existing data in the database."
        echo ""
        read -p "Do you want to continue and remove all data? [y/N]: " confirm_cleanup
        
        if [[ "$confirm_cleanup" =~ ^[Yy]$ ]]; then
            echo ""
            echo "Removing containers and data volumes..."
            docker compose down -v 2>/dev/null || true
            echo -e "${GREEN}Complete cleanup done.${NC}"
            echo ""
        else
            echo "Deployment cancelled."
            exit 0
        fi
    fi
fi

# Step 1: Check if port 5432 is in use
echo "[1/6] Checking port 5432..."
if ss -tlnp 2>/dev/null | grep -q :5432 || netstat -tlnp 2>/dev/null | grep -q :5432; then
    echo -e "${YELLOW}Warning: Port 5432 is already in use!${NC}"
    echo ""
    echo "Port 5432 is occupied by:"
    ss -tlnp 2>/dev/null | grep :5432 || netstat -tlnp 2>/dev/null | grep :5432 || echo "Unknown process"
    echo ""
    echo "Options:"
    echo "  1) Stop the existing PostgreSQL service (systemd)"
    echo "  2) Use a different port for Docker (e.g., 5433)"
    echo "  3) Cancel deployment"
    echo ""
    read -p "Enter your choice [1/2/3]: " choice
    
    case $choice in
        1)
            echo "Stopping system PostgreSQL service..."
            sudo systemctl stop postgresql || true
            sudo systemctl disable postgresql || true
            echo -e "${GREEN}System PostgreSQL stopped.${NC}"
            ;;
        2)
            echo "Changing Docker Postgres port to 5433..."
            sed -i 's/"5432:5432"/"5433:5432"/' docker-compose.yml
            echo -e "${GREEN}Port changed to 5433.${NC}"
            ;;
        3)
            echo "Deployment cancelled."
            exit 0
            ;;
        *)
            echo -e "${RED}Invalid choice. Exiting.${NC}"
            exit 1
            ;;
    esac
    echo ""
fi

# Step 2: Clean up old containers (without removing volumes if not needed)
echo "[2/6] Cleaning up old containers..."
docker compose down --remove-orphans 2>/dev/null || true
echo "Cleanup complete."
echo ""

# Step 3: Pull latest image
echo "[3/6] Pulling Postgres image..."
docker compose pull
echo ""

# Step 4: Start service
echo "[4/6] Starting Postgres server..."
docker compose up -d
echo ""

# Step 5: Wait for database
echo "[5/6] Waiting for database to be ready..."
for i in {1..30}; do
    if docker compose exec -T postgres pg_isready -U root -d base >/dev/null 2>&1; then
        echo -e "${GREEN}Database is ready!${NC}"
        break
    fi
    echo -n "."
    sleep 1
done
echo ""
echo ""

# Step 6: Show status
echo "[6/6] Service status:"
docker compose ps
echo ""

# Get actual exposed port
EXPOSED_PORT=$(docker compose port postgres 5432 2>/dev/null | cut -d: -f2 || echo "5432")

# Get database credentials from docker-compose.yml
PG_USER=$(grep POSTGRES_USER docker-compose.yml | awk -F'"' '{print $2}' || echo "root")
PG_PASSWORD=$(grep POSTGRES_PASSWORD docker-compose.yml | awk -F'"' '{print $2}' || echo "ZHUye1122")
PG_DB=$(grep POSTGRES_DB docker-compose.yml | awk -F'"' '{print $2}' || echo "base")

# Write connection info to config.yaml
CONFIG_FILE="${SCRIPT_DIR}/config.yaml"
cat > "$CONFIG_FILE" <<EOF
# PostgreSQL Connection Configuration
# Generated by deploy.sh on $(date '+%Y-%m-%d %H:%M:%S')

postgresql:
  host: "${HOST_IP}"
  port: ${EXPOSED_PORT}
  user: "${PG_USER}"
  password: "${PG_PASSWORD}"
  database: "${PG_DB}"
  dsn: "postgresql://${PG_USER}:${PG_PASSWORD}@${HOST_IP}:${EXPOSED_PORT}/${PG_DB}"
EOF

echo -e "${GREEN}✓ config.yaml created${NC}"
echo ""

cat <<EOF
====================================
${GREEN}PostgreSQL Server Deployed!${NC}
====================================

Connection Info:
  Host: ${HOST_IP}
  Port: ${EXPOSED_PORT}
  User: ${PG_USER}
  Database: ${PG_DB}
  Password: ${PG_PASSWORD}

Config file: ${CONFIG_FILE}

Local test:
  docker compose exec postgres psql -U ${PG_USER} -d ${PG_DB} -c "SELECT version();"

Remote connection from other computers:
  PGPASSWORD=${PG_PASSWORD} psql -h ${HOST_IP} -p ${EXPOSED_PORT} -U ${PG_USER} -d ${PG_DB}

Useful commands:
  View logs:     docker compose logs -f
  Stop service:  docker compose down
  Restart:       docker compose restart
  Remove all:    docker compose down -v

EOF