"""Run the PIC16F877 firmware in gpsim (XC8 pic-as and gpsim modules required)."""

import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
PRJ = REPO / "firmware" / "soguk_zincir.X"
WINDOWS = os.name == "nt"
MCHP = Path(os.environ.get("MCHP_DIR", r"C:\Program Files\Microchip" if WINDOWS else "/opt/microchip"))
PIC_AS = MCHP / "xc8/v3.10/pic-as/bin" / ("pic-as.exe" if WINDOWS else "pic-as")
PACKS = MCHP / "MPLABX/v6.35/packs" if WINDOWS else Path.home() / ".mchp_packs"
DFP = Path(os.environ.get("MCHP_DFP", PACKS / "Microchip/PIC16Fxxx_DFP/1.8.167/xc8"))
GPSIM = os.environ.get("GPSIM", "gpsim")

sys.path.insert(0, str(REPO))
import protocol  # noqa: E402

CONFIG = (PRJ / "config.inc").read_text()


def constant(name):
    return int(re.search(rf"(?m)^{name}\s+EQU\s+(\d+)", CONFIG)[1])


FOSC = constant("FOSC_HZ")
CYCLES_PER_MS = FOSC // 4_000
SET_TIME = ("set_yy", "set_mo", "set_dd", "set_hh", "set_mi", "set_ss")


def build(out, selftest=False):
    name = "selftest" if selftest else "production"
    hex_file = out / f"{name}.hex"
    map_file = out / f"{name}.map"
    cmd = [str(PIC_AS), "-mcpu=16F877", f"-mdfp={DFP}", "-xassembler-with-cpp",
           "-Wl,-presetVec=0h,-pintVec=04h", f"-Wl,-Map={map_file}", "-o", str(hex_file)]
    if selftest:
        cmd.append("-DPROTO_SELFTEST")
    subprocess.run([*cmd, *map(str, sorted(PRJ.glob("*.asm")))], cwd=out, check=True)
    symbols = {
        symbol: int(addr, 16)
        for symbol, addr in re.findall(r"(\w+)\s+\w+\s+([0-9A-F]{4})\b", map_file.read_text())
    }
    return hex_file, symbols


def run_until(time_ms):
    return [f"break c {time_ms * CYCLES_PER_MS}", "run"]


def simulate(hex_file, steps):
    setup = [
        f"frequency {FOSC}",
        "module lib libgpsim_modules", "module load usart host_uart",
        "host_uart.txbaud = 9600", "node pc_tx", "attach pc_tx host_uart.TXPIN portc7",
        "log on trace.log", "log w txreg", "log w tmr1l",
    ]
    commands = "\n".join([*setup, *steps, "log off", "quit", ""])
    proc = subprocess.run([GPSIM, "-i", "-p", "p16f877", str(hex_file)], input=commands,
                          check=True, cwd=hex_file.parent, capture_output=True,
                          timeout=15, text=True)
    if "***ERROR" in proc.stdout:
        raise AssertionError(proc.stdout)
    trace = (hex_file.parent / "trace.log").read_text()
    wire = bytes(int(byte, 16) for byte in re.findall(r"Wrote: 0x00(..) to txreg", trace))
    lines = wire.decode("ascii").splitlines(keepends=True)
    packets = [protocol.parse_line(line) for line in lines]
    assert packets and all(packets), lines
    for line, packet in zip(lines, packets):
        if packet["type"] == "telemetry":
            assert len(line) == constant("TELEM_LEN"), line
        if packet["type"] == "eeprom_record":
            assert len(line) == constant("RECORD_LEN"), line
    return packets, proc.stdout, trace


