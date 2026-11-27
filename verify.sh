#!/bin/sh
# Check whether the JMicron JMS583 quirk took effect.
# Usage: sh verify.sh
set -e
echo "=== quirk parameter ==="
cat /sys/module/usbcore/parameters/quirks 2>/dev/null || echo "(not set)"
echo
echo "=== which driver owns the USB interface ==="
for d in uas usb-storage; do
  printf "%s: " "$d"
  found=$(ls /sys/bus/usb/drivers/$d 2>/dev/null | grep ':1.0' || true)
  if [ -n "$found" ]; then echo "$found"; else echo "none"; fi
done
echo
echo "=== device tree ==="
lsusb -t | grep -B1 -A2 "152d" || lsusb -t | grep -i "Driver=usb-storage"
echo
echo "Expected after the fix: uas none, usb-storage lists the interface."
