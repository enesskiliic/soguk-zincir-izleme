; =====================================================================
; i2c.asm  --  MSSP I2C master (100 kHz @ 4 MHz), PIC16F877A, PIC-AS
; Bil-3 (EEPROM / RTC modulu)
;
; * Her rutin BANK 0 secili iken doner.
; * Hicbir rutin FSR/INDF kullanmaz (ISR baglam kaydina bagimli degil).
; * Her bekleme zaman asimli: donanim yoksa / hat bozuksa i2c_err=1 olur,
;   sonraki cagrilar hicbir sey yapmadan doner. Sistem kilitlenmez.
;   Hata sonrasi i2c_recover cagrilir.
; * Dis API:
;     i2c_init
;     i2c_start / i2c_restart / i2c_stop
;     i2c_write      W = byte. Donus: C=0 ACK, C=1 NACK/hata
;     i2c_read_ack   Donus: W = byte (ardindan ACK gonderir)
;     i2c_read_nack  Donus: W = byte (ardindan NACK gonderir, son byte)
;     i2c_recover    modulu sifirlar, i2c_err temizler
; =====================================================================

PROCESSOR 16F877A
#include <xc.inc>
#include "config.inc"
PSECT udata_bank0,global,class=BANK0,space=1,delta=1,noexec
PSECT code,global,class=CODE,delta=2

GLOBAL i2c_init, i2c_recover, i2c_start, i2c_restart, i2c_stop
GLOBAL i2c_write, i2c_read_ack, i2c_read_nack
GLOBAL i2c_err

; Bit numaralari: bu DFP'de bit adlari (Z, C, SSPIF, SEN...) tanimli degil,
; bu yuzden sayisal EQU kullaniyoruz.
B_C         EQU 0       ; STATUS.C
B_Z         EQU 2       ; STATUS.Z
B_SSPIF     EQU 3       ; PIR1.SSPIF
B_SSPEN     EQU 5       ; SSPCON.SSPEN
B_SEN       EQU 0       ; SSPCON2.SEN
B_RSEN      EQU 1       ; SSPCON2.RSEN
B_PEN       EQU 2       ; SSPCON2.PEN
B_RCEN      EQU 3       ; SSPCON2.RCEN
B_ACKEN     EQU 4       ; SSPCON2.ACKEN
B_ACKDT     EQU 5       ; SSPCON2.ACKDT
B_ACKSTAT   EQU 6       ; SSPCON2.ACKSTAT

PSECT udata_bank0
i2c_err:    DS 1        ; 0 = tamam, 1 = zaman asimi
i2c_to:     DS 1        ; zaman asimi sayaci
i2c_tmp:    DS 1
i2c_data:   DS 1

PSECT code

; ---------------------------------------------------------------------
i2c_init:
    banksel(TRISC)
    bsf     BANKMASK(TRISC),3       ; RC3 = SCL (giris)
    bsf     BANKMASK(TRISC),4       ; RC4 = SDA (giris)  -- RC6/RC7'ye dokunma
    movlw   9
    movwf   BANKMASK(SSPADD)        ; 4 MHz / (4*(9+1)) = 100 kHz
    movlw   0x80
    movwf   BANKMASK(SSPSTAT)       ; SMP=1: standart hiz (100 kHz)
    clrf    BANKMASK(SSPCON2)
    banksel(SSPCON)
    movlw   0x28
    movwf   SSPCON                  ; SSPEN=1, SSPM=1000 (I2C master)
    bcf     PIR1,B_SSPIF
    clrf    i2c_err
    return

; ---------------------------------------------------------------------
i2c_recover:
    banksel(SSPCON)
    bcf     SSPCON,B_SSPEN            ; modulu kapat -> durum makinesi sifirlanir
    bsf     SSPCON,B_SSPEN
    bcf     PIR1,B_SSPIF
    clrf    i2c_err
    return

; ---------------------------------------------------------------------
; SSPIF'i zaman asimiyla bekler. Zaman asiminda i2c_err=1.
; Basarida SSPIF temizlenmis olarak doner. Bank 0 ile doner.
; 256 tur * ~5 cevrim = ~1.3 ms (bir byte 100 kHz'de ~90 us surer)
i2c_wait:
    banksel(PIR1)
    clrf    i2c_to
wt_loop:
    btfsc   PIR1,B_SSPIF
    goto    wt_ok
    decfsz  i2c_to,f
    goto    wt_loop
    movlw   1
    movwf   i2c_err
    return
wt_ok:
    bcf     PIR1,B_SSPIF
    return

; ---------------------------------------------------------------------
i2c_start:
    movf    i2c_err,f
    btfss   STATUS,B_Z
    return
    bcf     PIR1,B_SSPIF
    banksel(SSPCON2)
    bsf     BANKMASK(SSPCON2),B_SEN
    banksel(PIR1)
    goto    i2c_wait

i2c_restart:
    movf    i2c_err,f
    btfss   STATUS,B_Z
    return
    bcf     PIR1,B_SSPIF
    banksel(SSPCON2)
    bsf     BANKMASK(SSPCON2),B_RSEN
    banksel(PIR1)
    goto    i2c_wait

i2c_stop:
    movf    i2c_err,f
    btfss   STATUS,B_Z
    return
    bcf     PIR1,B_SSPIF
    banksel(SSPCON2)
    bsf     BANKMASK(SSPCON2),B_PEN
    banksel(PIR1)
    goto    i2c_wait

; ---------------------------------------------------------------------
; W'deki byte'i yollar. Donus: C=0 ACK, C=1 NACK veya hata
i2c_write:
    movwf   i2c_tmp
    movf    i2c_err,f
    btfss   STATUS,B_Z
    goto    wr_fail
    bcf     PIR1,B_SSPIF
    movf    i2c_tmp,w
    movwf   SSPBUF
    call    i2c_wait
    movf    i2c_err,f
    btfss   STATUS,B_Z
    goto    wr_fail
    bcf     STATUS,B_C
    banksel(SSPCON2)
    btfsc   BANKMASK(SSPCON2),B_ACKSTAT   ; 1 = slave ACK vermedi
    bsf     STATUS,B_C
    banksel(PIR1)
    return
wr_fail:
    bsf     STATUS,B_C
    return

; ---------------------------------------------------------------------
; Bir byte okur. Donus: W = byte. Hata varsa W = 0xFF ve i2c_err=1.
i2c_read_ack:
    clrf    i2c_tmp                 ; ACKDT=0 -> ACK
    goto    rd_core
i2c_read_nack:
    movlw   1
    movwf   i2c_tmp                 ; ACKDT=1 -> NACK
rd_core:
    movf    i2c_err,f
    btfss   STATUS,B_Z
    retlw   0xFF
    bcf     PIR1,B_SSPIF
    banksel(SSPCON2)
    bsf     BANKMASK(SSPCON2),B_RCEN
    banksel(PIR1)
    call    i2c_wait
    movf    i2c_err,f
    btfss   STATUS,B_Z
    retlw   0xFF
    movf    SSPBUF,w
    movwf   i2c_data
    bcf     PIR1,B_SSPIF
    btfsc   i2c_tmp,0
    goto    rd_nack
    banksel(SSPCON2)
    bcf     BANKMASK(SSPCON2),B_ACKDT
    goto    rd_ack
rd_nack:
    banksel(SSPCON2)
    bsf     BANKMASK(SSPCON2),B_ACKDT
rd_ack:
    bsf     BANKMASK(SSPCON2),B_ACKEN
    banksel(PIR1)
    call    i2c_wait
    movf    i2c_data,w
    return

    END
