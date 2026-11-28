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

Note the last two lines: the device physically re-enumerated. Nothing in the software stack caused it, and nothing in the software stack can survive it.

## Root cause

The bridge was bound to the **UAS** driver (`uas`), which uses USB Attached SCSI with command queuing. The JMS583 has a long-standing incompatibility with UAS in some firmwares: under a heavy queue it stops responding and the USB stack resets the port.

The device identity:

```
idVendor=152d  idProduct=a583  (JMicron Technology Corp.)
Product: External
```

## The fix

Tell the kernel to **ignore the UAS interface for this device**, so the generic `usb-storage` driver (Bulk-Only Transport) claims it instead.

There are two parameters in the kernel, and mixing them up is the most common mistake:

| Parameter | What it controls | Flag for "ignore UAS"? |
| --- | --- | --- |
| `usb-storage.quirks=VID:PID:flags` | quirks **of the usb-storage driver**, flags `a` to `z` | **`u` = IGNORE_UAS** |
| `usbcore.quirks=VID:PID:flags` | quirks of the **USB core**, flags `a` to `r` only | **does not exist** |

So the correct flag is `u` **on `usb-storage.quirks`**, not on `usbcore.quirks`. Using `usbcore.quirks=...:k` does something else entirely (`k` means "disable link power management"), and the drive stays on UAS.

### Apply immediately (until reboot)

```bash
echo -n "152d:a583:u" | sudo tee /sys/module/usb-storage/parameters/quirks
```

The quirk is read when the device is probed, so the device must be re-enumerated. Either unplug and replug it, or rebind in software:

```bash
# find the USB path of the device, for example 2-3
lsusb -t

# release the uas driver and re-enumerate
IF=$(ls /sys/bus/usb/drivers/uas | grep ':1.0')
[ -n "$IF" ] && echo -n "$IF" | sudo tee /sys/bus/usb/drivers/uas/unbind

echo 0 | sudo tee /sys/bus/usb/devices/2-3/authorized
sleep 2
echo 1 | sudo tee /sys/bus/usb/devices/2-3/authorized
```

The kernel then logs:

```
usb 2-3: UAS is ignored for this device, using usb-storage instead
```

### Apply permanently (survives reboot)

Edit `/etc/default/grub` and append to the default command line:

```
GRUB_CMDLINE_LINUX_DEFAULT="quiet splash usb-storage.quirks=152d:a583:u"
```

Then:

```bash
sudo cp /etc/default/grub /etc/default/grub.bak
sudo update-grub
grep -c "usb-storage.quirks=152d:a583:u" /boot/grub/grub.cfg
```

A value of 3 is normal on Debian and Ubuntu (default entry plus recovery entries).

Optional, for flaky enclosures that also drop on link power management, add the USB core flag `k` in a separate parameter:

```
usbcore.quirks=152d:a583:k
```

That one disables LPM. It does **not** turn off UAS.

## Verify

After the reboot or the re-plug:

```bash
# who owns the interface
for d in uas usb-storage; do
  printf "%s: " "$d"
  ls /sys/bus/usb/drivers/$d 2>/dev/null | grep ':1.0' || echo none
done

# what the kernel decided
dmesg | grep -i "UAS is ignored"
```

Expected:

```
uas: none
usb-storage: 2-3:1.0
```

## Recover the filesystem after a drop

If the enclosure already disconnected during a write, the filesystem needs a check before you trust it again. Unmount first.

```bash
sudo umount /media/$USER/<label>
sudo e2fsck -f -y -C 0 /dev/sdX1
```

In the case documented here, `e2fsck` recovered the journal and left the filesystem consistent, with no file loss.

## Trade-off

This is speed for stability.

| Driver | Sequential write (USB 3.0 enclosure with SATA SSD) |
| --- | --- |
| `uas` (command queuing) | up to 450 MB/s |
| `usb-storage` (BOT) | 200 to 400 MB/s |

Small file operations and directory listing are unaffected in practice. Large sequential copies and anything that boots or runs from the device notice it.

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

If the disconnect persists after the quirk is confirmed active, the cause is hardware:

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

- `Documentation/admin-guide/kernel-parameters.txt`, entries `usb-storage.quirks` and `usbcore.quirks`
- `drivers/usb/storage/usual-tables.c`, the `usb_stor_quirks` table, where `u` maps to `US_FL_IGNORE_UAS`
- `include/linux/usb/quirks.h`, the flags accepted by `usbcore.quirks`

## Disclaimer

Provided as is, no warranty. Test on your own hardware before relying on it.
