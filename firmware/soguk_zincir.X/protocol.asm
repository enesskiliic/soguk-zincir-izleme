; =============================================================================
; protocol.asm - PC <-> PIC packet layer (format: docs/packet_protocol.md,
;                must match pc protocol.py)
; Owner   : Bil-1
;
; All packets are ASCII: '$' body '#' '\n'
;
; PIC -> PC
;   $T:aaa,D:d,A:a,F:fff,C:c#\n  telemetry, every 1 s  proto_send_telemetry
;   $R:HH:MM:SS,aaa#\n        one EEPROM record        proto_send_record
;   $END#\n                   end of EEPROM dump       proto_send_end
; PC -> PIC
;   $Fnnn#   fan duty, nnn = 000..100   -> fan_pct, CMD_FAN
;   $M#      mute alarm                 -> CMD_MUTE
;   $E#      send EEPROM history        -> CMD_EEDUMP
;   $SYYMMDDhhmmss#  set the RTC        -> set_yy..set_ss (BCD), CMD_SETTIME
; Anything else (unknown type, wrong length, bad digit, > 100) is ignored.
;
; Routines (call from page 0 code; all return with bank 0 selected):
;   proto_init, proto_rx_byte (W = received byte),
;   proto_send_telemetry, proto_send_record, proto_send_end
; =============================================================================

        PROCESSOR 16F877
#include <xc.inc>
#include "config.inc"

        PSECT udata_bank0,global,class=BANK0,space=1,delta=1,noexec
        PSECT code,global,class=CODE,delta=2

        GLOBAL adc_value, door_open, alarm_on, alarm_cond, fan_pct, cmd_flags
        GLOBAL uart_putc, uart_tx_free
        GLOBAL proto_init, proto_rx_byte
        GLOBAL proto_send_telemetry, proto_send_record, proto_send_end
        GLOBAL rec_hh, rec_mm, rec_ss, rec_adc
        GLOBAL set_yy, set_mo, set_dd, set_hh, set_mi, set_ss

; ---- PUTC: queue one constant character -----------------------------------
PUTC    MACRO   ch
        movlw   ch
        call    uart_putc
        ENDM

        PSECT udata_bank0
; ---- Receive state machine -------------------------------------------------
pk_active:      DS 1            ; 1 = inside a packet (after '$')
pk_len:         DS 1            ; chars stored in pk_buf
pk_buf:         DS PK_MAX_LEN   ; body between '$' and '#'
pk_ch:          DS 1            ; byte being processed
pk_val:         DS 1            ; number being parsed
pk_tmp:         DS 1
pk_cnt:         DS 1
; ---- Number output -----------------------------------------------------------
out_val:        DS 1
out_dig:        DS 1
; ---- Record to send (filled by the EEPROM module before proto_send_record) --
rec_hh:         DS 1            ; hours   BCD (DS3231 format, 24 h)
rec_mm:         DS 1            ; minutes BCD
rec_ss:         DS 1            ; seconds BCD
rec_adc:        DS 1            ; logged 8-bit ADC value
; ---- New RTC time from $S (BCD), read by log_set_time --------------------
set_yy:         DS 1
set_mo:         DS 1
set_dd:         DS 1
set_hh:         DS 1
set_mi:         DS 1
set_ss:         DS 1

        PSECT code

; -----------------------------------------------------------------------------
; proto_init
; -----------------------------------------------------------------------------
proto_init:
        BANKSEL pk_active
        clrf    pk_active
        clrf    pk_len
        return

; =============================================================================
; RECEIVE
; =============================================================================

; -----------------------------------------------------------------------------
; proto_rx_byte - feed one received byte (W) to the parser
;   '$' always (re)starts a packet, so a lost '#' costs one packet only.
;   Bytes outside a packet ('\r', '\n', noise) are ignored.
; -----------------------------------------------------------------------------
proto_rx_byte:
        BANKSEL pk_ch
        movwf   pk_ch
        xorlw   '$'
        btfss   STATUS, 2
        goto    prx_not_start
        clrf    pk_len                  ; '$' : start a new packet
        movlw   1
        movwf   pk_active
        return

prx_not_start:
        movf    pk_active, f
        btfsc   STATUS, 2               ; not inside a packet -> ignore
        return

        movf    pk_ch, w
        xorlw   '#'
        btfsc   STATUS, 2
        goto    prx_end

        movf    pk_len, w               ; body too long -> drop packet
        xorlw   PK_MAX_LEN
        btfsc   STATUS, 2
        goto    prx_abort

        bcf     STATUS, 7               ; IRP = 0
        movf    pk_len, w               ; pk_buf[pk_len] = byte
        addlw   low(pk_buf)
        movwf   FSR
        movf    pk_ch, w
        movwf   INDF
        incf    pk_len, f
        return

