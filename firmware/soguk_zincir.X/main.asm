; =============================================================================
; main.asm - Cold Chain (Vaccine Fridge) Monitor & Data Logger
; MCU     : PIC16F877A @ 4 MHz (XT crystal)
; Tool    : MPLAB X + XC8 PIC-AS (pure assembly)
; Owner   : Bil-1 (interrupts, Timer1, UART, packet handling, integration)
;
; Contents: reset/interrupt vectors, ISR with context saving, system init,
;           main loop (cooperative, driven by flags set in the ISR).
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
        GLOBAL rx_buf, rx_head, rx_tail
        GLOBAL uart_init, uart_getc, uart_putc

; =============================================================================
; Common RAM (0x70-0x7F): visible from every bank, so the ISR can use it
; before it selects a bank. Only 16 bytes - keep it for ISR/shared state.
; =============================================================================
        PSECT udata_shr
w_save:         DS 1            ; ISR context: W
status_save:    DS 1            ; ISR context: STATUS (nibble-swapped)
pclath_save:    DS 1            ; ISR context: PCLATH
fsr_save:       DS 1            ; ISR context: FSR (ring buffer uses FSR)
sys_flags:      DS 1            ; F_TICK, F_SEC, F_RX_OVF, F_RX_ERR
tick_count:     DS 1            ; 10 ms ticks inside the current second
isr_tmp:        DS 1            ; scratch for ISR only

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

; ---- UART receive: push byte into ring buffer -----------------------------
isr_rx:
        btfss   RCIF
        goto    isr_exit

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
        addlw   low(rx_buf)             ; (bank 0, IRP = 0 already)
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
        ; TODO (integration): button debounce, alarm/buzzer timing

main_sec:
        ; ---- 1 s tasks ---------------------------------------------------
        btfss   sys_flags, F_SEC
        goto    main_rx
        bcf     sys_flags, F_SEC
        ; TODO (integration): start ADC, send telemetry packet, log to EEPROM

main_rx:
        ; ---- UART: echo every received byte (milestone test) -------------
        ; TODO: replace echo with the packet parser once the packet table
        ;       is agreed by the team.
        call    uart_getc               ; C = 1 -> W holds a byte
        btfss   STATUS, 0
        goto    main_loop
        call    uart_putc
        goto    main_loop               ; one byte per pass: tick tasks
                                        ; never starve under a byte stream

; -----------------------------------------------------------------------------
; sys_init - configure ports, Timer1, UART, then enable interrupts
; -----------------------------------------------------------------------------
sys_init:
        clrf    sys_flags
        clrf    tick_count

        ; ---- Ports -------------------------------------------------------
        BANKSEL PORTD
        clrf    PORTD
        BANKSEL TRISD
        bcf     BANKMASK(TRISD), HEARTBEAT_BIT  ; RD0 output

        ; ---- UART --------------------------------------------------------
        call    uart_init               ; leaves bank 0 selected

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
        bsf     PEIE                    ; peripheral interrupts (TMR1, RC)
        bsf     GIE
        return

        END     resetVec
