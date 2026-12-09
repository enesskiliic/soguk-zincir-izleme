# Firmware (PIC16F877A, pure assembly, PIC-AS)

Open `soguk_zincir.X` in MPLAB X (File > Open Project). Toolchain: XC8 v3.10 pic-as,
DFP `PIC16Fxxx_DFP 1.8.167`, 4 MHz XT crystal.

## Files

| File | Owner | Purpose |
|---|---|---|
| `config.inc` | shared | Clock, Timer1 reload, baud rate, buffer sizes, flag bits, pins |
| `main.asm` | Bil-1 | Vectors, ISR (context save), shared state, init, main loop |
| `uart.asm` | Bil-1 | USART 9600 8N1, interrupt-driven RX and TX ring buffers |
| `protocol.asm` | Bil-1 | Packet parser (`$F`, `$M`, `$E`) and packet output (`$T`, `$R`, `$END`) |
| `alarm.asm` | Bil-1 | Alarm decision: temperature limits with hysteresis, door delay, mute |
| `i2c.asm`, `log.asm` | Bil-3 | MSSP I2C, DS3231 + 24LC256 logging, history dump |
| `../test/sim_test.py` | Bil-1 | Simulator tests (see below) |

Packet format: [`docs/packet_protocol.md`](../docs/packet_protocol.md).

## How other modules connect (integration contract)

Shared variables are in bank 0 and declared in `main.asm`. Use `GLOBAL name` to access them.

| Variable | Written by | Read by |
|---|---|---|
| `adc_value` | ADC module: 8-bit NTC reading (ADRESH, left-justified) | telemetry |
| `door_open` | GPIO module: 0 closed / 1 open | telemetry, alarm logic |
| `alarm_on` | `alarm.asm`: 1 = sounding (problem and not muted) | telemetry `A:`, **buzzer** |
| `alarm_cond` | `alarm.asm`: 1 = problem exists, also while muted | **red LED** on, green LED off |
| `fan_pct` | `$F` command (0–100 %) | PWM module, telemetry |
| `cmd_flags` | packet parser | owner of each bit clears it after acting |

`cmd_flags` bits (see `config.inc`):

- `CMD_FAN`: the PWM module applies `fan_pct`. Also set once at reset (default 50 %).
- `CMD_MUTE`: `alarm_mute` silences the current alarm and clears the bit. The GPIO module
  sets `CMD_MUTE` when the (debounced) mute button is pressed.
- `CMD_EEDUMP`: the EEPROM module sends the history:
  1. Fill `rec_hh`, `rec_mm`, `rec_ss` (BCD from the DS3231) and `rec_adc`, then `call proto_send_record`.
  2. Send **one record per main-loop pass**, only when `uart_tx_free` returns W ≥ `RECORD_LEN`.
     This keeps the main loop from waiting on the UART.
  3. After the last record, `call proto_send_end`.

Where to call your code: `main.asm` has `INTEGRATION HOOK` comments for the 10 ms, 1 s
and command sections.

## Rules for adding a module (e.g. `i2c.asm`, `adc.asm`)

1. Start the file with `PROCESSOR 16F877A`, `#include <xc.inc>`, `#include "config.inc"`.
2. Declare the shared psects exactly as in `uart.asm`, put code in `PSECT code`, and add
   the file to the project (Source Files).
3. Export routines with `GLOBAL name` (in both the defining and the calling file).
4. **Common RAM (0x70–0x7F) is reserved for the ISR and shared state** (10 of 16 bytes
   used). Put module variables in `PSECT udata_bank0` or `udata_bank1`.
5. Routines should return with **bank 0 selected**. `uart_*` and `proto_*` use FSR.
6. Do not add code to the ISR without telling Bil-1. Set a flag and do the work in
   the main loop.
7. No software delay loops in the main loop. Use the 10 ms tick (`F_TICK`) or 1 s (`F_SEC`).
8. In a macro argument, write a comma as `2Ch` (`PUTC ','` does not assemble).

## Alarm logic (`alarm.asm`)

- Temperature alarm: starts outside `ADC_OK_MIN..ADC_OK_MAX` (64..79 = 2–8 °C), ends only
  inside `ADC_CLR_MIN..ADC_CLR_MAX` (66..78 = 2.7–7.6 °C), so it does not flicker at a limit.
  A broken NTC (ADC 0 or 255) is out of range, so it raises the alarm too.
