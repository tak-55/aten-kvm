#!/bin/sh
# Installs cv211-usbhelper as a socket-activated launchd daemon (run as root, once).
# Usage: install-helper.sh <usbhelper-binary> <plist>   |   install-helper.sh --uninstall
set -e
L=io.github.tak-55.cv211.usbhelper
for old in io.github.tak-55.cv211.bridge $L; do  # also remove the earlier prototype
  launchctl bootout system/$old 2>/dev/null || true
  rm -f /Library/PrivilegedHelperTools/$old /Library/LaunchDaemons/$old.plist
done
[ "$1" = "--uninstall" ] && exit 0
install -d -m 755 /Library/PrivilegedHelperTools
install -m 755 -o root -g wheel "$1" /Library/PrivilegedHelperTools/$L
install -m 644 -o root -g wheel "$2" /Library/LaunchDaemons/$L.plist
launchctl bootstrap system /Library/LaunchDaemons/$L.plist
