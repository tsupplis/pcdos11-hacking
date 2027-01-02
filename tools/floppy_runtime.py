#!/usr/bin/env python3
"""Exercise DOS 1.x FORMAT and SYS under the repository's PCE machines."""

import argparse
import os
from pathlib import Path
import re
import select
import struct
import subprocess
import tempfile
import time
from contextlib import contextmanager

ROOT = Path(__file__).resolve().parents[1]
FLAVORS = {
    "pcdos": ("ibm", "IBMBIO  COM", "IBMDOS  COM"),
    "msdos": ("ms", "IO      SYS", "MSDOS   SYS"),
}


class Monitor:
    def __init__(self, process, work):
        self.process = process
        self.work = work
        self.response()

    def response(self, ran=False):
        """Read up to the monitor prompt. After a run PCE first prints the
        registers under a line that also starts with "-", so that reply is
        complete only once it holds them."""
        data = bytearray()
        end = time.monotonic() + 15
        while not (data.endswith(b"\n-") and (not ran or b"CS=" in data)):
            stream = self.process.stdout
            if not select.select([stream], [], [], max(0, end - time.monotonic()))[0]:
                raise RuntimeError(f"PCE monitor timeout: {data[-500:]!r}")
            chunk = os.read(stream.fileno(), 8192)
            if not chunk:
                raise RuntimeError(f"PCE exited: {data[-500:]!r}")
            data.extend(chunk)
        return data.decode(errors="replace")

    def cmd(self, command):
        self.process.stdin.write((command + "\n").encode())
        self.process.stdin.flush()
        reply = self.response(ran=command.startswith("c "))
        # PCE ignores a key name it does not know, so the case would not run.
        if "unknown key" in reply:
            raise RuntimeError(f"PCE does not know the key in {command!r}")
        return reply

    def wait(self, needle, limit=45):
        end = time.monotonic() + limit
        while time.monotonic() < end:
            self.cmd("c 100000")
            self.cmd("save screen.bin bin b800:0 fa0")
            chars = (self.work / "screen.bin").read_bytes()[::2].decode("cp437")
            screen = "\n".join(
                chars[i : i + 80].rstrip() for i in range(0, 2000, 80)
            ).strip()
            if needle in screen:
                return screen
        raise RuntimeError(f"Timeout waiting for {needle!r}:\n{screen}")

    def type(self, chars):
        # Append at the BIOS tail. The interrupted ROM may already hold its
        # current head in BX, so moving the head could silently skip a key.
        for start in range(0, len(chars), 14):
            deadline = time.monotonic() + 10
            while True:
                self.cmd("save queue.bin bin 40:1a 4")
                head, tail = struct.unpack(
                    "<HH", (self.work / "queue.bin").read_bytes()
                )
                if head == tail:
                    break
                if time.monotonic() > deadline:
                    raise RuntimeError("BIOS keyboard queue did not drain")
                self.cmd("c 10000")
            assert 0x1E <= tail <= 0x3C and tail % 2 == 0
            for char in chars[start : start + 14]:
                self.cmd(f"e 40:{tail:x} {ord(char):02x} 00")
                tail = 0x1E if tail == 0x3C else tail + 2
            self.cmd(f"e 40:1c {tail:02x} 00")
            self.cmd("c 20000")


