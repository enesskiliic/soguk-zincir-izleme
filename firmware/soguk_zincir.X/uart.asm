; =============================================================================
; uart.asm - Hardware USART driver (RC6/TX, RC7/RX), 9600 8N1 @ 4 MHz
; Owner   : Bil-1
;
; RX : interrupt driven. The ISR in main.asm pushes bytes into rx_buf
;      (ring buffer, RX_BUF_SIZE bytes); main loop pops them with uart_getc.
; TX : uart_putc waits for TXIF (max ~1 ms per byte at 9600 baud).
;
; Routines (call from page 0 code; all return with bank 0 selected):
;   uart_init  : configure USART, enable RX interrupt (GIE/PEIE set by caller)
;   uart_getc  : C=1 and W=byte if a byte was waiting, C=0 if buffer empty
;   uart_putc  : send byte in W
; =============================================================================

        PROCESSOR 16F877A
#include <xc.inc>
#include "config.inc"

        PSECT udata_shr,global,class=COMMON,space=1,delta=1,noexec
        PSECT udata_bank0,global,class=BANK0,space=1,delta=1,noexec
        PSECT code,global,class=CODE,delta=2

        GLOBAL rx_buf, rx_head, rx_tail
        GLOBAL uart_init, uart_getc, uart_putc

; ---- Ring buffer indices in common RAM (ISR and main both use them) --------
        PSECT udata_shr
rx_head:        DS 1            ; written only by ISR
rx_tail:        DS 1            ; written only by main loop
uart_tmp:       DS 1            ; scratch for uart_getc

; ---- Ring buffer storage in bank 0 (reached through FSR/INDF, IRP = 0) -----
        PSECT udata_bank0
rx_buf:         DS RX_BUF_SIZE

        PSECT code

; -----------------------------------------------------------------------------
; uart_init
; -----------------------------------------------------------------------------
uart_init:
        clrf    rx_head
        clrf    rx_tail

        BANKSEL TRISC
        bsf     BANKMASK(TRISC), 6      ; datasheet: TRISC<7:6> must be 1,
        bsf     BANKMASK(TRISC), 7      ; the USART takes over the pins
        movlw   UART_SPBRG
        movwf   BANKMASK(SPBRG)
        movlw   00100100B               ; TXEN=1, SYNC=0 (async), BRGH=1
        movwf   BANKMASK(TXSTA)
        bsf     BANKMASK(PIE1), PIE1_RCIE_POSN  ; RX interrupt on

        BANKSEL RCSTA
        movlw   10010000B               ; SPEN=1 (pins to USART), CREN=1
        movwf   RCSTA
        movf    RCREG, w                ; flush any garbage from power-up
        movf    RCREG, w
        return

; -----------------------------------------------------------------------------
; uart_getc - pop one byte from the RX ring buffer
;   out: C = 1, W = byte   |   C = 0 (buffer empty)
; Safe without disabling interrupts: ISR only writes rx_head, we only write
; rx_tail, and both are single bytes.
; -----------------------------------------------------------------------------
uart_getc:
        movf    rx_tail, w
        xorwf   rx_head, w
        btfsc   STATUS, 2               ; head == tail -> empty
        goto    uart_getc_empty

        bcf     STATUS, 7               ; IRP = 0 (rx_buf is in bank 0)
        movf    rx_tail, w
        addlw   low(rx_buf)
        movwf   FSR
        movf    INDF, w
        movwf   uart_tmp

        movf    rx_tail, w              ; tail = (tail + 1) & mask
        addlw   1
        andlw   RX_BUF_MASK
        movwf   rx_tail

        BANKSEL PORTA                   ; documented: return in bank 0
        movf    uart_tmp, w
        bsf     STATUS, 0               ; C = 1 : byte returned in W
        return

uart_getc_empty:
        BANKSEL PORTA
        bcf     STATUS, 0               ; C = 0 : nothing received
        return

; -----------------------------------------------------------------------------
; uart_putc - transmit W (blocks until TXREG is free, <= ~1 ms)
; TODO: switch to an interrupt-driven TX buffer if telemetry packets get long.
; -----------------------------------------------------------------------------
uart_putc:
        BANKSEL PIR1
uart_putc_wait:
        btfss   TXIF                    ; TXIF = 1 -> TXREG empty
        goto    uart_putc_wait
        movwf   TXREG
        return

        END
