# Firmware (PIC16F877A, pure assembly, PIC-AS)

The firmware is complete: every module is written, connected and tested in the simulator.
What is left is building the circuit and testing on real hardware.

Open `soguk_zincir.X` in MPLAB X (File > Open Project). Toolchain: XC8 v3.10 pic-as,
DFP `PIC16Fxxx_DFP 1.8.167`, 4 MHz XT crystal.

---

## For the EE team: wiring

Build the circuit exactly like this table and the code works without changes.
(If a pin must move, change only the `..._BIT` lines in `config.inc` and tell Bil-1.)

| PIC pin | Connect to | Parts (from the BOM) |
|---|---|---|
| 1 MCLR | 10 kΩ to +5 V, reset button from pin 1 to GND | 10 kΩ, push button |
| 11, 32 VDD / 12, 31 VSS | +5 V / GND, one 100 nF from each VDD to GND close to the chip | 2 × 100 nF |
| 13, 14 OSC1/OSC2 | 4 MHz crystal, each leg 22 pF to GND | crystal, 2 × 22 pF |
| 2 RA0/AN0 | NTC divider: +5 V → NTC → **RA0** → 10 kΩ (1 %) → GND | NTC 10K B3950, 10 kΩ 1 % |
| 33 RB0 | Door microswitch: RB0 → switch → GND. Door closed = switch pressed | microswitch, 10 kΩ to +5 V (optional, internal pull-up is on) |
| 34 RB1 | Mute button: RB1 → button → GND | push button, 10 kΩ to +5 V (optional) |
| 20 RD1 | Red LED: RD1 → 330 Ω → LED → GND | red LED, 330 Ω |
| 21 RD2 | Green LED: RD2 → 330 Ω → LED → GND | green LED, 330 Ω |
| 22 RD3 | Buzzer: RD3 → 1 kΩ → BC337 base; emitter → GND; buzzer between +5 V and collector | BC337, 1 kΩ, active buzzer |
| 17 RC2/CCP1 | Fan: RC2 → 220 Ω → IRLZ44N gate, 100 kΩ gate → GND; source → GND; fan between +5 V and drain; 1N5819 across the fan (stripe to +5 V); 470 µF across the fan supply | IRLZ44N, 220 Ω, 100 kΩ, 1N5819, 470 µF |
| 18 RC3 / 23 RC4 | I2C SCL / SDA to DS3231 and 24LC256, each line 4.7 kΩ to +5 V | 2 × 4.7 kΩ |
| 25 RC6 TX / 26 RC7 RX | USB-TTL (CH340): RC6 → module **RX**, RC7 → module **TX**, GND → GND | CH340 module set to **5 V** |
| 19 RD0 | Optional: scope test point, toggles every 10 ms (shows the PIC is running) | — |

24LC256 (DIP-8): pins 1, 2, 3 (A0–A2), 4 (VSS) **and 7 (WP)** to GND, 8 to +5 V, 5 SDA, 6 SCL,
100 nF from pin 8 to GND. If WP is left open the EEPROM will not save anything.

DS3231 module: VCC, GND, SDA, SCL. With the non-rechargeable CR2032 from the BOM, check the
module: many cheap ones (ZS-042) have a charging diode + resistor next to the battery holder.
Remove that resistor or diode, otherwise the battery can swell.

Supply: 5 V 2 A adapter, 100 µF and 10 µF across the supply on the breadboard.

**What should happen at power-up:** green LED on, the PC program shows the temperature
every second. Open the door for more than 30 s → red LED + beeping buzzer. Press the mute
button → buzzer stops, red LED stays on until the problem is gone. The fan starts at 50 %.

**First hardware checks if something does not work:**
1. RD0 toggles (scope/LED) → the PIC and crystal run. If not: crystal, MCLR, power.
2. No data on the PC → swap TX/RX, check the CH340 is set to 5 V and the baud is 9600.
3. Temperature shows about −40 or +150 °C → the NTC or the 10 kΩ is not connected.
4. History stays empty → WP of the 24LC256 not on GND, or I2C pull-ups missing.

---

## Files

