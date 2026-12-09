"""Simulator tests for the Bil-1 firmware (Timer1 tick, UART, packet protocol).

What it does:
  1. Builds a PROTO_SELFTEST variant of firmware/soguk_zincir.X with pic-as.
  2. Runs it in the MPLAB X simulator through mdb (command-line debugger).
  3. Sends PC commands into the simulated UART at the real baud rate
     (SCL stimulus, packetin -> RCREG), so the RX interrupt path is exercised.
  4. Checks every line the PIC sends with the GUI's own parser (protocol.py),
     so firmware and GUI are tested against the same packet definition.
  5. Measures the Timer1 tick period with the simulator stopwatch.

Usage (from anywhere):  python firmware/test/sim_test.py
Needs: MPLAB X v6.35 + XC8 v3.10 at the default install paths
       (override with the MCHP_DIR environment variable).
"""

import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
PRJ = REPO / "firmware" / "soguk_zincir.X"
MCHP = Path(os.environ.get("MCHP_DIR", r"C:\Program Files\Microchip"))
PIC_AS = MCHP / "xc8" / "v3.10" / "pic-as" / "bin" / "pic-as.exe"
MDB = MCHP / "MPLABX" / "v6.35" / "mplab_platform" / "bin" / "mdb.bat"
DFP = MCHP / "MPLABX" / "v6.35" / "packs" / "Microchip" / "PIC16Fxxx_DFP" / "1.8.167" / "xc8"

# protocol.py is the GUI's parser (Bil-2). Look in pc/ first, then repo root.
# Don't write __pycache__ into the GUI's folder.
sys.dont_write_bytecode = True
for folder in (REPO / "pc", REPO):
    if (folder / "protocol.py").exists():
        sys.path.insert(0, str(folder))
        break
import protocol  # noqa: E402

TICK_CYCLES = 10_000          # 10 ms at Fcy = 1 MHz
# TELEM_LEN / RECORD_LEN in config.inc must equal the real packet lengths
_cfg = (PRJ / "config.inc").read_text()
_equ = lambda n: int(re.search(rf"(?m)^{n}\s+EQU\s+(\d+)", _cfg).group(1))
TELEM_LEN, RECORD_LEN = _equ("TELEM_LEN"), _equ("RECORD_LEN")
ADC_OK_MIN, ADC_OK_MAX = _equ("ADC_OK_MIN"), _equ("ADC_OK_MAX")
ADC_CLR_MIN, ADC_CLR_MAX = _equ("ADC_CLR_MIN"), _equ("ADC_CLR_MAX")
# config.inc has two DOOR_ALARM_SEC lines; the first is the PROTO_SELFTEST one
DOOR_ALARM_SEC = _equ("DOOR_ALARM_SEC")
CMD_FAN, CMD_MUTE, CMD_EEDUMP = 0x01, 0x02, 0x04
F_RX_OVF, F_RX_ERR = 0x04, 0x08

SET_TIME = ("set_yy", "set_mo", "set_dd", "set_hh", "set_mi", "set_ss")  # $S target
CCPR1L = 0x15                 # PWM duty register (fan)

failures = []


def check(cond, msg):
    print(("  PASS  " if cond else "  FAIL  ") + msg)
    if not cond:
        failures.append(msg)


# ---------------------------------------------------------------------------
# build / simulator helpers
# ---------------------------------------------------------------------------
def build(out: Path) -> dict:
    """Assemble the self-test variant, return {symbol: address} from the map."""
    hex_file, map_file = out / "selftest.hex", out / "selftest.map"
    cmd = [str(PIC_AS), "-mcpu=16F877A", f"-mdfp={DFP}", "-xassembler-with-cpp",
           "-DPROTO_SELFTEST", "-Wl,-presetVec=0h,-pintVec=04h",
           f"-Wl,-Map={map_file}", "-o", str(hex_file),
           *[str(p) for p in sorted(PRJ.glob("*.asm"))]]
    r = subprocess.run(cmd, capture_output=True, text=True, cwd=out)
    if r.returncode != 0:
        sys.exit("pic-as build failed:\n" + r.stdout + r.stderr)
    text = map_file.read_text(errors="ignore")
    symbols = {}
    for name in ("main_loop", "isr_tmr1_reload", "adc_value", "door_open",
                 "alarm_on", "fan_pct", "cmd_flags", "sys_flags", *SET_TIME):
        m = re.search(rf"(?m)\b{name}\s+\S+\s+([0-9A-F]{{4}})\b", text)
        if not m:
            sys.exit(f"symbol {name} not found in map file (is it GLOBAL?)")
        symbols[name] = int(m.group(1), 16)
    symbols["hex"] = hex_file
    return symbols


