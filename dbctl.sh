#!/usr/bin/env bash
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

# ─── Colors ───────────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# ─── Config ──────────────────────────────────────────────────────────
CONFIG_FILE="${SCRIPT_DIR}/config.yaml"

# ─── Helpers ─────────────────────────────────────────────────────────
print_info()    { echo -e "${BLUE}[INFO]${NC}    $1"; }
print_success() { echo -e "${GREEN}[SUCCESS]${NC} $1"; }
print_error()   { echo -e "${RED}[ERROR]${NC}   $1"; }
print_warning() { echo -e "${YELLOW}[WARNING]${NC} $1"; }

# ─── Read config.yaml ───────────────────────────────────────────────
load_config() {
    if [ ! -f "$CONFIG_FILE" ]; then
        print_error "config.yaml not found at: ${CONFIG_FILE}"
        echo "  Please run deploy.sh first to generate it."
        exit 1
    fi

    PG_USER=$(grep '^\s*user:' "$CONFIG_FILE" | head -1 | sed 's/.*: *"\{0,1\}\([^"]*\)"\{0,1\}/\1/')
    PG_PASSWORD=$(grep '^\s*password:' "$CONFIG_FILE" | head -1 | sed 's/.*: *"\{0,1\}\([^"]*\)"\{0,1\}/\1/')
    PG_DB=$(grep '^\s*database:' "$CONFIG_FILE" | head -1 | sed 's/.*: *"\{0,1\}\([^"]*\)"\{0,1\}/\1/')

    if [ -z "$PG_USER" ] || [ -z "$PG_PASSWORD" ] || [ -z "$PG_DB" ]; then
        print_error "Failed to parse config.yaml — missing user, password, or database."
        exit 1
    fi
}

# ─── Execute SQL via docker compose ─────────────────────────────────
run_sql() {
    local sql="$1"
    docker compose exec -T postgres psql -U "$PG_USER" -d "$PG_DB" -tAc "$sql" 2>&1
}

# Run SQL that needs to be outside a transaction (CREATE/DROP/ALTER DATABASE)
run_sql_no_tx() {
    local sql="$1"
    docker compose exec -T postgres psql -U "$PG_USER" -d "$PG_DB" -tAc "$sql" 2>&1
}

# ─── Checks ─────────────────────────────────────────────────────────
SYSTEM_DBS="postgres template0 template1"

is_system_db() {
    local name="$1"
    for sdb in $SYSTEM_DBS; do
        [ "$name" = "$sdb" ] && return 0
    done
    return 1
}

is_protected_db() {
    local name="$1"
    if is_system_db "$name"; then
        return 0
    fi
    # Also protect the default database from config
    [ "$name" = "$PG_DB" ] && return 0
    return 1
}

check_container_running() {
    if ! docker compose ps --format json 2>/dev/null | grep -q "postgres"; then
        print_error "PostgreSQL container is not running."
        echo "  Run: docker compose up -d"
        exit 1
    fi
}

validate_db_name() {
    local name="$1"
    # PostgreSQL identifier: start with letter or underscore, then alphanumeric/underscore, max 63 chars
    if [[ ! "$name" =~ ^[a-zA-Z_][a-zA-Z0-9_]{0,62}$ ]]; then
        print_error "Invalid database name '${name}'."
        echo "  Must start with a letter or underscore, contain only letters, digits, underscores, and be at most 63 characters."
        return 1
    fi
    return 0
}

# ─── Terminate connections to a database ─────────────────────────────
terminate_connections() {
    local dbname="$1"
    run_sql "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '${dbname}' AND pid <> pg_backend_pid();" >/dev/null 2>&1 || true
}

# ─── List Databases ─────────────────────────────────────────────────
list_databases() {
    echo ""
    echo -e "${BOLD}Current databases:${NC}"
    echo "──────────────────────────────────────────────────────"
    printf "  ${BOLD}%-30s %10s  %s${NC}\n" "NAME" "SIZE" "OWNER"
    echo "──────────────────────────────────────────────────────"

    local result
    result=$(run_sql "SELECT datname, pg_size_pretty(pg_database_size(datname)), datdba::regrole FROM pg_database WHERE datistemplate = false ORDER BY datname;")

    if [ -z "$result" ]; then
        echo "  (no databases found)"
    else
        while IFS='|' read -r name size owner; do
            local marker=""
            if is_system_db "$name"; then
                marker=" ${YELLOW}(system)${NC}"
            elif [ "$name" = "$PG_DB" ]; then
                marker=" ${CYAN}(default)${NC}"
            fi
            printf "  %-30s %10s  %s${marker}\n" "$name" "$size" "$owner"
        done <<< "$result"
    fi
    echo "──────────────────────────────────────────────────────"
    echo ""
}

# ─── Add Database ────────────────────────────────────────────────────
action_add() {
    echo ""
    echo -e "${BOLD}── Create New Database ──${NC}"
    echo ""

    read -rp "  Database name: " new_name
    if [ -z "$new_name" ]; then
        print_error "Database name cannot be empty."
        return 1
    fi
    validate_db_name "$new_name" || return 1

    # Check if already exists
    local exists
    exists=$(run_sql "SELECT 1 FROM pg_database WHERE datname = '${new_name}';")
    if [ "$exists" = "1" ]; then
        print_warning "Database '${new_name}' already exists."
        return 1
    fi

    read -rp "  Owner [default: ${PG_USER}]: " owner
    owner=${owner:-$PG_USER}

    read -rp "  Encoding [default: UTF8]: " encoding
    encoding=${encoding:-UTF8}

    echo ""
    print_info "Creating database '${new_name}' (owner=${owner}, encoding=${encoding})..."

    local output
    output=$(run_sql_no_tx "CREATE DATABASE \"${new_name}\" OWNER \"${owner}\" ENCODING '${encoding}';")

    if echo "$output" | grep -qi "error\|fatal"; then
        print_error "Failed to create database."
        echo "  $output"
        return 1
    fi

    print_success "Database '${new_name}' created successfully."
    list_databases
}

