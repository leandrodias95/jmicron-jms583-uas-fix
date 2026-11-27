# JMicron JMS583 (152d:a583): fixing random USB disconnects on Linux

A short, reproducible write-up of a real failure and the fix that solved it.

## Symptom

A USB 3.0 external SSD enclosure with a **JMicron JMS583** bridge would disappear under sustained write load. The kernel logged I/O errors on the device, the filesystem was remounted read-only (emergency mode), and the enclosure came back with a **different device name** (`sda` became `sdc`), which broke every process holding an open file handle to it.

Typical sequence in `journalctl -k`:

```
Buffer I/O error on dev sda1, logical block 60337648, lost async page write
JBD2: I/O error when updating journal superblock for sda1-8.
EXT4-fs error (device sda1): ext4_journal_check_start:86: Detected aborted journal
usb 2-3: new SuperSpeed USB device number 16 using xhci_hcd
sd 2:0:0:0: [sdc] Attached SCSI disk
```

Note the last two lines: the device physically re-enumerated. Nothing in the software stack caused it, and nothing in the software stack could survive it.

## Root cause

The bridge was bound to the **UAS** driver (`uas`), which uses USB Attached SCSI with command queuing. The JMS583 has a long-standing incompatibility with UAS in some firmwares: under a heavy queue it stops responding and the USB stack resets the port.

The device identity:

```
idVendor=152d  idProduct=a583  (JMicron Technology Corp. / JMicron USA)
Product: External
```

## The fix

Tell the kernel to ignore the UAS interface for this specific device identifier, so the generic `usb-storage` driver (Bulk-Only Transport) claims it instead.

The kernel accepts a per-device quirk list through the `usbcore.quirks` parameter. The flag `k` means **ignore UAS**.

### Apply immediately (survives until reboot)

```bash
echo -n "152d:a583:k" | sudo tee /sys/module/usbcore/parameters/quirks
```

Then re-enumerate the device so the quirk is read at probe time. Either unplug and replug it, or rebind in software:

```bash
# find the USB path of the device, for example 2-3
lsusb -t

# force a clean re-enumeration
echo 0 | sudo tee /sys/bus/usb/devices/2-3/authorized
sleep 2
echo 1 | sudo tee /sys/bus/usb/devices/2-3/authorized
```

> Important: the quirk is read when the device is enumerated. Writing the parameter while the device is already bound to `uas` does **not** move it. Unplug and replug, or reboot.

### Apply permanently (survives reboot)

Edit `/etc/default/grub` and append the parameter to the default command line:

```
GRUB_CMDLINE_LINUX_DEFAULT="quiet splash usbcore.quirks=152d:a583:k"
```

Then regenerate the configuration:

```bash
sudo cp /etc/default/grub /etc/default/grub.bak
sudo update-grub
```

Confirm it reached the generated file:

```bash
grep -c "usbcore.quirks=152d:a583:k" /boot/grub/grub.cfg
```

A value of 3 is normal on Debian and Ubuntu (default entry plus recovery entries).

## Verify

After the reboot or the re-plug:

```bash
# the interface should be owned by usb-storage, not by uas
for d in uas usb-storage; do
  printf "%s: " "$d"
  ls /sys/bus/usb/drivers/$d 2>/dev/null | grep ':1.0' || echo none
done
```

Expected:

```
uas: none
usb-storage: 2-3:1.0
```

And:

```bash
lsusb -t | grep -A2 152d
```

should show `Driver=usb-storage` for that device.

## Recover the filesystem after a drop

If the enclosure already disconnected during a write, the filesystem needs a check before you trust it again. Unmount first.

```bash
sudo umount /media/$USER/<label>
sudo e2fsck -f -y -C 0 /dev/sdX1
```

In the case documented here, `e2fsck` recovered the journal, rewrote the block count and reported a consistent filesystem afterwards, with no file loss.

## Trade-off

This is a speed for stability trade.

| Driver | Sequential read (USB 3.0 enclosure with SATA SSD) |
| --- | --- |
| `uas` (with command queuing) | 350 to 450 MB/s |
| `usb-storage` (BOT) | 200 to 280 MB/s |

Small file operations and directory listing are unaffected in practice. Large sequential copies and anything that boots or runs from the device notice it.

If stability matters more than peak throughput, take the fix. That was the case here.

## Rollback

```bash
sudo cp /etc/default/grub.bak-<timestamp> /etc/default/grub
sudo update-grub
```

Then reboot. The device returns to `uas` on the next enumeration.

## Scope

The quirk is keyed to the **vendor and product identifier**, not to the system:

- this enclosure (152d:a583) is affected, so it uses `usb-storage`;
- any other enclosure with a different bridge keeps using `uas`, unchanged;
- another enclosure with the same JMS583 chip receives the same rule, because the identifier matches.

Nothing else is touched: no application setting, no `/etc/fstab` entry, no udev rule.

## Before you conclude it is the driver

If the disconnect persists after the quirk is confirmed active, the cause is hardware, not the driver:

- power delivery (bus-powered enclosure on a hub, or a marginal cable);
- thermal throttling or a firmware bug that resets the bridge;
- a failing SSD inside the enclosure.

Test with a sustained write and watch the kernel log:

```bash
sudo sh -c 'dd if=/dev/zero of=/media/$USER/<label>/stress.bin bs=1M count=8000 conv=fdatasync status=progress'
journalctl -k -f | grep -i "usb\|reset\|I/O error"
```

No reset during the whole write is the proof.

## References

- Linux kernel USB quirk flags: `include/linux/usb/quirks.h`
- `usbcore.quirks` module parameter documentation
- `Documentation/admin-guide/kernel-parameters.txt`

## Disclaimer

Provided as is, no warranty. Test on your own hardware before relying on it.
