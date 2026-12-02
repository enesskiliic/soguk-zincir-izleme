; =============================================================================
; uart.asm - Hardware USART driver (RC6/TX, RC7/RX), 9600 8N1 @ 4 MHz
; Owner   : Bil-1
;
; RX : interrupt driven. The ISR in main.asm pushes bytes into rx_buf,
;      main loop pops them with uart_getc.
; TX : interrupt driven. uart_putc pushes into tx_buf and enables TXIE,
;      the ISR in main.asm moves one byte to TXREG per interrupt and turns
;      TXIE off when tx_buf is empty. uart_putc only waits if tx_buf is full;
;      check uart_tx_free first to never wait.
;
; Routines (all return with bank 0 selected, all use FSR):
;   uart_init     : configure USART, enable RX interrupt (GIE/PEIE by caller)
;   uart_getc     : C=1 and W=byte if a byte was waiting, C=0 if empty
;   uart_putc     : queue byte in W for sending
;   uart_tx_free  : W = number of bytes that fit in tx_buf right now
; =============================================================================

        PROCESSOR 16F877A
#include <xc.inc>
#include "config.inc"

        PSECT udata_shr,global,class=COMMON,space=1,delta=1,noexec
        PSECT udata_bank0,global,class=BANK0,space=1,delta=1,noexec
        PSECT udata_bank1,global,class=BANK1,space=1,delta=1,noexec
        PSECT code,global,class=CODE,delta=2

        GLOBAL rx_buf, rx_head, rx_tail
        GLOBAL tx_buf, tx_head, tx_tail
        GLOBAL uart_init, uart_getc, uart_putc, uart_tx_free

; ---- RX indices in common RAM (ISR and main both use them) ----------------
        PSECT udata_shr
rx_head:        DS 1            ; written only by ISR
rx_tail:        DS 1            ; written only by main loop
uart_tmp:       DS 1            ; scratch for uart_getc / uart_putc

; ---- Buffers. FSR reaches banks 0 and 1 with IRP = 0, no BANKSEL needed ----
        PSECT udata_bank0
rx_buf:         DS RX_BUF_SIZE
tx_head:        DS 1            ; written only by main loop (uart_putc)
tx_tail:        DS 1            ; written only by ISR

        PSECT udata_bank1
tx_buf:         DS TX_BUF_SIZE

        PSECT code

; -----------------------------------------------------------------------------
; uart_init
; -----------------------------------------------------------------------------
uart_init:
        clrf    rx_head
        clrf    rx_tail
        BANKSEL tx_head
        clrf    tx_head
        clrf    tx_tail

        BANKSEL TRISC
        bsf     BANKMASK(TRISC), 6      ; datasheet: TRISC<7:6> must be 1,
        bsf     BANKMASK(TRISC), 7      ; the USART takes over the pins
        movlw   UART_SPBRG
        movwf   BANKMASK(SPBRG)
        movlw   00100100B               ; TXEN=1, SYNC=0 (async), BRGH=1
        movwf   BANKMASK(TXSTA)
        bsf     BANKMASK(PIE1), PIE1_RCIE_POSN  ; RX interrupt on
                                        ; (TXIE stays off until there is data)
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

        bcf     STATUS, 7               ; IRP = 0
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
; uart_putc - queue W for transmission
; Waits only while tx_buf is full (the ISR keeps draining it meanwhile).
; Ordering matters: data and tx_head are written BEFORE TXIE is set, so the
; ISR can never see an enabled TXIE with a stale head.
; -----------------------------------------------------------------------------
uart_putc:
        movwf   uart_tmp
        BANKSEL tx_head
uart_putc_wait:
        movf    tx_head, w              ; full if (head + 1) & mask == tail
        addlw   1
        andlw   TX_BUF_MASK
        xorwf   tx_tail, w
        btfsc   STATUS, 2
        goto    uart_putc_wait

        bcf     STATUS, 7               ; IRP = 0 (tx_buf is in bank 1)
        movf    tx_head, w
        addlw   low(tx_buf)
        movwf   FSR
        movf    uart_tmp, w
        movwf   INDF

        movf    tx_head, w              ; head = (head + 1) & mask
        addlw   1
        andlw   TX_BUF_MASK
        movwf   tx_head

        BANKSEL PIE1
        bsf     BANKMASK(PIE1), PIE1_TXIE_POSN  ; ISR starts/keeps sending
        BANKSEL PORTA
        return

; -----------------------------------------------------------------------------
; uart_tx_free - W = free bytes in tx_buf = (tail - head - 1) & mask
; -----------------------------------------------------------------------------
uart_tx_free:
        BANKSEL tx_head
        movf    tx_head, w
        subwf   tx_tail, w              ; W = tail - head
        addlw   0FFh                    ; - 1
        andlw   TX_BUF_MASK
        return

        END
