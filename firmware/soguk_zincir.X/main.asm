; =============================================================================
; main.asm - Cold Chain (Vaccine Fridge) Monitor & Data Logger
; MCU     : PIC16F877A @ 4 MHz (XT crystal)
; Tool    : MPLAB X + XC8 PIC-AS (pure assembly)
; Owner   : Bil-1 (interrupts, Timer1, UART, packet handling, integration)
;
; Contents: reset/interrupt vectors, ISR with context saving, shared system
;           state, system init, main loop (driven by flags set in the ISR).
;
; Linker options needed (Project Properties > pic-as Global Options >
; Additional options):   -Wl,-presetVec=0h,-pintVec=04h
; =============================================================================

        PROCESSOR 16F877A
#include <xc.inc>
#include "config.inc"

; ---- Configuration bits ----------------------------------------------------
        CONFIG FOSC = XT        ; 4 MHz crystal
        CONFIG WDTE = OFF       ; watchdog off
        CONFIG PWRTE = ON       ; power-up timer on
        CONFIG BOREN = ON       ; brown-out reset on
        CONFIG LVP = OFF        ; RB3 is normal I/O (needed for HV programming)
        CONFIG CPD = OFF
        CONFIG WRT = OFF
        CONFIG CP = OFF

; ---- Psect declarations (shared with the other modules) --------------------
        PSECT udata_shr,global,class=COMMON,space=1,delta=1,noexec
        PSECT udata_bank0,global,class=BANK0,space=1,delta=1,noexec
        PSECT code,global,class=CODE,delta=2

; ---- Symbols shared between modules ---------------------------------------
        GLOBAL sys_flags, tick_count
        GLOBAL adc_value, door_open, alarm_on, alarm_cond, fan_pct, cmd_flags
        GLOBAL rx_buf, rx_head, rx_tail
        GLOBAL tx_buf, tx_head, tx_tail
        GLOBAL uart_init, uart_getc, uart_putc
        GLOBAL proto_init, proto_rx_byte, proto_send_telemetry
        GLOBAL log_init, log_second, log_dump_step      ; log.asm (Bil-3)
        GLOBAL log_set_time
        GLOBAL alarm_init, alarm_second, alarm_mute     ; alarm.asm
        GLOBAL io_init, io_inputs, io_outputs, io_adc_sample, io_apply_fan ; io.asm
#ifdef PROTO_SELFTEST
        GLOBAL proto_send_record, proto_send_end
        GLOBAL rec_hh, rec_mm, rec_ss, rec_adc
        GLOBAL main_loop, isr_tmr1_reload       ; breakpoints for sim_test.py
#endif

; =============================================================================
; Common RAM (0x70-0x7F): visible from every bank, so the ISR can use it
; before it selects a bank. Only 16 bytes - keep it for ISR/shared state.
; =============================================================================
        PSECT udata_shr
w_save:         DS 1            ; ISR context: W
status_save:    DS 1            ; ISR context: STATUS (nibble-swapped)
pclath_save:    DS 1            ; ISR context: PCLATH
fsr_save:       DS 1            ; ISR context: FSR (ring buffers use FSR)
sys_flags:      DS 1            ; F_TICK, F_SEC, F_RX_OVF, F_RX_ERR
tick_count:     DS 1            ; 10 ms ticks inside the current second
isr_tmp:        DS 1            ; scratch for ISR only

; =============================================================================
; Shared system state (bank 0). This is the contract between modules:
;   writer                  variable      reader
;   ADC module (EE)      -> adc_value  -> telemetry ($T)
;   GPIO module (EE)     -> door_open  -> telemetry, alarm logic
;   alarm logic          -> alarm_on   -> telemetry (A:), buzzer
;   alarm logic          -> alarm_cond -> red/green LED
;   protocol ($F)        -> fan_pct    -> io.asm (PWM), telemetry
;   protocol ($F/$M/$E)  -> cmd_flags  -> PWM / alarm / EEPROM modules
; =============================================================================
        PSECT udata_bank0
adc_value:      DS 1            ; NTC reading, 8-bit (ADRESH, left-justified)
door_open:      DS 1            ; 0 = closed, 1 = open
alarm_on:       DS 1            ; 1 = alarm sounding (problem and not muted)
alarm_cond:     DS 1            ; 1 = problem exists (also while muted)
fan_pct:        DS 1            ; fan duty 0..100 %
cmd_flags:      DS 1            ; CMD_FAN, CMD_MUTE, CMD_EEDUMP

; =============================================================================
; Reset vector (0x0000)
; =============================================================================
        PSECT resetVec,class=CODE,delta=2
resetVec:
        PAGESEL main
        goto    main

; =============================================================================
; Interrupt vector (0x0004)
; Whole ISR lives in this psect (page 0), so no PAGESEL is needed inside it.
; Sources: Timer1 overflow, USART receive, USART transmit.
; =============================================================================
        PSECT intVec,class=CODE,delta=2
