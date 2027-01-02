#!/usr/bin/env python3
"""Exercise the DOSEXT command-line editor under the repository's PCE machines."""

import argparse
from pathlib import Path
import re
import shutil
import tempfile

from floppy_runtime import FLAVORS, ROOT, machine

# BIOS video calls: AH of the teletype and cell writes, cursor move and shape.
WRITE, MOVE, SHAPE = (0x09, 0x0A, 0x0E), 0x02, 0x01
CALL = re.compile(r"int 10 \[AX=([0-9A-F]{2})[0-9A-F]{2} BX=[0-9A-F]{4} CX=([0-9A-F]{4})")
LINE = "rem abcdefgh"


def check_editor(work, flavor):
    image = work / "editor.img"
    shutil.copyfile(ROOT / (flavor + "_base.img"), image)
    prompt = "A>" if flavor == "pcdos" else "A:"
    with machine(work, flavor, image) as mon:

        def shape():
            mon.cmd("save shape.bin bin 40:60 2")
            return (work / "shape.bin").read_bytes()

        def repaint(*keys):
            """Return (cells written, cells written with the cursor showing, moves)."""
            for key in keys:
                mon.cmd("key " + key)
            log = "".join(mon.cmd("c 20000") for _ in range(20))
            hidden, written, exposed, moves = False, 0, 0, 0
            for ah, cx in CALL.findall(log):
                ah, cx = int(ah, 16), int(cx, 16)
                if ah == SHAPE:
                    hidden = bool(cx & 0x2000)
                elif ah in WRITE:
                    written += 1
                    exposed += not hidden
                elif ah == MOVE:
                    moves += 1
            assert not hidden and shape() == visible, f"cursor hidden after {keys}"
            return written, exposed, moves

        def require(name, actual, expected):
            assert actual == expected, f"{name}: video calls {actual}, expected {expected}"

        for question in ("Enter new date:", "Enter new time:"):
            mon.wait(question)
            mon.type("\r")
        mon.wait(prompt)
        visible = shape()
        mon.cmd("log int 10 ax")
        mon.type(LINE)
        mon.wait(prompt + LINE)
        cells = len(LINE)
        # A repaint of more than one cell happens with the cursor hidden;
        # cursor movement never rewrites text.
        require("Home", repaint("Home"), (0, 0, 1))
        require("insert at start", repaint("x"), (cells + 1, 0, 1))
        mon.wait(prompt + "x" + LINE)
        require("Left", repaint("Left"), (0, 0, 1))
        require("Delete at start", repaint("Delete"), (cells + 1, 0, 2))
        mon.wait(prompt + LINE)
        require("End", repaint("End"), (0, 0, 1))
        require("Backspace at end", repaint("Backspace"), (1, 1, 2))
        require("append", repaint("h"), (1, 1, 0))
        at_end = repaint("Return")
        require("recall", repaint("Up"), (cells, 0, 0))
        mon.wait(prompt + LINE)
        written, exposed, moves = repaint("Left", "Left", "Return")
        require("Return in mid-line", (written, moves), (at_end[0], at_end[2] + 3))
        print(f"PASS {flavor} hidden repaint and single-move Home, End and Return", flush=True)
        mon.type("rem interrupted")
        mon.cmd("key +Ctrl c -Ctrl")
        mon.wait(prompt + "rem interrupted^C")
        mon.type("rem recovered")
        mon.wait(prompt + "rem recovered")
        print(f"PASS {flavor} Ctrl-C and prompt recovery", flush=True)
        # Cancel, re-edit and Ctrl-C leave the line from its end: the text
        # stays whole, the mark follows it and the next row starts below it.
        # PC DOS uses the IBM keys, MS-DOS its Ctrl-X and Esc sequences.
        ibm = flavor == "pcdos"
        line = "rem " + "c" * 90
        first, rest = prompt + line[:78] + "\n", line[78:]

        def press(*keys):
            for key in keys:
                mon.cmd("key " + key)
                for _ in range(20):
                    mon.cmd("c 20000")

        def wrapped():
            press("Return")
            mon.type(line)
            mon.wait(first + rest)
            press("Home")

        wrapped()
        press("ESC" if ibm else "+Ctrl x -Ctrl")
        mon.type("rem esc")
        mon.wait(first + rest + "\\\n  rem esc")
        wrapped()
        press(*(["F5", "F3"] if ibm else ["ESC", "+Shift j -Shift", "ESC", "+Shift u -Shift"]))
        mon.wait(first + rest + "@\n  " + line[:78] + "\n" + rest)
        wrapped()
        press("+Ctrl c -Ctrl")
        mon.wait(first + rest + "^C\n\n" + prompt)
        # Ctrl-C does the same while copy-to-character or skip-to-character
        # waits for its character: F2 and F4, or Esc T and Esc W.
        for fill, keys in (("d", ["F2"] if ibm else ["ESC", "+Shift t -Shift"]),
                           ("e", ["F4"] if ibm else ["ESC", "+Shift w -Shift"])):
            line = "rem " + fill * 90
            first, rest = prompt + line[:78] + "\n", line[78:]
            wrapped()
            press(*keys)
            press("+Ctrl c -Ctrl")
            mon.wait(first + rest + "^C\n\n" + prompt)
        print(f"PASS {flavor} cancel, re-edit and Ctrl-C leave a two-row line from its end", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--flavor", choices=FLAVORS, help="run one DOS flavor")
    flavor_arg = parser.parse_args().flavor
    with tempfile.TemporaryDirectory() as temp:
        for flavor in [flavor_arg] if flavor_arg else FLAVORS:
            check_editor(Path(temp), flavor)
