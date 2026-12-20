; =============================================================================
; config.inc - Project-wide constants (Cold Chain Monitor, PIC16F877)
; Included by every .asm file. Change clock/baud/pins here only.
; =============================================================================

#ifndef CONFIG_INC
#define CONFIG_INC

; ---- Clock ------------------------------------------------------------------
; 16 MHz crystal -> Fcy = Fosc/4 = 4 MHz -> 1 instruction cycle = 250 ns
FOSC_HZ         EQU 16000000

; ---- Timer1 : 10 ms system tick -------------------------------------------
; Prescaler 1:1, internal clock -> 10 ms = 40000 counts.
; The ISR stops Timer1 for TMR1_STOP_CYCLES cycles while it ADDS the preload
; to the running counter (this keeps interrupt latency from drifting the tick).
TICK_COUNTS        EQU FOSC_HZ / 400
TMR1_STOP_CYCLES   EQU 7
TMR1_RELOAD        EQU 65536 - TICK_COUNTS + TMR1_STOP_CYCLES

; Ticks per second (100 x 10 ms = 1 s) - used for periodic telemetry
TICKS_PER_SEC   EQU 100

; ---- UART : 9600 baud, 8N1 ------------------------------------------------
; BRGH = 1: SPBRG = Fosc / (16 * baud) - 1 = 103 for 9600.
; Actual baud = 9615 (+0.16 % error).
UART_SPBRG      EQU (FOSC_HZ / (16 * 9600)) - 1
I2C_SSPADD      EQU (FOSC_HZ / (4 * 100000)) - 1

; Ring buffer sizes (must be powers of 2). One slot is always kept empty,
; so a buffer holds SIZE-1 bytes.
RX_BUF_SIZE     EQU 16
RX_BUF_MASK     EQU RX_BUF_SIZE - 1
TX_BUF_SIZE     EQU 32          ; > longest packet, so one packet never blocks
TX_BUF_MASK     EQU TX_BUF_SIZE - 1

; ---- Packet protocol (see docs/packet_protocol.md) ------------------------
PK_MAX_LEN      EQU 13          ; max chars between '$' and '#' ($SYYMMDDhhmmss#)
TELEM_LEN       EQU 26          ; "$T:aaa,D:d,A:a,F:fff,C:c#\n"
RECORD_LEN      EQU 17          ; "$R:HH:MM:SS,aaa#\n"
FAN_MAX_PCT     EQU 100
FAN_DEFAULT_PCT EQU 50          ; fan duty after reset until PC sends $F

; ---- Temperature limits as 8-bit ADC values --------------------------------
; NTC 10k B3950 high side, 10k low side, ADRESH. Matches protocol.py's
; adc_to_celsius(): 64 -> 2.3 C, 79 -> 8.0 C, 80 -> 8.4 C. 2-8 C = 64..79.
; Out of range when adc_value < ADC_OK_MIN or adc_value > ADC_OK_MAX.
ADC_OK_MIN      EQU 64
ADC_OK_MAX      EQU 79

; ---- flags (bits of the 'sys_flags' byte in common RAM) --------------------
F_TICK          EQU 0           ; set every 10 ms by the Timer1 ISR
F_SEC           EQU 1           ; set every 1 s by the Timer1 ISR
F_RX_OVF        EQU 2           ; RX ring buffer overflowed (byte dropped)
F_RX_ERR        EQU 3           ; UART framing/overrun error happened

; ---- command flags (bits of 'cmd_flags', set by protocol.asm) --------------
; The module that owns the action clears the flag after handling it.
CMD_FAN         EQU 0           ; $Fnnn# : new value in fan_pct   -> PWM module
CMD_MUTE        EQU 1           ; $M#    : mute the alarm         -> alarm logic
CMD_EEDUMP      EQU 2           ; $E#    : send EEPROM history    -> Bil-3 log
CMD_SETTIME     EQU 3           ; $S...# : new time in set_yy..set_ss -> log_set_time

; ---- Pins (wiring table: firmware/README.md, "For the EE team") ----------
; Fixed by the peripherals: RA0/AN0 NTC, RC2/CCP1 fan PWM, RC3/RC4 I2C,
; RC6/RC7 UART. The bits below can be moved if the board needs it.
DOOR_BIT        EQU 0           ; PORTB: door switch, high = open
MUTE_BTN_BIT    EQU 1           ; PORTB: mute button to GND
HEARTBEAT_BIT   EQU 0           ; PORTD: toggles every 10 ms (scope check)
LED_RED_BIT     EQU 1           ; PORTD: red LED   = problem
LED_GREEN_BIT   EQU 2           ; PORTD: green LED = all good
BUZZER_BIT      EQU 3           ; PORTD: buzzer via BC337

#endif