intVec:
        ; ---- Context save (order matters: W first, swapf keeps STATUS) ---
        movwf   w_save                  ; W -> common RAM (any bank)
        swapf   STATUS, w               ; swapf does not change STATUS flags
        movwf   status_save
        clrf    STATUS                  ; bank 0, IRP = 0
        movf    PCLATH, w
        movwf   pclath_save
        clrf    PCLATH                  ; page 0 (ISR code is in page 0)
        movf    FSR, w
        movwf   fsr_save

; ---- Timer1 overflow: 10 ms system tick -----------------------------------
isr_tmr1:
        btfss   TMR1IF
        goto    isr_rx

        ; Reload: stop timer, ADD the preload to the counter so the counts
        ; elapsed since overflow (interrupt latency) are not lost.
        ; Stopped for exactly 7 cycles (btfsc+incf is 2 cycles either way).
isr_tmr1_reload:
        bcf     TMR1ON
        movlw   low(TMR1_RELOAD)
        addwf   TMR1L, f
        btfsc   STATUS, 0               ; C: carry from low byte
        incf    TMR1H, f
        movlw   high(TMR1_RELOAD)
        addwf   TMR1H, f
        bsf     TMR1ON
        bcf     TMR1IF

        bsf     sys_flags, F_TICK       ; main loop: 10 ms work
        incf    tick_count, f
        movf    tick_count, w
        xorlw   TICKS_PER_SEC
        btfss   STATUS, 2               ; Z: reached 100 ticks?
        goto    isr_rx
        clrf    tick_count
        bsf     sys_flags, F_SEC        ; main loop: 1 s work (telemetry)

; ---- UART receive: push byte into rx ring buffer ---------------------------
isr_rx:
        btfss   RCIF
        goto    isr_tx

        btfss   OERR                    ; overrun: receiver is locked,
        goto    isr_rx_ferr             ; must reset CREN to recover
        bcf     CREN
        bsf     CREN
        bsf     sys_flags, F_RX_ERR
        goto    isr_rx                  ; RCIF may still be set

isr_rx_ferr:
        btfss   FERR                    ; framing error belongs to the byte
        goto    isr_rx_store            ; on top of the FIFO: read & drop it
        movf    RCREG, w
        bsf     sys_flags, F_RX_ERR
        goto    isr_rx

isr_rx_store:
        movf    RCREG, w                ; reading RCREG clears RCIF
        movwf   isr_tmp

        movf    rx_head, w              ; next = (head + 1) & mask
        addlw   1
        andlw   RX_BUF_MASK
        xorwf   rx_tail, w              ; next == tail -> buffer full
        btfsc   STATUS, 2
        goto    isr_rx_full

        movf    rx_head, w              ; FSR = &rx_buf[head]
        addlw   low(rx_buf)             ; (IRP = 0 already)
        movwf   FSR
        movf    isr_tmp, w
        movwf   INDF

        movf    rx_head, w              ; head = next
        addlw   1
        andlw   RX_BUF_MASK
        movwf   rx_head
        goto    isr_rx                  ; drain FIFO (it holds up to 2 bytes)

isr_rx_full:
        bsf     sys_flags, F_RX_OVF     ; drop byte, report to main loop
        goto    isr_rx

; ---- UART transmit: move one byte from tx ring buffer to TXREG ------------
; TXIF is 1 whenever TXREG is empty, so TXIE decides if we have work.
isr_tx:
        BANKSEL PIE1
        btfss   BANKMASK(PIE1), PIE1_TXIE_POSN
        goto    isr_exit
        BANKSEL PIR1
        btfss   TXIF
        goto    isr_exit

        movf    tx_tail, w
        xorwf   tx_head, w
        btfsc   STATUS, 2               ; tail == head -> nothing left
        goto    isr_tx_empty

        movf    tx_tail, w              ; TXREG = tx_buf[tail]
        addlw   low(tx_buf)
        movwf   FSR
        movf    INDF, w
        movwf   TXREG

        movf    tx_tail, w              ; tail = (tail + 1) & mask
        addlw   1
        andlw   TX_BUF_MASK
        movwf   tx_tail
        goto    isr_exit

isr_tx_empty:
        BANKSEL PIE1
        bcf     BANKMASK(PIE1), PIE1_TXIE_POSN  ; uart_putc turns it on again

; ---- Context restore ------------------------------------------------------
isr_exit:
        movf    fsr_save, w
        movwf   FSR
        movf    pclath_save, w
        movwf   PCLATH
        swapf   status_save, w          ; un-swap STATUS (restores bank)
        movwf   STATUS
        swapf   w_save, f               ; restore W without touching STATUS
        swapf   w_save, w
        retfie

; =============================================================================
; Main program
; =============================================================================
        PSECT code
main:
        call    sys_init

main_loop:
        ; ---- 10 ms tasks -------------------------------------------------
        btfss   sys_flags, F_TICK
        goto    main_sec
        bcf     sys_flags, F_TICK
        BANKSEL PORTD
        movlw   1 << HEARTBEAT_BIT      ; heartbeat: RD0 toggles every 10 ms
        xorwf   PORTD, f
        ; (test build: sim_test.py writes door_open and adc_value itself)
