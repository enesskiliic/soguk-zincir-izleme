# Firmware (PIC16F877A, pure assembly, PIC-AS)

Open `soguk_zincir.X` in MPLAB X (File > Open Project). Toolchain: XC8 v3.10 pic-as,
DFP `PIC16Fxxx_DFP 1.8.167`, 4 MHz XT crystal.

## Files

| File | Owner | Purpose |
|---|---|---|
| `config.inc` | shared | Clock, Timer1 reload, baud rate, flag bits, pin assignments |
| `main.asm` | Bil-1 | Vectors, ISR (context save), init, main loop |
| `uart.asm` | Bil-1 | USART 9600 8N1, interrupt RX ring buffer, `uart_getc` / `uart_putc` |

## Project settings that matter

Both are already set in `nbproject/configurations.xml`. Check them if you make a new project:

- pic-as Global Options > Additional options: `-Wl,-presetVec=0h,-pintVec=04h`
- pic-as Assembler > Preprocess assembly files (`-xassembler-with-cpp`): **on**

## Rules for adding a module (e.g. `i2c.asm`, `adc.asm`)

1. Start the file with `PROCESSOR 16F877A`, `#include <xc.inc>`, `#include "config.inc"`.
2. Declare the shared psects exactly as in `uart.asm`, put code in `PSECT code`.
3. Export routines with `GLOBAL name` (in both the defining and the calling file).
4. **Common RAM (0x70-0x7F) is reserved for the ISR and shared state** (10 of 16 bytes
   used). Put module variables in `PSECT udata_bank0`.
5. Routines should return with **bank 0 selected**.
6. Do not add code to the ISR without telling Bil-1. Set a flag in `sys_flags`
   or add a new flag in `config.inc` and do the work in the main loop.
7. No software delay loops in the main loop. Use the 10 ms tick (`F_TICK`) or 1 s (`F_SEC`).

## Timing (verified in the MPLAB simulator)

- Timer1 interrupt period: **10,000 cycles = 10.000 ms** (measured between consecutive ISR entries).
- `F_TICK` is set every 10 ms, `F_SEC` every 100 ticks.
- RD0 toggles every tick (heartbeat, 50 Hz square wave on a scope). The pin is tentative.

## Current behaviour (milestone 5 Dec)

Every byte received on RX is echoed back on TX. This will be replaced by the packet
parser once the packet table in `docs/` is agreed.