def run_mdb(out: Path, script: str) -> str:
    path = out / "mdb_script.txt"
    path.write_text(script, encoding="ascii")
    r = subprocess.run(f'"{MDB}" "{path}"', shell=True, capture_output=True,
                       text=True, errors="ignore", cwd=out)
    return r.stdout + r.stderr


def scl_file(out: Path, events) -> Path:
    """events: list of (time_ms, bytes). Each burst is queued to the UART RX
    and delivered by the simulator at the configured baud rate."""
    lines = ['configuration for "pic16f877a" is', "end configuration;", "",
             'testbench for "pic16f877a" is', "begin", "  process is",
             "    variable rx : string;", "  begin"]
    now = 0
    for t_ms, data in events:
        lines.append(f"    wait for {t_ms - now} ms;")
        now = t_ms
        hexvals = " ".join(f"{b:02X}" for b in data)
        lines.append(f'    rx := "{hexvals}";')
        lines.append("    packetin(rx, RCREG, true);")  # needs a variable
    lines += ["    wait;", "  end process;", "end testbench;"]
    path = out / "rx.scl"
    path.write_text("\n".join(lines) + "\n", encoding="ascii")
    return path


def read_ram(mdb_output: str, addr: int):
    """Value printed by mdb for 'x /r1xb <addr>' (next line holds the byte)."""
    m = re.search(rf"(?im)^x /r1xb 0x{addr:x}\s*\n\s*([0-9a-f]{{2}})\b", mdb_output)
    return int(m.group(1), 16) if m else None


# ---------------------------------------------------------------------------
# test 1: packets
# ---------------------------------------------------------------------------
def test_packets(out: Path, sym: dict):
    print("\n[1] Packet protocol (UART RX via SCL, output parsed by protocol.py)")
    events = [
        (1500, b"$F075#\r\n"),                       # valid, CR ignored
        (2500, b"zz$F1#\n$F200#\n$Fa12#\n$#\n$Q#\n$F0750000000#\n"),  # all invalid
        (3500, b"$M#\n$E#\n"),                       # mute + history request
        (4500, b"$F0$F033#\n"),                      # '$' restarts a packet
        (5000, b"$S261210143005#\n"),                # set RTC: 26-12-10 14:30:05
        (5500, b"$S26121014300A#\n$S2612101430#\n$S2612101430050#\n"),  # all ignored
    ]
    scl = scl_file(out, events)
    uart_out = out / "uart.txt"
    if uart_out.exists():
        uart_out.unlink()
    fwd = lambda p: str(p).replace("\\", "/")
    script = f"""device PIC16F877A
set uart1io.uartioenabled true
set uart1io.output file
set uart1io.outputfile {fwd(uart_out)}
hwtool sim
program "{sym['hex']}"
stim {fwd(scl)}
break *0x{sym['main_loop']:x}
run
wait 3000
delete
write /r 0x{sym['adc_value']:x} 0x8E
write /r 0x{sym['door_open']:x} 0x01
continue
wait 6000
halt
wait 2000
x /r1xb 0x{sym['cmd_flags']:x}
x /r1xb 0x{sym['cmd_flags']:x}
x /r1xb 0x{sym['sys_flags']:x}
x /r1xb 0x{sym['fan_pct']:x}
x /r1xb 0x{CCPR1L:x}
{chr(10).join(f"x /r1xb 0x{sym[n]:x}" for n in SET_TIME)}
quit
"""
    log = run_mdb(out, script)
    raw = uart_out.read_bytes().decode("ascii", "replace") if uart_out.exists() else ""
    lines = [ln for ln in raw.splitlines() if ln.strip()]
    parsed = [protocol.parse_line(ln) for ln in lines]

    check(len(lines) >= 6, f"PIC sent {len(lines)} lines (need >= 6 s of simulation)")
    bad = [ln for ln, p in zip(lines, parsed) if p is None]
    check(bool(lines) and not bad, f"every line accepted by protocol.parse_line (rejected: {bad})")

    telem = [p for p in parsed if p and p["type"] == "telemetry"]
    fans = [t["fan"] for t in telem]
    check(fans[:1] == [50], f"first telemetry has default fan 50 (fans: {fans})")
    check(set(fans) == {50, 75, 33}, "fan follows $F075 then $F033, invalid $F ignored")
    check(bool(fans) and fans == sorted(fans, key=[50, 75, 33].index),
          "fan values change in order 50 -> 75 -> 33")
    check(len(telem) > 1 and all(t["adc"] == 142 and t["door"] == 1 for t in telem[1:]),
          "telemetry reports adc_value/door_open written by other modules")
    t_lines = [ln for ln in raw.splitlines(keepends=True) if ln.startswith("$T")]
    check(bool(t_lines) and all(len(ln) == TELEM_LEN for ln in t_lines),
          f"telemetry packets are exactly TELEM_LEN={TELEM_LEN} bytes incl. '\\n' "
          f"(lengths {sorted({len(ln) for ln in t_lines})}, e.g. {t_lines[:1]!r})")

    recs = [p for p in parsed if p and p["type"] == "eeprom_record"]
    check([(r["time"], r["adc"]) for r in recs] == [("12:34:56", 142), ("23:59:07", 7)],
          f"$E# answered with BCD time + ADC records ({[(r['time'], r['adc']) for r in recs]})")
    r_lines = [ln for ln in raw.splitlines(keepends=True) if ln.startswith("$R")]
    check(bool(r_lines) and all(len(ln) == RECORD_LEN for ln in r_lines),
          f"record packets are exactly RECORD_LEN={RECORD_LEN} bytes incl. '\\n'")
    check(sum(1 for p in parsed if p and p["type"] == "eeprom_end") == 1, "$END# sent once")

    cmd = read_ram(log, sym["cmd_flags"])
    flags = read_ram(log, sym["sys_flags"])
    if cmd is None or flags is None:
        print("  (could not read RAM from mdb output; tail follows)\n" + log[-1500:])
    check(cmd == 0, f"cmd_flags = 0: FAN, MUTE, EEDUMP, SETTIME all handled, got {cmd}")
    duty = read_ram(log, CCPR1L)
    check(duty == 33, f"fan PWM duty CCPR1L = fan_pct = 33, got {duty}")
    t = [read_ram(log, sym[n]) for n in SET_TIME]
    check(t == [0x26, 0x12, 0x10, 0x14, 0x30, 0x05],
          "$S261210143005# -> BCD 26 12 10 14 30 05, bad $S packets ignored "
          f"(got {' '.join('--' if v is None else f'{v:02X}' for v in t)})")
    check(flags is not None and flags & (F_RX_OVF | F_RX_ERR) == 0,
          f"no RX overflow/error flags, sys_flags = {flags}")


