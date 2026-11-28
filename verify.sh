#!/bin/sh
# Check whether the JMicron JMS583 UAS quirk took effect.
# Usage: sh verify.sh
set -e
echo "=== usb-storage quirk (must contain u) ==="
cat /sys/module/usb-storage/parameters/quirks 2>/dev/null || echo "(not set)"
echo
echo "=== which driver owns the USB interface ==="
for d in uas usb-storage; do
  printf "%s: " "$d"
  found=$(ls /sys/bus/usb/drivers/$d 2>/dev/null | grep ':1.0' || true)
  if [ -n "$found" ]; then echo "$found"; else echo "none"; fi
done
echo
echo "=== kernel confirmation ==="
dmesg 2>/dev/null | grep -i "UAS is ignored" | tail -2 || echo "(no message found, try after a replug)"
echo
echo "Expected: usb-storage lists the interface, uas shows none, and the kernel says UAS is ignored."
