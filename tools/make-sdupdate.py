#!/usr/bin/env python3
# SPDX-License-Identifier: MIT (br2-jarvis)
"""Make the files for a U-Boot SD-card update of a Module LLM from a br2-jarvis .axp.

  tools/make-sdupdate.py [--kernel] [--cmdline <file>] <image.axp> <outdir>
    --kernel          also write kernel, kernel_b, dtb, dtb_b (default: rootfs only)
    --cmdline <file>  the device's /proc/cmdline; refuse if the partition table in the
                      .axp differs from the device's blkdevparts=mmcblk0:...

Writes into <outdir>: AX620E.xml, rootfs.img (and kernel*.img, dtb*.img with --kernel),
SHA256SUMS. Copy them to the top directory of the first partition (FAT) of an SD card.

How the U-Boot of the image (dianjixz/module_LLM_uboot 298bea8) uses them:
cmd/axera/setup_boot/setup_boot.c enters the SD update when an SD card is present and the
env variable sdupdate is unset or "retry". cmd/axera/update/axera_update.c reads the
<Partitions> table of AX620E.xml and writes every partition that has a file named
<partition>.img (spl, uboot, uboot_b: <partition>.bin); partitions without a file are left
as they are. Sparse images are written as sparse. Then sdupdate=finish is saved and the
board reboots; the card is ignored from then on while sdupdate stays "finish".

The boot chain (spl, ddrinit, atf, uboot, optee, logo, env) is never written by this tool:
without the download button there is no way back if one of them goes wrong.
"""
import argparse
import hashlib
import os
import re
import sys
import zipfile

XML_IN_AXP = "AX630C_emmc_arm64_k419.xml"
SPARSE_MAGIC = b"\x3a\xff\x26\xed"
UNITS = {"0": 1024 * 1024, "1": 512 * 1024, "2": 1024}
# partition -> file in the .axp (as in the ImgList of the .axp's XML)
ROOTFS = {"rootfs": "rootfs_sparse.ext4"}
KERNEL = {
    "kernel": "boot_signed.bin",
    "kernel_b": "boot_signed.bin",
    "dtb": "AX630C_emmc_arm64_k419_signed.dtb",
    "dtb_b": "AX630C_emmc_arm64_k419_signed.dtb",
}


def die(msg):
    print("make-sdupdate: " + msg, file=sys.stderr)
    sys.exit(1)


def partitions(xml):
    """(name, size in bytes) in order, parsed like U-Boot's get_part_info_rawdata()."""
    m = re.search(r"<Partitions\b[^>]*\bunit=\"(\d)\"[^>]*>(.*?)</Partitions>", xml, re.S)
    if not m or m.group(1) not in UNITS:
        die("no <Partitions unit=...> table in the XML")
    unit = UNITS[m.group(1)]
    parts = []
    for p in re.finditer(r"<Partition\b([^>]*)/?>", m.group(2)):
        attrs = dict(re.findall(r"(\w+)=\"([^\"]*)\"", p.group(1)))
        if "id" not in attrs or "size" not in attrs:
            die("partition without id or size: " + p.group(0))
        if attrs["size"].lower() == "0xffffffff":
            die("auto-size partition %s is not handled" % attrs["id"])
        parts.append((attrs["id"], int(attrs["size"], 0) * unit))
    if not parts:
        die("empty partition table")
    return parts


def kib_list(parts):
    return ",".join("%dK(%s)" % (size // 1024, name) for name, size in parts)


def device_parts(cmdline):
    m = re.search(r"blkdevparts=mmcblk0:(\S+)", cmdline)
    if not m:
        die("no blkdevparts=mmcblk0: in the cmdline file")
    parts = []
    for item in m.group(1).split(","):
        mm = re.fullmatch(r"(\d+)([KM])\(([^)]+)\)", item)
        if not mm:
            die("cannot read partition %r in the cmdline" % item)
        size = int(mm.group(1)) * (1024 if mm.group(2) == "K" else 1024 * 1024)
        parts.append((mm.group(3), size))
    return parts


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--kernel", action="store_true")
    ap.add_argument("--cmdline")
    ap.add_argument("axp")
    ap.add_argument("outdir")
    a = ap.parse_args()

    with zipfile.ZipFile(a.axp) as z:
        names = set(z.namelist())
        if XML_IN_AXP not in names:
            die("%s not in %s" % (XML_IN_AXP, a.axp))
        xml = z.read(XML_IN_AXP).decode("utf-8")
        parts = dict(partitions(xml))
        print("partition table: " + kib_list(partitions(xml)))

        if a.cmdline:
            with open(a.cmdline) as f:
                dev = device_parts(f.read())
            if dev != partitions(xml):
                die("partition table differs from the device:\n  device: %s\n  image:  %s"
                    % (kib_list(dev), kib_list(partitions(xml))))
            print("partition table matches the device")

        wanted = dict(ROOTFS)
        if a.kernel:
            wanted.update(KERNEL)

        os.makedirs(a.outdir, exist_ok=True)
        if os.listdir(a.outdir):
            die("%s is not empty" % a.outdir)

        sums = []
        out = os.path.join(a.outdir, "AX620E.xml")
        with open(out, "w", encoding="utf-8") as f:
            f.write(xml)
        sums.append(("AX620E.xml", hashlib.sha256(xml.encode("utf-8")).hexdigest()))

        for part, src in wanted.items():
            if part not in parts:
                die("partition %s not in the table" % part)
            if src not in names:
                die("%s not in %s" % (src, a.axp))
            dst = part + ".img"
            h = hashlib.sha256()
            size = 0
            with z.open(src) as fi, open(os.path.join(a.outdir, dst), "wb") as fo:
                head = fi.read(4)
                if part == "rootfs" and head != SPARSE_MAGIC:
                    die("%s is not an Android sparse image" % src)
                for chunk in iter(lambda: fi.read(1 << 20), b""):
                    head += chunk
                    h.update(head)
                    fo.write(head)
                    size += len(head)
                    head = b""
                if head:
                    h.update(head)
                    fo.write(head)
                    size += len(head)
            if size > parts[part]:
                die("%s (%d bytes) is larger than partition %s (%d bytes)"
                    % (src, size, part, parts[part]))
            sums.append((dst, h.hexdigest()))
            print("%-12s <- %s (%d bytes)" % (dst, src, size))

    with open(os.path.join(a.outdir, "SHA256SUMS"), "w") as f:
        for name, digest in sums:
            f.write("%s  %s\n" % (digest, name))
    print("done: copy the files of %s to the top of the SD card's first (FAT) partition"
          % a.outdir)


if __name__ == "__main__":
    main()