@contextmanager
def machine(work, flavor, source, target=None, single=False):
    cfg = (ROOT / (flavor + ".cfg")).read_text().split("\ndisk {", 1)[0]
    cfg = cfg.replace('path = "."', f'path = "{ROOT}"')
    if single:
        cfg = re.sub(r"floppy_disk_drives = \d+", "floppy_disk_drives = 1", cfg)
        cfg = re.sub(r"^\s*drive1\s*=.*$", "", cfg, flags=re.M)
    for drive, image in enumerate([source] + ([target] if target else [])):
        cfg += f'\ndisk {{ drive = {drive}\n type = "auto"\n file = "{image}"\n}}\n'
    (work / "test.cfg").write_text(cfg)
    p = subprocess.Popen(
        ["pce-ibmpc", "-c", "test.cfg", "-g", "vga", "-t", "null", "-s", "0"],
        cwd=work,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    try:
        yield Monitor(p, work)
        p.stdin.write(b"q\n")
        p.stdin.flush()
        if p.wait(timeout=10):
            raise RuntimeError("PCE failed on exit")
    finally:
        if p.poll() is None:
            p.kill()
            p.wait()


def source_disk(work, flavor, prefix, command):
    image = work / "source.img"
    base = (ROOT / (flavor + "_base.img")).read_bytes()
    image.write_bytes((ROOT / "empty.img").read_bytes()[:512] + base[512:])
    batch = work / "autoexec.bat"
    batch.write_bytes(command.encode() + b"\r\n")
    for file, name in [
        (ROOT / (prefix + "fmt.com"), "FORMAT.COM"),
        (ROOT / (prefix + "sys.com"), "SYS.COM"),
        (batch, "AUTOEXEC.BAT"),
    ]:
        subprocess.run(["mcopy", "-i", image, file, "::" + name], check=True)
    with image.open("r+b") as out:
        out.write(base[:512])
    return image


def format_disk(work, flavor, heads, system, single=False):
    prefix = FLAVORS[flavor][0]
    drive = "A:" if single else "B:"
    command = (
        "FORMAT " + drive + (" /1" if heads == 1 else "") + (" /S" if system else "")
    )
    source = source_disk(work, flavor, prefix, command)
    raw = work / "target.img"
    raw.write_bytes(bytes(heads * 163840))
    target = work / "target.psi"
    subprocess.run(["psi", raw, target], check=True)
    with machine(work, flavor, source, None if single else target, single) as mon:
        mon.wait("and strike any key when ready")
        if single:
            mon.cmd("m disk.eject 0")
            mon.cmd("di target.psi 0 rw")
        mon.type("\r")
        screen = mon.wait("Format another (Y/N)?")
        if system and "System transferred" not in screen:
            raise RuntimeError(screen)
        mon.type("n")
        mon.cmd("m disk.commit")
    sectors = subprocess.check_output(["psi", target, "-L"], text=True)
    physical = []
    for line in sectors.splitlines():
        if line.strip():
            c, h, _, id_c, id_h, sector, size = map(int, line.split()[:7])
            assert (c, h, size) == (id_c, id_h, 512), line
            physical.append((c, h, sector))
    expected = [(c, h, s) for c in range(40) for h in range(heads) for s in range(1, 9)]
    if heads == 1:  # FORMAT probes the other head on cylinder zero.
        expected.extend((0, 1, s) for s in range(1, 9))
    assert sorted(physical) == sorted(expected), "unexpected formatted track IDs"
    options = ["-h", "1", "-p", "delete"] if heads == 1 else []
    subprocess.run(["psi", target, *options, "-O", "raw", raw], check=True)
    return raw


def check_layout(image, flavor, heads, system):
    disk = image.read_bytes()
    prefix, bios, dos = FLAVORS[flavor]
    assert len(disk) == heads * 163840, (len(disk), disk[:32])
    boot = bytearray((ROOT / (prefix + "boot.bin")).read_bytes())
    if heads == 2:
        boot[3:5] = b"\x03\x01"
    assert disk[:512] == boot, "boot sector"
    fat = disk[512:1024]
    assert fat == disk[1024:1536] and fat[:3] == bytes(
        [253 + heads, 255, 255]
    ), "FAT copies"
    data_start = 512 * (7 if heads == 1 else 10)
    unit = 512 * heads
    cluster = 2
    files = (
        [
            (bios, "ibmbio.com"),
            (dos, prefix + "dos.com"),
            ("COMMAND COM", prefix + "cmd.com"),
        ]
        if system
        else []
    )
    for i, (name, filename) in enumerate(files):
        entry = disk[1536 + 32 * i : 1568 + 32 * i]
        content = (ROOT / filename).read_bytes()
        assert entry[:11] == name.encode() and entry[11] == (6 if i < 2 else 0), entry
        assert struct.unpack_from("<HI", entry, 26) == (cluster, len(content)), entry
        start = data_start + (cluster - 2) * unit
        assert disk[start : start + len(content)] == content, filename
        end = cluster + (len(content) + unit - 1) // unit
        for c in range(cluster, end):
            val = fat_value(fat, c)
            assert val >= 0xFF8 if c + 1 == end else val == c + 1, (filename, c, val)
        cluster = end
    for pos in range(1536 + 32 * len(files), data_start, 32):
        assert disk[pos] in (0, 0xE5), ("nonempty root", pos, disk[pos])
    for c in range(cluster, 2 + (len(disk) - data_start) // unit):
        assert fat_value(fat, c) == 0, ("expected free cluster", c)
    print(
        f"PASS {flavor} {heads*160} KiB FORMAT"
        + (" /S" if system else "")
        + f", {(len(disk)-data_start)-(cluster-2)*unit} bytes free",
        flush=True,
    )


def fat_value(fat, c):
    pair = int.from_bytes(fat[c * 3 // 2 : c * 3 // 2 + 2], "little")
    return (pair >> (4 if c % 2 else 0)) & 0xFFF


def boot_disk(work, flavor, heads):
    # Boot the unchanged physical sector image, including the /1 probe track.
    target = work / "target.psi"
    with machine(work, flavor, target) as mon:
        mon.wait("Enter new date:")
        mon.type("\r")
        mon.wait("Enter new time:")
        mon.type("\r")
        mon.wait("A>" if flavor == "pcdos" else "A:")
        mon.type("dir\r")
        listing = mon.wait("File(s)")
        assert re.search(r"COMMAND\s+COM", listing, re.I), listing
        mon.type("copy command.com probe.com\r")
        mon.wait("1 File(s) copied")
        mon.cmd("m disk.commit")
    options = ["-h", "1", "-p", "delete"] if heads == 1 else []
    raw = work / "booted.img"
    subprocess.run(["psi", target, *options, "-O", "raw", raw], check=True)
    data = raw.read_bytes()
    entry = data[1632:1664]
    first, size = struct.unpack_from("<HI", entry, 26)
    content = (ROOT / (FLAVORS[flavor][0] + "cmd.com")).read_bytes()
    assert entry[:11] == b"PROBE   COM" and size == len(content), entry
    offset = (7 if heads == 1 else 10) * 512 + (first - 2) * heads * 512
    assert data[offset : offset + size] == content, "guest copy payload"
    print(f"PASS {flavor} {heads*160} KiB cold boot, DIR and COPY", flush=True)


def set_cluster(disk, cluster, value):
    for base in (512, 1024):
        offset = base + cluster * 3 // 2
        (word,) = struct.unpack_from("<H", disk, offset)
        word = ((word & 15) | value << 4) if cluster % 2 else ((word & 0xF000) | value)
        struct.pack_into("<H", disk, offset, word)


def check_sys(work, flavor, heads, formatted):
    source = source_disk(work, flavor, FLAVORS[flavor][0], "SYS B:")
    original = formatted.read_bytes()
    unit = heads * 512
    data_start = 512 * (7 if heads == 1 else 10)
    for case, message in [
        ("compatible", "System transferred"),
        ("missing BIOS", "No room for system on destination disk"),
        ("missing DOS", "No room for system on destination disk"),
        ("short BIOS", "Incompatible system size"),
        ("short DOS", "Incompatible system size"),
        ("large BIOS", "Incompatible system size"),
        ("large DOS", "System transferred"),
    ]:
        before = bytearray(original)
        repairs = []
        for i in range(2):
            entry = 1536 + 32 * i
            first, size = struct.unpack_from("<HI", before, entry + 26)
            start = data_start + (first - 2) * unit
            before[start : start + size] = bytes([0xA5]) * size
            repairs.append((start, size))
            component = "DOS" if i else "BIOS"
            clusters = (size + unit - 1) // unit
            if case == "missing " + component:
                before[entry] = 0xE5
                for c in range(first, first + clusters):
                    set_cluster(before, c, 0)
            elif case == "short " + component:
                struct.pack_into("<I", before, entry + 28, size - unit)
                set_cluster(before, first + clusters - 2, 0xFFF)
                set_cluster(before, first + clusters - 1, 0)
            elif case == "large " + component:
                extra = 2 + (len(before) - data_start) // unit - 1
                assert fat_value(before[512:1024], extra) == 0
                struct.pack_into("<I", before, entry + 28, size + unit)
                set_cluster(before, first + clusters - 1, extra)
                set_cluster(before, extra, 0xFFF)
        target = work / "update.img"
        target.write_bytes(before)
        with machine(work, flavor, source, target) as mon:
            mon.wait(message)
            mon.cmd("m disk.commit")
        after = target.read_bytes()
        assert after[:512] == before[:512], "SYS changed boot sector"
        if message == "System transferred":
            expected = before.copy()
            for start, size in repairs:
                expected[start : start + size] = original[start : start + size]
            assert after == expected, (
                "SYS transfer mismatch",
                case,
                next(
                    (i for i, (a, b) in enumerate(zip(after, expected)) if a != b), None
                ),
            )
        else:
            assert after == before, f"SYS modified rejected destination ({case})"
        print(f"PASS {flavor} {heads*160} KiB SYS {case}: {message}", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--flavor", choices=FLAVORS, help="run one DOS flavor")
    flavor_arg = parser.parse_args().flavor
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp)
        for flavor in ([flavor_arg] if flavor_arg else FLAVORS):
            for heads in (1, 2):
                for system in (False, True):
                    target = format_disk(work, flavor, heads, system)
                    check_layout(target, flavor, heads, system)
                boot_disk(work, flavor, heads)
                check_sys(work, flavor, heads, target)
                target = format_disk(work, flavor, heads, True, single=True)
                check_layout(target, flavor, heads, True)
                boot_disk(work, flavor, heads)
                print(f"PASS {flavor} {heads*160} KiB one-drive swap", flush=True)