# ─── Delete Database ─────────────────────────────────────────────────
action_delete() {
    echo ""
    echo -e "${BOLD}── Delete Database ──${NC}"
    list_databases

    read -rp "  Database name to delete: " del_name
    if [ -z "$del_name" ]; then
        print_error "Database name cannot be empty."
        return 1
    fi

    # Protection
    if is_protected_db "$del_name"; then
        print_error "Cannot delete protected database '${del_name}'."
        [ "$del_name" = "$PG_DB" ] && echo "  This is the default database configured in config.yaml."
        is_system_db "$del_name" && echo "  This is a PostgreSQL system database."
        return 1
    fi

    # Check existence
    local exists
    exists=$(run_sql "SELECT 1 FROM pg_database WHERE datname = '${del_name}';")
    if [ "$exists" != "1" ]; then
        print_error "Database '${del_name}' does not exist."
        return 1
    fi

    echo ""
    print_warning "This will permanently delete database '${del_name}' and ALL its data!"
    read -rp "  Type the database name again to confirm: " confirm_name
    if [ "$confirm_name" != "$del_name" ]; then
        print_info "Names do not match. Operation cancelled."
        return 0
    fi

    print_info "Terminating active connections to '${del_name}'..."
    terminate_connections "$del_name"

    print_info "Dropping database '${del_name}'..."
    local output
    output=$(run_sql_no_tx "DROP DATABASE \"${del_name}\";")

    if echo "$output" | grep -qi "error\|fatal"; then
        print_error "Failed to delete database."
        echo "  $output"
        return 1
    fi

    print_success "Database '${del_name}' deleted successfully."
    list_databases
}

# ─── Rename Database ─────────────────────────────────────────────────
action_rename() {
    echo ""
    echo -e "${BOLD}── Rename Database ──${NC}"
    list_databases

    read -rp "  Current database name: " old_name
    if [ -z "$old_name" ]; then
        print_error "Database name cannot be empty."
        return 1
    fi

    # Protection
    if is_protected_db "$old_name"; then
        print_error "Cannot rename protected database '${old_name}'."
        [ "$old_name" = "$PG_DB" ] && echo "  This is the default database configured in config.yaml."
        is_system_db "$old_name" && echo "  This is a PostgreSQL system database."
        return 1
    fi

    # Check existence
    local exists
    exists=$(run_sql "SELECT 1 FROM pg_database WHERE datname = '${old_name}';")
    if [ "$exists" != "1" ]; then
        print_error "Database '${old_name}' does not exist."
        return 1
    fi

    read -rp "  New database name: " new_name
    if [ -z "$new_name" ]; then
        print_error "New name cannot be empty."
        return 1
    fi
    validate_db_name "$new_name" || return 1

    # Check if new name already taken
    local target_exists
    target_exists=$(run_sql "SELECT 1 FROM pg_database WHERE datname = '${new_name}';")
    if [ "$target_exists" = "1" ]; then
        print_error "Database '${new_name}' already exists. Choose a different name."
        return 1
    fi

    echo ""
    print_info "Renaming '${old_name}' → '${new_name}'..."
    print_info "Terminating active connections to '${old_name}'..."
    terminate_connections "$old_name"

    local output
    output=$(run_sql_no_tx "ALTER DATABASE \"${old_name}\" RENAME TO \"${new_name}\";")

    if echo "$output" | grep -qi "error\|fatal"; then
        print_error "Failed to rename database."
        echo "  $output"
        return 1
    fi

    print_success "Database renamed: '${old_name}' → '${new_name}'."
    list_databases
}

# ─── Menu ────────────────────────────────────────────────────────────
show_menu() {
    echo ""
    echo -e "${BOLD}════════════════════════════════════${NC}"
    echo -e "${BOLD}   PostgreSQL Database Manager${NC}"
    echo -e "${BOLD}════════════════════════════════════${NC}"
    echo -e "  Connected as: ${CYAN}${PG_USER}${NC}"
    echo ""
    echo "  1) List databases"
    echo "  2) Add database"
    echo "  3) Delete database"
    echo "  4) Rename database"
    echo "  0) Exit"
    echo -e "${BOLD}════════════════════════════════════${NC}"
    echo ""
}

# ─── Main ────────────────────────────────────────────────────────────
main() {
    load_config
    check_container_running

    # Support direct command: ./dbctl.sh add|delete|rename
    if [ $# -gt 0 ]; then
        case "$1" in
            add|create)   action_add    ;;
            delete|drop)  action_delete ;;
            rename)       action_rename ;;
            list|ls)      list_databases ;;
            *)
                echo "Usage: $0 [add|delete|rename|list]"
                exit 1
                ;;
        esac
        exit 0
    fi

    # Interactive mode
    while true; do
        show_menu
        read -rp "  Choose an option [0-4]: " choice

        case $choice in
            1) list_databases   ;;
            2) action_add       ;;
            3) action_delete    ;;
            4) action_rename    ;;
            0)
                echo ""
                print_info "Bye!"
                exit 0
                ;;
            *)
                print_error "Invalid option. Please enter 0-4."
                ;;
        esac

        echo ""
        read -rp "  Press Enter to continue..." _
    done
}

main "$@"