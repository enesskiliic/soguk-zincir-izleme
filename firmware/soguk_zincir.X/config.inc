; =============================================================================
; config.inc - Project-wide constants (Cold Chain Monitor, PIC16F877A)
; Included by every .asm file. Change clock/baud/pins here only.
; =============================================================================

#ifndef CONFIG_INC
#define CONFIG_INC

; ---- Clock ------------------------------------------------------------------
; 4 MHz crystal -> Fcy = Fosc/4 = 1 MHz -> 1 instruction cycle = 1 us
FOSC_HZ         EQU 4000000

; ---- Timer1 : 10 ms system tick -------------------------------------------
; Prescaler 1:1, internal clock -> 1 count = 1 us -> 10 ms = 10000 counts.
; The ISR stops Timer1 for TMR1_STOP_CYCLES cycles while it ADDS the preload
; to the running counter (this keeps interrupt latency from drifting the tick).
TICK_COUNTS        EQU 10000
TMR1_STOP_CYCLES   EQU 7
TMR1_RELOAD        EQU 65536 - TICK_COUNTS + TMR1_STOP_CYCLES

; Ticks per second (100 x 10 ms = 1 s) - used for periodic telemetry
TICKS_PER_SEC   EQU 100

; ---- UART : 9600 baud, 8N1 ------------------------------------------------
; BRGH = 1 : SPBRG = Fosc / (16 * baud) - 1 = 4e6 / 153600 - 1 = 25.04 -> 25
; Actual baud = 4e6 / (16 * 26) = 9615 (+0.16 % error)
UART_SPBRG      EQU 25

; RX ring buffer size (must be a power of 2)
RX_BUF_SIZE     EQU 16
RX_BUF_MASK     EQU RX_BUF_SIZE - 1

; ---- flags (bits of the 'sys_flags' byte in common RAM) --------------------
F_TICK          EQU 0           ; set every 10 ms by the Timer1 ISR
F_SEC           EQU 1           ; set every 1 s by the Timer1 ISR
F_RX_OVF        EQU 2           ; RX ring buffer overflowed (byte dropped)
F_RX_ERR        EQU 3           ; UART framing/overrun error happened

; ---- Pins (TENTATIVE - confirm with the EE team) ---------------------------
; RD0 : heartbeat output, toggles every 10 ms tick (scope / simulator check)
HEARTBEAT_BIT   EQU 0           ; PORTD bit

#endif