- Door alarm: the door must be open `DOOR_ALARM_SEC` seconds (30 s; 3 s in the test build).
- Mute (`$M#` or button): `alarm_on` goes to 0 at once, `alarm_cond` stays 1 (LED stays on).
  The mute ends when the problem is gone, so the next problem sounds again. A mute while
  there is no problem does nothing. This is the same behaviour as the GUI's `mock_pic.py`.
- Evaluated once per second, after the ADC sample and before logging and telemetry.
- GPIO module (EE): drive the buzzer from `alarm_on`, red LED from `alarm_cond`, green LED
  from `NOT alarm_cond`. Fan speed is not changed by the alarm; it follows `$F` only.

## Contract for the EEPROM/RTC module (Bil-3)

Agreed interface so `i2c.asm` / `log.asm` can be dropped in without changing the rest.

**Pins and peripherals**

- I2C uses the MSSP on **RC3 (SCL) / RC4 (SDA)**, 100 kHz: `SSPADD = 9` at 4 MHz.
  External pull-ups: 2 × 4.7 kΩ to +5 V (from the BOM).
- RC6/RC7 belong to the USART. Set TRIS bits with `bsf` only (never `movwf TRISC`).
- 24LC256: control byte `0xA0`/`0xA1` (A0–A2 and WP tied to GND). DS3231: `0xD0`/`0xD1`.

**Routines Bil-3 provides** (all called from the main loop, never from the ISR;
each returns with bank 0 selected):

| Routine | Called from | Job |
|---|---|---|
| `log_init` | `sys_init`, after `uart_init` | I2C init, read the EEPROM header (write pointer) |
| `log_second` | 1 s section, **before** telemetry | Count seconds; when a log interval is due, read the RTC and write one record (uses `adc_value`) |
| `log_dump_step` | command section, while `CMD_EEDUMP` is set | Send **one** record per call (see the `CMD_EEDUMP` steps above); after the last one call `proto_send_end` and clear `CMD_EEDUMP` |

Implemented in `i2c.asm` + `log.asm` and called from `main.asm` (the test build keeps
its two fixed `$E#` records instead of `log_dump_step`, because the simulator has no
I2C devices). Temperature limits are shared in `config.inc` as `ADC_OK_MIN`/`ADC_OK_MAX`
(64..79 = 2–8 °C), used by both `alarm.asm` and `log.asm`.

Memory after integration: 953 of 8192 words (all in page 0, no `PAGESEL` needed);
bank 0 has 16 bytes left, so new modules should put their variables in bank 1.

**Record storage** (inside the EEPROM; Bil-3's choice, suggested):
8 bytes per record = one aligned write that never crosses a 64-byte page:
`FLAGS, YY, MM, DD, hh, mm, ss, ADC` (date/time in BCD as read from the DS3231,
ADC = raw 8-bit `adc_value`, **not** °C; the PC converts). Only `hh, mm, ss, ADC`
go to the PC, in the existing `$R:HH:MM:SS,aaa#` packet. The PC protocol is fixed in
[`docs/packet_protocol.md`](../docs/packet_protocol.md): `$E#` asks for history,
`$END#` ends it. Do not add a second history format.

**Timing:** one I2C byte at 100 kHz is about 90 µs, so polling the MSSP is fine. The
24LC256 write cycle is up to 5 ms: write at most one record per `log_second` call and
do not poll for the write to finish in a loop longer than that.

## Project settings that matter

Both are already set in `nbproject/configurations.xml`. Check them if you make a new project:

- pic-as Global Options > Additional options: `-Wl,-presetVec=0h,-pintVec=04h`
- pic-as Assembler > Preprocess assembly files (`-xassembler-with-cpp`): **on**

## Tests (MPLAB X simulator, no hardware needed)

```
python firmware/test/sim_test.py
```

The script builds a test variant (`-DPROTO_SELFTEST`) and runs it in the simulator via
`mdb`. PC commands are sent into the simulated UART at 9600 baud using an SCL
`packetin` stimulus, so the RX interrupt really runs. Every line the PIC sends is
checked with the GUI's own `protocol.parse_line`. It checks:

- telemetry format/length and values from other modules
- `$F` (valid and invalid inputs), `$M` and `$E`
- `$R`/`$END` (the test build answers `$E` with two fixed records; the normal build does not)
- `cmd_flags`, and that there are no RX overflow/framing errors
- Timer1: 10 consecutive ticks are exactly 10,000 cycles (10.000 ms), so there is no drift
- Alarm logic: 12 phases of temperature/door/mute values, every second's `A:` compared
  with a Python model (limits, hysteresis, mute, door delay; 3 s in the test build)

Last result: **all checks pass**. RD0 toggles every tick as a heartbeat (pin is tentative).