def test_packets(out):
    hex_file, symbols = build(out, selftest=True)
    events = [
        (1500, "$F075#"),
        (2500, "zz$F1#$F200#$Fa12#$#$Q#$F0750000000#"),
        (3500, "$M#$E#"),
        (4500, "$F0$F033#"),
        (5000, "$S261210143005#"),
        (5500, "$S26121014300A#$S2612101430#$S2612101430050#"),
    ]
    steps = [*run_until(10), f"p16f877.ramData[0x{symbols['adc_value']:x}] = 142",
             f"p16f877.ramData[0x{symbols['door_open']:x}] = 1"]
    for time_ms, commands in events:
        steps += [*run_until(time_ms), f'host_uart.tx = "{commands}"']
    steps += run_until(6100)
    steps += ["ccpr1l"]
    for name in ("cmd_flags", "sys_flags", *SET_TIME):
        steps.append(f"p16f877.ramData[0x{symbols[name]:x}]")
    packets, stdout, _ = simulate(hex_file, steps)
    telemetry = [p for p in packets if p["type"] == "telemetry"]
    assert [p["fan"] for p in telemetry] == [50, 75, 75, 75, 33, 33], packets
    assert all(p["adc"] == 142 and p["door"] == 1 and p["alarm_condition"] == 1
               for p in telemetry), packets
    assert [p["alarm"] for p in telemetry] == [1, 1, 1, 0, 0, 0], packets
    records = [(p["time"], p["adc"]) for p in packets if p["type"] == "eeprom_record"]
    assert records == [("12:34:56", 142), ("23:59:07", 7)], records
    assert sum(p["type"] == "eeprom_end" for p in packets) == 1
    assert "ccpr1l = 0x21" in stdout, stdout
    ram = {int(addr, 16): int(value, 16) for addr, value in
           re.findall(r"ramData\[\$(\w+)\] = \$(\w+)", stdout)}
    assert ram[symbols["cmd_flags"]] == 0, ram
    assert ram[symbols["sys_flags"]] & 0x0C == 0, ram
    assert [ram[symbols[n]] for n in SET_TIME] == [0x26, 0x12, 0x10, 0x14, 0x30, 0x05], ram
    print("PASS: 9600 baud UART, command parsing, mute, PWM duty, history and BCD time")


def test_production(out):
    hex_file, _ = build(out)
    steps = [
        "module load pullup ntc", "module load pullup door",
        "node an0 rb0", "attach an0 ntc.pin porta0", "attach rb0 door.pin portb0",
        "ntc.voltage = 1.4", "door.resistance = 100", "door.voltage = 0",
    ]
    # Each change takes effect before the next one-second sample.
    phases = [
        (1100, [],                        (71, 0, 0, 0)),
        (2100, ["door.voltage = 5"],      (71, 1, 1, 1)),
        (3100, ['host_uart.tx = "$M#"'],         (71, 1, 0, 1)),
        (4100, ["door.voltage = 0"],      (71, 0, 0, 0)),
        (5100, ["ntc.voltage = 1.7"],     (87, 0, 1, 1)),
        (6100, ["ntc.voltage = 1.55"],    (79, 0, 0, 0)),
        (7100, ["ntc.voltage = 1.2"],     (61, 0, 1, 1)),
        (8100, ["ntc.voltage = 1.26"],    (64, 0, 0, 0)),
        (9100, ["ntc.voltage = 1.7",
                "door.voltage = 5"],      (87, 1, 1, 1)),
        (10100, ["door.voltage = 0"],     (87, 0, 1, 1)),
    ]
    for time_ms, changes, _ in phases:
        steps += [*changes, *run_until(time_ms), "portd"]
    packets, stdout, trace = simulate(hex_file, steps)
    keys = ("adc", "door", "alarm", "alarm_condition")
    actual = [tuple(p[key] for key in keys) for p in packets]
    assert actual == [expected for _, _, expected in phases], actual
    assert [packets[index]["temp"] for index in (0, 5, 7)] == [5.0, 8.0, 2.3], packets
    outputs = [int(bits, 16) & 0x0E for bits in re.findall(r"portd = 0x(\w+)", stdout)]
    expected_outputs = [
        (0x02 if p["alarm_condition"] else 0x04) | (0x08 if p["alarm"] else 0)
        for p in packets
    ]
    assert outputs == expected_outputs, outputs
    print("PASS: AN0 temperature below 8 °C, alarm clears at both limits, RB0 door, LEDs and buzzer")

    reloads = [int(cycle, 16) for cycle in re.findall(
        r"(?m)^(0x\w+).*?\baddwf\s+tmr1l\b", trace)]
    intervals = [b - a for a, b in zip(reloads, reloads[1:])]
    assert len(intervals) >= 10, reloads
    assert all(abs(interval - 40_000) <= 10 for interval in intervals), sorted(set(intervals))
    assert abs(reloads[-1] - reloads[0] - len(intervals) * 40_000) <= 10, sorted(set(intervals))
    print("PASS: Timer1 40,000 cycles per 10 ms tick with no accumulated drift")

    config = next(line for line in hex_file.read_text().splitlines() if line.startswith(":02400E00"))
    word = int.from_bytes(bytes.fromhex(config[9:13]), "little")
    assert word & 0b11 == 0b10 and word & (1 << 7), hex(word)
    print(f"PASS: PIC configuration word {word:#06x}, HS oscillator and LVP enabled")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="simtest_") as dirname:
        out = Path(dirname)
        test_packets(out)
        test_production(out)
