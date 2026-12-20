# Firmware (PIC16F877, pure assembly, PIC-AS)

Open `soguk_zincir.X` in MPLAB X (File > Open Project). Toolchain: XC8 v3.10 pic-as,
DFP `PIC16Fxxx_DFP 1.8.167`, 16 MHz crystal in HS mode. The ready-to-program
image is [soguk_zincir.hex](hex/soguk_zincir.hex). Select PIC16F877 in ZEPPP.

---

## Pin map (what the firmware expects)

Defined in `config.inc`. If the circuit uses other pins, change the `..._BIT` lines there.

| PIC pin | Use | Firmware |
|---|---|---|
| RA0/AN0 | NTC divider (+5 V → NTC → RA0 → 10 kΩ → GND) | `adc_value` = ADRESH |
| RB0 | Door switch to GND, high = door open (internal pull-up on) | `door_open` |
| RB1 | Mute button to GND, low = pressed | sets `CMD_MUTE` |
| RB3/PGM | Low-voltage programming input (DIP pin 36), external 10 kΩ pull-down to GND | LVP enabled |
| RD1 / RD2 | Red / green LED, active high | `alarm_cond` |
| RD3 | Buzzer driver, active high, beeps 0.5 s on / off | `alarm_on` |
| RC2/CCP1 | Fan PWM 10 kHz, active high | duty = `fan_pct` % |
| RC3 / RC4 | I2C SCL / SDA (DS3231 0xD0, 24LC256 0xA0) | `i2c.asm` |
| RC6 / RC7 | UART TX / RX, 9600 8N1 | `uart.asm` |
| RD0 | Heartbeat, toggles every 10 ms (optional test point) | `main.asm` |

---

## Files

| File | Owner | Purpose |
|---|---|---|
| `config.inc` | shared | Clock, Timer1, baud rate, limits, flag bits, **pins** |
| `main.asm` | Bil-1 | Vectors, ISR (context save), shared state, init, main loop |
| `uart.asm` | Bil-1 | USART 9600 8N1, interrupt-driven RX and TX ring buffers |
| `protocol.asm` | Bil-1 | Packet parser (`$F`, `$M`, `$E`, `$S`) and packet output (`$T`, `$R`, `$END`) |
| `alarm.asm` | Bil-1 | Alarm decision: temperature limits, door state, mute |
| `io.asm` | Bil-1 | NTC ADC, fan PWM, door/button debounce, LEDs, buzzer |
| `i2c.asm`, `log.asm` | Bil-3 | MSSP I2C, DS3231 + 24LC256 logging, history dump, set time |
| `../test/sim_test.py` | Bil-1 | Simulator tests (see below) |

Packet format: [`docs/packet_protocol.md`](../docs/packet_protocol.md).

## What the firmware does

- **Every 10 ms** (Timer1 interrupt): debounce door switch and mute button (50 ms), drive LEDs and buzzer.
- **Every 1 s:** read the NTC (AN0, 8 bit) → alarm check → EEPROM log → telemetry `$T` to the PC.
- **EEPROM log:** one 8-byte record every 60 s, plus one at once when the door or alarm changes.
  Records have date + time from the DS3231. Logging stops when the EEPROM is full (~4000 records, ~68 h).
- **Commands from the PC:** `$F` fan speed, `$M` mute, `$E` send history, `$S` set the clock.
  The PC program sends `$S` with the PC time every time it connects, so the clock never
  needs to be set by hand.
- **Alarm:** temperature outside 2–8 °C (ADC 64..79 inclusive) or the door open.
  When the door is closed and the temperature is in range, the condition clears at the next sample.
  Mute (PC or button) silences the buzzer until the condition clears. The LED and GUI
  stay red while the condition is active.
- **Fan:** PWM 10 kHz on RC2, duty = `fan_pct` %, set only from the PC (`$F`), 50 % after reset.

## Shared variables (bank 0, declared in `main.asm`)

| Variable | Written by | Read by |
|---|---|---|
| `adc_value` | `io_adc_sample` (ADRESH, left-justified) | alarm, log, telemetry |
| `door_open` | `io_inputs`: 0 closed / 1 open | alarm, log, telemetry |
| `alarm_cond` | `alarm.asm`: 1 = problem exists (also while muted) | red/green LED, telemetry `C:` |
| `alarm_on` | `alarm.asm`: 1 = sounding (problem and not muted) | buzzer, log, telemetry `A:` |
| `fan_pct` | `$F` command (0–100 %) | `io_apply_fan`, telemetry |
| `cmd_flags` | packet parser, mute button | handler of each bit clears it |

`cmd_flags` bits: `CMD_FAN` → `io_apply_fan`, `CMD_MUTE` → `alarm_mute`,
`CMD_EEDUMP` → `log_dump_step` (one record per main-loop pass, then `$END#`),
`CMD_SETTIME` → `log_set_time` (writes `set_yy..set_ss` to the DS3231).

## Rules for changing the code

1. Every file starts with `PROCESSOR 16F877`, `#include <xc.inc>`, `#include "config.inc"`
   and declares the psects like `uart.asm`. New files must be added to the project (Source Files).
2. Export routines with `GLOBAL name` (in both the defining and the calling file).
3. Common RAM (0x70–0x7F) is for the ISR only. **Bank 0 is full (2 bytes left)**: put new
   variables in `PSECT udata_bank1` and use `BANKSEL` / `BANKMASK()`.
4. Routines return with bank 0 selected. No work inside the ISR: set a flag, work in the main loop.
5. No long delay loops in the main loop (longest today: ~12 ms once a minute for the EEPROM write).
6. Set TRIS bits with `bsf`/`bcf` only, never `movwf TRISC` (RC2–RC7 belong to different modules).
7. In a macro argument, write a comma as `2Ch` (`PUTC ','` does not assemble).

Memory: 1120 of 8192 words (all in page 0, no `PAGESEL` needed).

## Project settings that matter

Both are already set in `nbproject/configurations.xml`. Check them if you make a new project:

- pic-as Global Options > Additional options: `-Wl,-presetVec=0h,-pintVec=04h`
- pic-as Assembler > Preprocess assembly files (`-xassembler-with-cpp`): **on**

## Tests (gpsim, no hardware needed)

```
python firmware/test/sim_test.py
```

Requires gpsim with its standard modules and the XC8 toolchain above. The simulator
sends PC commands at 9600 baud and checks PIC responses with the GUI's packet parser.
The `PROTO_SELFTEST` build supplies two fixed history records for `$E`. The production
build exercises the ADC on AN0, door on RB0, LED pins, mute, and the 10 ms Timer1
tick at 16 MHz. Physical wiring, NTC accuracy and the RTC/EEPROM bus require a board test.
