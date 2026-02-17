#!/bin/bash

# 数据库管理脚本
# 用于创建和删除数据库

set -e

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# 打印带颜色的消息
print_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

print_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

# 检查 PostgreSQL 是否运行
check_postgres() {
    if ! pg_isready -q; then
        print_error "PostgreSQL 服务未运行"
        exit 1
    fi
}

# 列出所有数据库
list_databases() {
    print_info "当前数据库列表："
    psql -U postgres -c "\l" 2>/dev/null || {
        print_error "无法列出数据库"
        return 1
    }
}

# 创建数据库
create_database() {
    echo ""
    read -p "请输入要创建的数据库名称: " dbname
    
    if [ -z "$dbname" ]; then
        print_error "数据库名称不能为空"
        return 1
    fi
    
    # 检查数据库是否已存在
    if psql -U postgres -lqt | cut -d \| -f 1 | grep -qw "$dbname"; then
        print_warning "数据库 '$dbname' 已存在"
        return 1
    fi
    
    read -p "请输入数据库所有者 (默认: postgres): " owner
    owner=${owner:-postgres}
    
    read -p "请输入字符编码 (默认: UTF8): " encoding
    encoding=${encoding:-UTF8}
    
    print_info "正在创建数据库 '$dbname'..."
    
    if psql -U postgres -c "CREATE DATABASE $dbname OWNER $owner ENCODING '$encoding';" 2>/dev/null; then
        print_success "数据库 '$dbname' 创建成功"
    else
        print_error "数据库创建失败"
        return 1
    fi
}

# 删除数据库
delete_database() {
    echo ""
    list_databases
    echo ""
    read -p "请输入要删除的数据库名称: " dbname
    
    if [ -z "$dbname" ]; then
        print_error "数据库名称不能为空"
        return 1
    fi
    
    # 检查是否是系统数据库
    if [[ "$dbname" == "postgres" || "$dbname" == "template0" || "$dbname" == "template1" ]]; then
        print_error "不能删除系统数据库 '$dbname'"
        return 1
    fi
    
    # 检查数据库是否存在
    if ! psql -U postgres -lqt | cut -d \| -f 1 | grep -qw "$dbname"; then
        print_error "数据库 '$dbname' 不存在"
        return 1
    fi
    
    print_warning "警告: 此操作将永久删除数据库 '$dbname' 及其所有数据!"
    read -p "确认删除? (yes/no): " confirm
    
    if [ "$confirm" != "yes" ]; then
        print_info "操作已取消"
        return 0
    fi
    
    print_info "正在删除数据库 '$dbname'..."
    
    # 断开所有连接
    psql -U postgres -c "SELECT pg_terminate_backend(pg_stat_activity.pid) FROM pg_stat_activity WHERE pg_stat_activity.datname = '$dbname' AND pid <> pg_backend_pid();" 2>/dev/null
    
    if psql -U postgres -c "DROP DATABASE $dbname;" 2>/dev/null; then
        print_success "数据库 '$dbname' 删除成功"
    else
        print_error "数据库删除失败"
        return 1
    fi
}

# 显示主菜单
show_menu() {
    echo ""
    echo "=================================="
    echo "      PostgreSQL 数据库管理"
    echo "=================================="
    echo "1. 列出所有数据库"
    echo "2. 创建数据库"
    echo "3. 删除数据库"
    echo "4. 退出"
    echo "=================================="
    echo ""
}

# 主函数
main() {
    print_info "检查 PostgreSQL 服务状态..."
    check_postgres
    print_success "PostgreSQL 服务正常运行"
    
    while true; do
        show_menu
        read -p "请选择操作 (1-4): " choice
        
        case $choice in
            1)
                list_databases
                ;;
            2)
                create_database
                ;;
            3)
                delete_database
                ;;
            4)
                print_info "退出程序"
                exit 0
                ;;
            *)
                print_error "无效的选项，请重新选择"
                ;;
        esac
        
        echo ""
        read -p "按 Enter 键继续..."
    done
}

# 运行主函数
main