# ---------------------------------------------------------------------------
# test 3: alarm logic
# ---------------------------------------------------------------------------
# Each phase: (name, adc_value, door_open, send mute at phase start).
# (adc, door) must be unique per phase: telemetry lines are matched to phases
# by those two fields, so the result does not depend on simulator speed.
ALARM_PHASES = [
    ("normal 70",                    70, 0, False),
    ("too warm 80 (8.4 C)",          80, 0, False),
    ("79: still on (hysteresis)",    79, 0, False),
    ("78: back inside, off",         78, 0, False),
    ("too cold 63",                  63, 0, False),
    ("62 + mute",                    62, 0, True),
    ("65: latched but muted",        65, 0, False),
    ("72: clear, mute cancelled",    72, 0, False),
    ("door open: delayed alarm",     72, 1, False),
    ("door still open + mute",       73, 1, True),
    ("door closed",                  74, 0, False),
    ("mute with no alarm, then door", 74, 1, True),
]


def alarm_model(lines, phase_of):
    """Reference model of alarm.asm. lines: telemetry dicts in order.
    Returns the expected A value for each line."""
    latched = muted = cond = False
    secs, prev_phase, expected = 0, None, []
    for t in lines:
        ph = phase_of.get((t["adc"], t["door"]))
        if ph is not None and ph != prev_phase and ALARM_PHASES[ph][3] and cond:
            muted = True                  # mute is handled before the next second
        prev_phase = ph
        adc = t["adc"]
        if not latched and (adc < ADC_OK_MIN or adc > ADC_OK_MAX):
            latched = True
        elif latched and ADC_CLR_MIN <= adc <= ADC_CLR_MAX:
            latched = False
        secs = min(secs + 1, 255) if t["door"] else 0
        cond = latched or secs >= DOOR_ALARM_SEC
        if not cond:
            muted = False
        expected.append(int(cond and not muted))
    return expected