prx_abort:
        clrf    pk_active
        return

; ---- '#' received: check and execute the packet ----------------------------
prx_end:
        clrf    pk_active
        movf    pk_len, w
        xorlw   1
        btfss   STATUS, 2
        goto    prx_len4

        ; one-character commands: $M#  $E#
        movf    pk_buf, w
        xorlw   'M'
        btfsc   STATUS, 2
        goto    prx_mute
        movf    pk_buf, w
        xorlw   'E'
        btfsc   STATUS, 2
        goto    prx_eedump
        return                          ; unknown command

prx_len4:
        movf    pk_len, w               ; 13 chars: $SYYMMDDhhmmss#
        xorlw   13
        btfsc   STATUS, 2
        goto    prx_settime
        ; $Fnnn#
        movf    pk_len, w
        xorlw   4
        btfss   STATUS, 2
        return
        movf    pk_buf, w
        xorlw   'F'
        btfss   STATUS, 2
        return
        call    parse_dec3              ; C = 1 -> bad digits
        btfsc   STATUS, 0
        return
        movwf   pk_val
        sublw   FAN_MAX_PCT             ; C = 1 if value <= 100
        btfss   STATUS, 0
        return
        movf    pk_val, w
        movwf   fan_pct
        bsf     cmd_flags, CMD_FAN
        return

prx_mute:
        bsf     cmd_flags, CMD_MUTE
        return

prx_eedump:
        bsf     cmd_flags, CMD_EEDUMP
        return

; ---- $SYYMMDDhhmmss# : check all 12 digits first, then pack to BCD ----------
; (two passes, so a bad packet never changes set_yy..set_ss half way)
prx_settime:
        movf    pk_buf, w
        xorlw   'S'
        btfss   STATUS, 2
        return
        bcf     STATUS, 7               ; IRP = 0
        movlw   low(pk_buf + 1)
        movwf   FSR
        movlw   12
        movwf   pk_cnt
pst_check:
        movf    INDF, w
        addlw   256 - '0'               ; C = 0 if char < '0'
        btfss   STATUS, 0
        return
        sublw   9                       ; C = 0 if digit > 9
        btfss   STATUS, 0
        return
        incf    FSR, f
        decfsz  pk_cnt, f
        goto    pst_check

        movlw   low(pk_buf + 1)
        movwf   FSR
        call    get_bcd2
        movwf   set_yy
        call    get_bcd2
        movwf   set_mo
        call    get_bcd2
        movwf   set_dd
        call    get_bcd2
        movwf   set_hh
        call    get_bcd2
        movwf   set_mi
        call    get_bcd2
        movwf   set_ss
        bsf     cmd_flags, CMD_SETTIME
        return

; get_bcd2 - two ASCII digits at FSR -> W as packed BCD, FSR += 2
get_bcd2:
        swapf   INDF, w                 ; '1' = 31h -> 13h -> tens in high nibble
        andlw   0F0h
        movwf   pk_tmp
        incf    FSR, f
        movf    INDF, w
        andlw   0Fh
        iorwf   pk_tmp, w
        incf    FSR, f
        return

; -----------------------------------------------------------------------------
; parse_dec3 - pk_buf[1..3] ASCII decimal -> W (0..249)
;   out: C = 0 ok, W = value  |  C = 1 non-digit or value too large
; -----------------------------------------------------------------------------
parse_dec3:
        clrf    pk_val
        bcf     STATUS, 7               ; IRP = 0
        movlw   low(pk_buf + 1)
        movwf   FSR
        movlw   3
        movwf   pk_cnt
pd3_loop:
        movf    pk_val, w               ; val <= 24 so val*10+9 fits a byte
        sublw   24
        btfss   STATUS, 0
        goto    pd3_bad

        bcf     STATUS, 0               ; val = val * 10 = (val*2)*4 + val*2
        rlf     pk_val, f
        movf    pk_val, w
        movwf   pk_tmp
        bcf     STATUS, 0
        rlf     pk_val, f
        bcf     STATUS, 0
        rlf     pk_val, f
        movf    pk_tmp, w
        addwf   pk_val, f

        movf    INDF, w                 ; digit = char - '0'
        addlw   256 - '0'               ; C = 0 if char < '0'
        btfss   STATUS, 0
        goto    pd3_bad
        movwf   pk_tmp
        sublw   9                       ; C = 0 if digit > 9
        btfss   STATUS, 0
        goto    pd3_bad
        movf    pk_tmp, w
        addwf   pk_val, f

        incf    FSR, f
        decfsz  pk_cnt, f
        goto    pd3_loop

        movf    pk_val, w
        bcf     STATUS, 0
        return
