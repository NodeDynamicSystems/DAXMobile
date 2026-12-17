#!/bin/sh
# Usage (as root): sh install-linux.sh https://your-gateway sentry_KEY
set -e
[ "$(id -u)" = 0 ] || { echo "Run as root"; exit 1; }
[ -n "$2" ] || { echo "Usage: sh install-linux.sh GATEWAY_URL SENTRY_KEY"; exit 1; }
install -m 0755 "$(dirname "$0")/dax_sentry.py" /usr/local/bin/dax_sentry.py
umask 077
printf 'GATEWAY=%s\nKEY=%s\n' "$1" "$2" > /etc/dax-sentry.conf
install -m 0644 "$(dirname "$0")/dax-sentry.service" /etc/systemd/system/dax-sentry.service
systemctl daemon-reload
systemctl enable --now dax-sentry
echo "DAX Sentry is running. Check with: systemctl status dax-sentry"
