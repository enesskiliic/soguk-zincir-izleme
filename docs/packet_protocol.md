# PC ↔ PIC Packet Protocol

Defined by the GUI (`protocol.py`, Bil-2) and implemented in the firmware
(`firmware/soguk_zincir.X/protocol.asm`, Bil-1). Both sides are checked against each
other by `firmware/test/sim_test.py`.

## Link

| Setting | Value |
|---|---|
| Interface | PIC16F877 hardware USART (RC6 = TX, RC7 = RX) → USB-UART (5 V) |
| Format | 9600 baud, 8 data bits, no parity, 1 stop bit (8N1), no flow control |
| Baud error | SPBRG = 103, BRGH = 1 @ 16 MHz → 9615 baud (+0.16 %) |

## Framing

Every packet is ASCII: `'$'` + body + `'#'` + `'\n'`.

- `$` always starts a new packet. If a `#` is lost, only that packet is lost.
- Bytes outside a packet (`\r`, `\n`, noise) are ignored by the PIC.
- Packets that are invalid in any way (unknown type, wrong length, non-digit, out of range,
  body longer than 13 chars) are dropped silently. The PC sees the effect in the next telemetry.
- Numbers are decimal with leading zeros, so each packet type has a fixed length.

## PIC → PC

| Packet | Example | Length | When |
|---|---|---|---|
| Telemetry | `$T:142,D:0,A:1,F:080,C:1#\n` | 26 B | every 1 s (Timer1, 100 × 10 ms) |
| History record | `$R:12:34:56,142#\n` | 17 B | after `$E#`, one per logged sample |
| History end | `$END#\n` | 6 B | after the last record |

Telemetry fields:

| Field | Range | Meaning | Firmware variable (writer) |
|---|---|---|---|
| `T:aaa` | 000–255 | NTC voltage, 8-bit ADC (ADRESH, left-justified); PC converts to °C | `adc_value` (ADC module) |
| `D:d` | 0/1 | door: 0 = closed, 1 = open | `door_open` (GPIO module) |
| `A:a` | 0/1 | buzzer enabled: 1 when an alarm condition is active and unmuted | `alarm_on` (`alarm.asm`) |
| `F:fff` | 000–100 | fan PWM duty in % | `fan_pct` (set by `$F`, read by PWM module) |
| `C:c` | 0/1 | active alarm condition: temperature outside 2–8 °C or door open, including while muted | `alarm_cond` (`alarm.asm`) |

The GUI uses `A:` for the alarm indicator when an older firmware omits `C:`.

Record fields: `HH:MM:SS` from the DS3231 (BCD, 24 h) and the 8-bit ADC value at that time.

## PC → PIC

| Command | Example | Effect in firmware |
|---|---|---|
| `$Fnnn#` | `$F075#` | `fan_pct = nnn`, sets `CMD_FAN`. Must be exactly 3 digits, 000–100. |
| `$M#` | `$M#` | sets `CMD_MUTE` (same action as the mute button) |
| `$E#` | `$E#` | sets `CMD_EEDUMP`. EEPROM module sends `$R…` records, then `$END#` |
| `$SYYMMDDhhmmss#` | `$S261210143005#` | sets the DS3231 clock (BCD, 24 h). Exactly 12 digits, else ignored. The GUI sends it with the PC time on every connect |

The PC may end commands with `\n` or `\r\n`; both are ignored.

## Timing

- Telemetry is 26 bytes ≈ 27 ms on the wire at 9600 baud. Transmission is interrupt driven
  (32-byte TX ring buffer), so the main loop never waits for the UART.
- If the TX buffer has no room for a whole telemetry packet (only while a history dump is
  running), that second's telemetry is skipped instead of blocking.
- History dump: 17 B per record ≈ 18 ms, i.e. about 55 records per second.