pd3_bad:
        bsf     STATUS, 0
        return

; =============================================================================
; TRANSMIT
; =============================================================================

; -----------------------------------------------------------------------------
; proto_send_telemetry - "$T:aaa,D:d,A:a,F:fff,C:c#\n" (TELEM_LEN bytes)
; Skips this second instead of blocking if tx_buf has no room for a full
; packet (only possible while an EEPROM dump is filling the buffer).
; -----------------------------------------------------------------------------
proto_send_telemetry:
        call    uart_tx_free
        sublw   TELEM_LEN - 1           ; C = 0 if free >= TELEM_LEN
        btfsc   STATUS, 0
        return

        PUTC    '$'
        PUTC    'T'
        PUTC    ':'
        movf    adc_value, w
        call    put_dec3
        PUTC    2Ch                     ; ','  (a literal comma would split the macro argument)
        PUTC    'D'
        PUTC    ':'
        movf    door_open, w
        call    put_bit
        PUTC    2Ch                     ; ','  (a literal comma would split the macro argument)
        PUTC    'A'
        PUTC    ':'
        movf    alarm_on, w
        call    put_bit
        PUTC    2Ch                     ; ','  (a literal comma would split the macro argument)
        PUTC    'F'
        PUTC    ':'
        movf    fan_pct, w
        call    put_dec3
        PUTC    2Ch
        PUTC    'C'
        PUTC    ':'
        movf    alarm_cond, w
        call    put_bit
        PUTC    '#'
        PUTC    0Ah
        return

; -----------------------------------------------------------------------------
; proto_send_record - "$R:HH:MM:SS,aaa#\n" (RECORD_LEN bytes)
;   in: rec_hh, rec_mm, rec_ss (BCD), rec_adc
; For a non-blocking dump, call only when uart_tx_free >= RECORD_LEN
; (one record per main-loop pass).
; -----------------------------------------------------------------------------
proto_send_record:
        PUTC    '$'
        PUTC    'R'
        PUTC    ':'
        movf    rec_hh, w
        call    put_bcd
        PUTC    ':'
        movf    rec_mm, w
        call    put_bcd
        PUTC    ':'
        movf    rec_ss, w
        call    put_bcd
        PUTC    2Ch                     ; ','  (a literal comma would split the macro argument)
        movf    rec_adc, w
        call    put_dec3
        PUTC    '#'
        PUTC    0Ah
        return

; -----------------------------------------------------------------------------
; proto_send_end - "$END#\n"
; -----------------------------------------------------------------------------
proto_send_end:
        PUTC    '$'
        PUTC    'E'
        PUTC    'N'
        PUTC    'D'
        PUTC    '#'
        PUTC    0Ah
        return

; -----------------------------------------------------------------------------
; put_dec3 - W (0..255) as 3 ASCII digits with leading zeros ("007")
; -----------------------------------------------------------------------------
put_dec3:
        BANKSEL out_val
        movwf   out_val
        clrf    out_dig
pd_hund:
        movlw   100                     ; count hundreds by subtraction
        subwf   out_val, w              ; C = 1 if out_val >= 100
        btfss   STATUS, 0
        goto    pd_hund_done
        movwf   out_val
        incf    out_dig, f
        goto    pd_hund
pd_hund_done:
        movf    out_dig, w
        addlw   '0'
        call    uart_putc
        clrf    out_dig
pd_tens:
        movlw   10
        subwf   out_val, w
        btfss   STATUS, 0
        goto    pd_tens_done
        movwf   out_val
        incf    out_dig, f
        goto    pd_tens
pd_tens_done:
        movf    out_dig, w
        addlw   '0'
        call    uart_putc
        movf    out_val, w
        addlw   '0'
        goto    uart_putc               ; tail call

; -----------------------------------------------------------------------------
; put_bit - '0' if W == 0, else '1'
; -----------------------------------------------------------------------------
put_bit:
        iorlw   0
        movlw   '0'
        btfss   STATUS, 2
        movlw   '1'
        goto    uart_putc

; -----------------------------------------------------------------------------
; put_bcd - W (packed BCD) as 2 ASCII digits
; -----------------------------------------------------------------------------
put_bcd:
        BANKSEL out_val
        movwf   out_val
        swapf   out_val, w              ; tens digit
        andlw   0Fh
        addlw   '0'
        call    uart_putc
        movf    out_val, w              ; ones digit
        andlw   0Fh
        addlw   '0'
        goto    uart_putc

        END
