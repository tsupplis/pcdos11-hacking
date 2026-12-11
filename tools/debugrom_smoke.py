#!/usr/bin/env python3
"""Boot DEBUG ROM through the IBM POST on small-memory PCE machines."""

import struct
import subprocess
import tempfile
from pathlib import Path

from floppy_runtime import Monitor, ROOT


def exercise(kib):
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        cfg = (ROOT / "debugrom.cfg").read_text()
        cfg = cfg.replace('path = "."', f'path = "{ROOT}"').replace(
            "size    = 64K\n    default = 0x00", f"size    = {kib}K\n    default = 0x00", 1
        )
        (work / "rom.cfg").write_text(cfg)
        with subprocess.Popen(
            ["pce-ibmpc", "-c", "rom.cfg", "-g", "vga", "-t", "null", "-s", "0"],
            cwd=work,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        ) as proc:
            try:
                mon = Monitor(proc, work)
                mon.wait("B to boot", 15)
                segment = f"{(kib-2)*64:04X}"
                command_cs = f"CS={segment}"

                def command(text, expected):
                    mon.type(text + "\r")
                    return mon.wait(expected, 8)

                help_screen = command("?", "Numbers are hex.")
                for name in "BDEFGHIORTUV?":
                    assert any(line.startswith(name + " ") for line in help_screen.splitlines()), name
                command("e 0 b8 34 12 40 90", "-e 0")
                command("d 0 l 5", "B8 34 12 40 90")
                command("u 0 l 5", "AX,1234")
                command("g =0 3 c800:0", "Breakpoint is read-only")
                command("d 3 l 2", f"{segment}:0003  40 90")
                command("g =0 3 3", "IP=0003")
                screen = command("t", "IP=0004")
                assert (
                    "AX=1235" in screen and "SP=0800" in screen and command_cs in screen
                ), screen
                vectors = command("v", f"Target CS:IP {segment}:0004")
                mon.cmd("save ivt.bin bin 0:0 70")
                ivt = (work / "ivt.bin").read_bytes()
                for number in (1, 3, 8, 9, 0x10, 0x12, 0x13, 0x16, 0x18, 0x19, 0x1a):
                    offset, handler = struct.unpack_from("<HH", ivt, 4 * number)
                    row = next(line for line in vectors.splitlines() if line.startswith(f"{number:02X} "))
                    assert row.endswith(f"{handler:04X}:{offset:04X}"), row
                mon.cmd("save reset.bin bin f000:fff0 5")
                opcode, offset, handler = struct.unpack("<BHH", (work / "reset.bin").read_bytes())
                assert opcode == 0xea
                assert f"CPU reset F000:FFF0 -> {handler:04X}:{offset:04X}" in vectors
                assert "Boot sector 0000:7C00" in vectors and "DEBUG entry C800:0003" in vectors
                # NOP in the unpatched IBM BIOS keyboard routine (F000:E843).
                screen = command("t =f000:e843", "IP=E844")
                assert "CS=F000" in screen, screen
                command("q", "^ Error")
                # Seed the BIOS warm-start flag before requesting cold POST.
                mon.cmd("e 40:72 34 12")
                mon.type("f\r")
                mon.wait("B to boot", 15)
                fresh = command("r", "IP=0000")
                assert f"CS={segment}  IP=0000" in fresh and "AX=0000" in fresh, fresh
                mon.cmd("save flag.bin bin 40:72 2")
                assert (work / "flag.bin").read_bytes() == bytes(2)
                command("b", "Enter new date:")
                mon.cmd("save mem.bin bin 40:13 2")
                assert int.from_bytes((work / "mem.bin").read_bytes(), "little") == kib
                proc.stdin.write(b"q\n")
                proc.stdin.flush()
                assert proc.wait(timeout=10) == 0
            finally:
                if proc.poll() is None:
                    proc.kill()
        print(
            f"PASS {kib} KiB: ROM POST, memory, disassembly, G/T, DOS boot", flush=True
        )


if __name__ == "__main__":
    for ram in (64, 32):
        exercise(ram)