def test_alarm(out: Path, sym: dict):
    print(f"\n[3] Alarm logic (limits {ADC_OK_MIN}..{ADC_OK_MAX}, clear "
          f"{ADC_CLR_MIN}..{ADC_CLR_MAX}, door delay {DOOR_ALARM_SEC} s in test build)")
    uart_out = out / "uart_alarm.txt"
    if uart_out.exists():
        uart_out.unlink()
    fwd = lambda p: str(p).replace("\\", "/")
    steps = []
    for _, adc, door, mute in ALARM_PHASES:
        # stop at the top of the main loop, so a phase never changes between
        # alarm_second and the telemetry it produces
        steps += ["halt", f"break *0x{sym['main_loop']:x}", "continue", "wait 2000",
                  "delete", f"write /r 0x{sym['adc_value']:x} 0x{adc:02X}",
                  f"write /r 0x{sym['door_open']:x} 0x{door:02X}"]
        if mute:   # same as the parser receiving $M# (CMD_FAN stays set: no PWM module)
            steps.append(f"write /r 0x{sym['cmd_flags']:x} 0x{CMD_FAN | CMD_MUTE:02X}")
        steps += ["continue", "wait 6000"]
    steps = "\n".join(steps)
    script = f"""device PIC16F877A
set uart1io.uartioenabled true
set uart1io.output file
set uart1io.outputfile {fwd(uart_out)}
hwtool sim
program "{sym['hex']}"
run
wait 1500
{steps}
halt
wait 2000
x /r1xb 0x{sym['cmd_flags']:x}
x /r1xb 0x{sym['cmd_flags']:x}
quit
"""
    log = run_mdb(out, script)
    raw = uart_out.read_bytes().decode("ascii", "replace") if uart_out.exists() else ""
    telem = [p for p in map(protocol.parse_line, raw.splitlines())
             if p and p["type"] == "telemetry"]
    phase_of = {(adc, door): i for i, (_, adc, door, _) in enumerate(ALARM_PHASES)}
    expected = alarm_model(telem, phase_of)

    for i, (name, adc, door, _) in enumerate(ALARM_PHASES):
        got = [t["alarm"] for t in telem if (t["adc"], t["door"]) == (adc, door)]
        want = [e for t, e in zip(telem, expected) if (t["adc"], t["door"]) == (adc, door)]
        need = DOOR_ALARM_SEC + 1 if door else 2   # door phases must reach the delay
        check(len(got) >= need and got == want,
              f"{name:31s} A = {''.join(map(str, got)) or '-'}"
              + ("" if got == want else f"  (expected {''.join(map(str, want))})"))
    # spot checks on the model itself, so a wrong model can't hide a bug
    a = lambda i: [e for t, e in zip(telem, expected)
                   if (t["adc"], t["door"]) == ALARM_PHASES[i][1:3]]
    check(a(1)[-1:] == [1] and a(2)[-1:] == [1] and a(3)[-1:] == [0]
          and a(6)[-1:] == [0] and a(8)[:1] == [0] and a(8)[-1:] == [1]
          and a(9)[-1:] == [0] and a(11)[-1:] == [1],
          "expected pattern: limits, hysteresis, mute, door delay, mute ignored w/o alarm")
    cmd = read_ram(log, sym["cmd_flags"])
    check(cmd is not None and not cmd & CMD_MUTE, f"CMD_MUTE consumed by alarm_mute (cmd_flags = {cmd})")


# ---------------------------------------------------------------------------
# test 2: Timer1 tick period
# ---------------------------------------------------------------------------
def test_tick(out: Path, sym: dict, n: int = 10):
    print(f"\n[2] Timer1 tick period over {n} ticks (simulator stopwatch)")
    steps = "\n".join(["continue", "wait 3000", "stopwatch"] * n)
    script = f"""device PIC16F877A
hwtool sim
program "{sym['hex']}"
break *0x{sym['isr_tmr1_reload']:x}
run
wait 3000
{steps}
quit
"""
    log = run_mdb(out, script)
    cycles = [int(c) for c in re.findall(r"Stopwatch cycle count = (\d+)", log)]
    check(len(cycles) == n, f"got {len(cycles)} stopwatch readings")
    if cycles:
        print(f"        intervals: {cycles}")
        check(all(abs(c - TICK_CYCLES) <= 50 for c in cycles),
              "each interval is 10 ms +- 50 us (ISR entry jitter only)")
        check(abs(sum(cycles) - n * TICK_CYCLES) <= 50,
              f"{n} ticks = {sum(cycles)} cycles: no drift accumulates")


def main():
    with tempfile.TemporaryDirectory(prefix="simtest_") as tmp:
        out = Path(tmp)
        sym = build(out)
        test_packets(out, sym)
        test_tick(out, sym)
        test_alarm(out, sym)
    print(f"\n{'ALL TESTS PASSED' if not failures else f'{len(failures)} FAILED'}")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
