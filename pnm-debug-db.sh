#!/bin/bash
set -x
exec > /tmp/pnm-debug.log 2>&1
wget -q https://raw.githubusercontent.com/mynaparrot/plugNmeet-server/main/sql_dump/install.sql -O /tmp/pnm.sql
echo wget_ok size=$(wc -c </tmp/pnm.sql)
mariadb -u root < /tmp/pnm.sql
echo import_ok
PASS=$(tr -dc A-Za-z0-9 </dev/urandom | head -c 36)
echo PASS_LEN=${#PASS}
mariadb -u root -e "CREATE DATABASE IF NOT EXISTS plugnmeet;"
echo db_ok
mariadb -u root -e "CREATE USER IF NOT EXISTS 'plugnmeet'@'localhost' IDENTIFIED BY '${PASS}';" 
echo user_ok
mariadb -u root -e "GRANT ALL PRIVILEGES ON plugnmeet.* TO 'plugnmeet'@'localhost'; FLUSH PRIVILEGES;"
echo grant_ok
echo DONE
