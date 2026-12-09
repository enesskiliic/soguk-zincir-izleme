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
| `../test/sim_test.py` | Bil-1 | Simulator tests (see below) |

Packet format: [`docs/packet_protocol.md`](../docs/packet_protocol.md).

## How other modules connect (integration contract)

Shared variables are in bank 0 and declared in `main.asm`. Use `GLOBAL name` to access them.

| Variable | Written by | Read by |
|---|---|---|
| `adc_value` | ADC module: 8-bit NTC reading (ADRESH, left-justified) | telemetry |
| `door_open` | GPIO module: 0 closed / 1 open | telemetry, alarm logic |
| `alarm_on` | alarm logic: 0 / 1 | telemetry, LED/buzzer |
| `fan_pct` | `$F` command (0–100 %) | PWM module, telemetry |
| `cmd_flags` | packet parser | owner of each bit clears it after acting |

`cmd_flags` bits (see `config.inc`):

- `CMD_FAN`: the PWM module applies `fan_pct`. Also set once at reset (default 50 %).
- `CMD_MUTE`: the alarm logic silences the buzzer. The mute button should do the same.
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

Last result: **all checks pass**. RD0 toggles every tick as a heartbeat (pin is tentative).