#ifndef PROTO_SELFTEST
        call    io_inputs               ; door + mute button debounce
#endif
        call    io_outputs              ; LEDs, buzzer

main_sec:
        ; ---- 1 s tasks ---------------------------------------------------
        btfss   sys_flags, F_SEC
        goto    main_rx
        bcf     sys_flags, F_SEC
#ifndef PROTO_SELFTEST
        call    io_adc_sample           ; NTC -> adc_value (before the alarm)
#endif
        call    alarm_second            ; alarm_cond / alarm_on from adc + door
        call    log_second             ; RTC + EEPROM record every LOG_PERIOD s
        call    proto_send_telemetry

main_rx:
        ; ---- PC commands: feed one received byte to the packet parser ----
        call    uart_getc               ; C = 1 -> W holds a byte
        btfsc   STATUS, 0
        call    proto_rx_byte           ; sets bits in cmd_flags

        ; ---- Commands: each handler clears its own cmd_flags bit ----------
        ;   CMD_FAN    -> io_apply_fan sets the PWM duty from fan_pct
        ;   CMD_MUTE   -> alarm_mute silences the alarm and clears CMD_MUTE
        ;                 (the mute button sets CMD_MUTE too)
        ;   CMD_EEDUMP -> log_dump_step sends one record per pass, then
        ;                 proto_send_end, and clears CMD_EEDUMP itself
        BANKSEL cmd_flags
        btfsc   cmd_flags, CMD_FAN
        call    io_apply_fan
        BANKSEL cmd_flags
        btfsc   cmd_flags, CMD_MUTE
        call    alarm_mute
        BANKSEL cmd_flags
        btfsc   cmd_flags, CMD_SETTIME  ; $S: write the PC's time to the DS3231
        call    log_set_time

#ifndef PROTO_SELFTEST
        BANKSEL cmd_flags
        btfsc   cmd_flags, CMD_EEDUMP
        call    log_dump_step
#else
        ; ---- Test build only (firmware/test/sim_test.py): answer $E with two
        ; fixed records so the $R/$END packets can be checked without EEPROM.
        BANKSEL cmd_flags
        btfss   cmd_flags, CMD_EEDUMP
        goto    main_loop
        bcf     cmd_flags, CMD_EEDUMP
        movlw   12h                     ; 12:34:56, ADC 142
        movwf   rec_hh
        movlw   34h
        movwf   rec_mm
        movlw   56h
        movwf   rec_ss
        movlw   142
        movwf   rec_adc
        call    proto_send_record
        BANKSEL rec_hh
        movlw   23h                     ; 23:59:07, ADC 7
        movwf   rec_hh
        movlw   59h
        movwf   rec_mm
        movlw   07h
        movwf   rec_ss
        movlw   7
        movwf   rec_adc
        call    proto_send_record
        call    proto_send_end
#endif
        goto    main_loop

; -----------------------------------------------------------------------------
; sys_init - configure ports, shared state, UART, Timer1, enable interrupts
; -----------------------------------------------------------------------------
sys_init:
        clrf    sys_flags
        clrf    tick_count

        ; ---- Shared state ------------------------------------------------
        BANKSEL adc_value
        clrf    adc_value
        clrf    door_open
        clrf    alarm_on
        clrf    alarm_cond
        movlw   FAN_DEFAULT_PCT
        movwf   fan_pct
        clrf    cmd_flags
        bsf     cmd_flags, CMD_FAN      ; io_apply_fan applies the default

        ; ---- Ports -------------------------------------------------------
        BANKSEL PORTD
        clrf    PORTD
        BANKSEL TRISD
        bcf     BANKMASK(TRISD), HEARTBEAT_BIT  ; RD0 output

        ; ---- UART + packet parser ----------------------------------------
        call    uart_init               ; leaves bank 0 selected
        call    proto_init
        call    alarm_init
        call    io_init                 ; ADC, PWM, door, button, LEDs
        call    log_init                ; I2C, EEPROM write pointer (bank 0)

        ; ---- Timer1: internal clock, prescaler 1:1, 10 ms tick ----------
        BANKSEL T1CON
        clrf    T1CON                   ; T1CKPS=00, TMR1CS=0, TMR1ON=0
        movlw   high(65536 - TICK_COUNTS)
        movwf   TMR1H
        movlw   low(65536 - TICK_COUNTS)
        movwf   TMR1L
        bcf     TMR1IF
        BANKSEL PIE1
        bsf     BANKMASK(PIE1), PIE1_TMR1IE_POSN
        BANKSEL T1CON
        bsf     TMR1ON

        ; ---- Global interrupts -------------------------------------------
        bsf     PEIE                    ; peripheral interrupts (TMR1, RC, TX)
        bsf     GIE
        return

        END     resetVec