| File | Owner | Purpose |
|---|---|---|
| `config.inc` | shared | Clock, Timer1, baud rate, limits, flag bits, **pins** |
| `main.asm` | Bil-1 | Vectors, ISR (context save), shared state, init, main loop |
| `uart.asm` | Bil-1 | USART 9600 8N1, interrupt-driven RX and TX ring buffers |
| `protocol.asm` | Bil-1 | Packet parser (`$F`, `$M`, `$E`, `$S`) and packet output (`$T`, `$R`, `$END`) |
| `alarm.asm` | Bil-1 | Alarm decision: temperature limits with hysteresis, door delay, mute |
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
- **Alarm:** temperature outside 2–8 °C (ADC 64..79; ends only back inside 66..78 = 2.7–7.6 °C,
  so it does not flicker at a limit), or the door open ≥ 30 s. A broken NTC also gives an alarm.
  Mute (PC or button) stops the buzzer until the problem is gone. Same behaviour as `mock_pic.py`.
- **Fan:** PWM 10 kHz on RC2, duty = `fan_pct` %, set only from the PC (`$F`), 50 % after reset.

## Shared variables (bank 0, declared in `main.asm`)

| Variable | Written by | Read by |
|---|---|---|
| `adc_value` | `io_adc_sample` (ADRESH, left-justified) | alarm, log, telemetry |
| `door_open` | `io_inputs`: 0 closed / 1 open | alarm, log, telemetry |
| `alarm_cond` | `alarm.asm`: 1 = problem exists (also while muted) | red/green LED |
| `alarm_on` | `alarm.asm`: 1 = sounding (problem and not muted) | buzzer, log, telemetry `A:` |
| `fan_pct` | `$F` command (0–100 %) | `io_apply_fan`, telemetry |
| `cmd_flags` | packet parser, mute button | handler of each bit clears it |

`cmd_flags` bits: `CMD_FAN` → `io_apply_fan`, `CMD_MUTE` → `alarm_mute`,
`CMD_EEDUMP` → `log_dump_step` (one record per main-loop pass, then `$END#`),
`CMD_SETTIME` → `log_set_time` (writes `set_yy..set_ss` to the DS3231).

## Rules for changing the code

1. Every file starts with `PROCESSOR 16F877A`, `#include <xc.inc>`, `#include "config.inc"`
   and declares the psects like `uart.asm`. New files must be added to the project (Source Files).
2. Export routines with `GLOBAL name` (in both the defining and the calling file).
3. Common RAM (0x70–0x7F) is for the ISR only. **Bank 0 is full (2 bytes left)**: put new
   variables in `PSECT udata_bank1` and use `BANKSEL` / `BANKMASK()`.
4. Routines return with bank 0 selected. No work inside the ISR: set a flag, work in the main loop.
5. No long delay loops in the main loop (longest today: ~12 ms once a minute for the EEPROM write).
6. Set TRIS bits with `bsf`/`bcf` only, never `movwf TRISC` (RC2–RC7 belong to different modules).
7. In a macro argument, write a comma as `2Ch` (`PUTC ','` does not assemble).

Memory: 1152 of 8192 words (all in page 0, no `PAGESEL` needed).

## Project settings that matter

Both are already set in `nbproject/configurations.xml`. Check them if you make a new project:

- pic-as Global Options > Additional options: `-Wl,-presetVec=0h,-pintVec=04h`
- pic-as Assembler > Preprocess assembly files (`-xassembler-with-cpp`): **on**

## Tests (MPLAB X simulator, no hardware needed)

```
python firmware/test/sim_test.py
```

Builds a test variant (`-DPROTO_SELFTEST`) and runs it in the simulator via `mdb`. PC
commands go into the simulated UART at 9600 baud (SCL `packetin`), and every line the PIC
sends is checked with the GUI's own `protocol.parse_line`. In the test build the door,
button and ADC are not read from pins (the test writes `door_open`/`adc_value`), the
door delay is 3 s, and `$E` is answered with two fixed records (no I2C in the simulator).

- telemetry format and length; `$F` (valid/invalid), `$M`, `$E`, `$S` (valid/invalid)
- fan PWM duty register follows `$F`; `$S` time arrives as BCD; all `cmd_flags` handled
- Timer1: 10 consecutive ticks are exactly 10,000 cycles (10.000 ms), no drift
- alarm: 12 phases of temperature/door/mute values, every second's `A:` compared with a
  Python model (limits, hysteresis, mute, door delay)

Not covered by the simulator (check on hardware): I2C (RTC/EEPROM), real ADC values,
door/button pins, LEDs, buzzer, fan.

Last result: **all checks pass**.
