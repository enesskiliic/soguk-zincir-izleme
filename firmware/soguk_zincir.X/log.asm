; =====================================================================
; log.asm  --  DS3231 RTC + 24LC256 EEPROM olay kaydi ve gecmis aktarimi
; Bil-3. PIC16F877A, 4 MHz, PIC-AS. i2c.asm ile birlikte derlenir.
;
; Bil-1'in main.asm'deki hook'lari:
;   log_init       : sys_init icinde, uart_init'ten sonra
;   log_second     : her 1 s, telemetriden ONCE
;   log_dump_step  : cmd_flags.CMD_EEDUMP (bit 2) set iken her ana dongu turunda
;
; EEPROM duzeni (24LC256, 32 KB):
;   0x0000-0x0001 : sonraki yazma adresi (yuksek, dusuk byte)
;   0x0010 ...    : 8 byte'lik kayitlar, 8'in katlarinda (64 B sayfa sinirini asmaz)
;   Kayit: [0]=FLAGS (0xA0 | olaylar; 0xFF=bos)
;                    bit0 = ADC limit disi, bit1 = kapi acik, bit2 = alarm aktif
;          Kapi/alarm degisince periyot beklenmeden hemen kayit yazilir.
;          [1]=YY [2]=MM [3]=DD [4]=hh [5]=mm [6]=ss  (BCD, DS3231'den)
;          [7]=ADC (ham 8 bit)
;   Dolunca (0x8000) yazma durur.
; =====================================================================

PROCESSOR 16F877A
#include <xc.inc>
#include "config.inc"
PSECT udata_bank0,global,class=BANK0,space=1,delta=1,noexec
PSECT code,global,class=CODE,delta=2

; --- Bil-1 tarafindan saglananlar ---
GLOBAL adc_value, cmd_flags, rec_hh, rec_mm, rec_ss, rec_adc
GLOBAL door_open, alarm_on              ; 0/1, bank0 (Bil-1 / EE tarafi yazar)
GLOBAL uart_tx_free, proto_send_record, proto_send_end
; --- i2c.asm ---
GLOBAL i2c_err, i2c_init, i2c_recover, i2c_start, i2c_restart, i2c_stop
GLOBAL i2c_write, i2c_read_ack, i2c_read_nack
; --- bu dosyanin disa actiklari ---
GLOBAL log_init, log_second, log_dump_step, log_set_time
; --- protocol.asm: $S ile gelen yeni saat (BCD) ---
GLOBAL set_yy, set_mo, set_dd, set_hh, set_mi, set_ss

; Bit numaralari: bu DFP'de Z ve C adlari tanimli degil
B_C             EQU 0           ; STATUS.C
B_Z             EQU 2           ; STATUS.Z

; --- Ayarlar ---
RTC_WR          EQU 0xD0
RTC_RD          EQU 0xD1
EE_WR           EQU 0xA0
EE_RD           EQU 0xA1
LOG_PERIOD      EQU 60          ; saniye (demo icin 10 yapilabilir)
LOG_ADC_LO      EQU ADC_OK_MIN  ; config.inc: ortak esik (64 -> ~2 C)
LOG_ADC_HI      EQU ADC_OK_MAX  ; config.inc: ortak esik (79 -> ~8 C)
DUMP_NEED       EQU 17          ; proto_send_record icin gereken bos TX byte
CMD_EEDUMP_BIT  EQU 2           ; cmd_flags bit 2

; --- DS3231 saat ayari ---
; Saat PC'den ayarlanir: arayuz baglaninca $SYYMMDDhhmmss# gonderir,
; protocol.asm set_yy..set_ss'e (BCD) yazip CMD_SETTIME kurar,
; ana dongu log_set_time'i cagirir. Derleyip yeniden yuklemek gerekmez.

PSECT udata_bank0
ee_ptr_h:   DS 1                ; sonraki yazma adresi
ee_ptr_l:   DS 1
ee_ah:      DS 1                ; calisma adresi
ee_al:      DS 1
ee_flags:   DS 1                ; --- kayit tamponu (8 byte) ---
ee_yy:      DS 1
ee_mo:      DS 1
ee_dd:      DS 1
ee_hh:      DS 1
ee_mi:      DS 1
ee_ss:      DS 1
ee_adc:     DS 1                ; --- tampon sonu ---
ee_poll:    DS 1
log_cnt:    DS 1                ; saniye sayaci
log_state:  DS 1                ; bit0 = gecmis aktarimi suruyor
dump_h:     DS 1
dump_l:     DS 1
log_ev:     DS 1                ; simdiki olay bitleri (bit1=kapi, bit2=alarm)
log_prev:   DS 1                ; onceki saniyedeki olay bitleri

PSECT code

; =====================================================================
; log_init
; =====================================================================
log_init:
    call    i2c_init
    clrf    log_cnt
    clrf    log_state
    clrf    log_prev
    call    ee_read_ptr
    movf    i2c_err,f
    btfss   STATUS,B_Z
    goto    li_noee                 ; EEPROM yok/hat bozuk
    ; --- isaretci gecerli mi? (< 0x8000, 8'in kati, >= 0x0010) ---
    btfsc   ee_ptr_h,7
    goto    li_bad
    movf    ee_ptr_l,w
    andlw   0x07
    btfss   STATUS,B_Z
    goto    li_bad
    movf    ee_ptr_h,f
    btfss   STATUS,B_Z
    return                          ; h != 0  -> gecerli
    movlw   0x10
    subwf   ee_ptr_l,w              ; l - 0x10
    btfsc   STATUS,B_C
    return                          ; l >= 0x10 -> gecerli
li_bad:                             ; bos/bozuk basliklar (0xFFFF dahil)
    clrf    ee_ptr_h
    movlw   0x10
    movwf   ee_ptr_l
    call    ee_write_ptr
    btfsc   STATUS,B_C
    call    i2c_recover
    return
li_noee:
    call    i2c_recover
    clrf    ee_ptr_h
    movlw   0x10
    movwf   ee_ptr_l
    return

; =====================================================================
; log_second : her 1 s. LOG_PERIOD saniyede bir kayit yazar.
; =====================================================================
log_second:
    ; --- olay bitleri: bit1 = kapi acik, bit2 = alarm aktif ---
    clrf    log_ev
    movf    door_open,f
    btfss   STATUS,B_Z
    bsf     log_ev,1
    movf    alarm_on,f
    btfss   STATUS,B_Z
    bsf     log_ev,2
    movf    log_ev,w
    xorwf   log_prev,w              ; Z=1 -> degisim yok
    btfsc   STATUS,B_Z
    goto    ls_tick
    movf    log_ev,w                ; degisim var: periyodu bekleme, hemen yaz
    movwf   log_prev
    goto    ls_due
ls_tick:
    incf    log_cnt,f
    movlw   LOG_PERIOD
    subwf   log_cnt,w
    btfss   STATUS,B_C                ; C=1 -> log_cnt >= LOG_PERIOD
    return
ls_due:
    clrf    log_cnt
    btfsc   ee_ptr_h,7
    return                          ; EEPROM dolu
    call    rtc_read
    movf    i2c_err,f
    btfss   STATUS,B_Z
    goto    ls_fail
    movf    log_ev,w                ; FLAGS = 0xA0 | olay bitleri
    iorlw   0xA0
    movwf   ee_flags
    movf    adc_value,w
    movwf   ee_adc
    ; --- limit disi mi? ---
    movlw   LOG_ADC_LO
    subwf   adc_value,w
    btfss   STATUS,B_C
    goto    ls_viol                 ; adc < LO
    movlw   LOG_ADC_HI+1
    subwf   adc_value,w
    btfss   STATUS,B_C
    goto    ls_nov                  ; adc <= HI
ls_viol:
    bsf     ee_flags,0
ls_nov:
    movf    ee_ptr_h,w
    movwf   ee_ah
    movf    ee_ptr_l,w
    movwf   ee_al
    call    ee_write_rec
    btfsc   STATUS,B_C
    goto    ls_fail
    movlw   8                       ; isaretciyi ilerlet
    addwf   ee_ptr_l,f
    btfsc   STATUS,B_C
    incf    ee_ptr_h,f
    call    ee_write_ptr
    btfsc   STATUS,B_C
    goto    ls_fail
    return
ls_fail:
    call    i2c_recover
    return

; =====================================================================
; log_dump_step : cagri basina TEK kayit yollar, bitince $END#
; =====================================================================
log_dump_step:
    call    uart_tx_free            ; W = bos TX byte
    sublw   DUMP_NEED-1             ; W = 16 - bos ; C=1 -> bos <= 16
    btfsc   STATUS,B_C
    return
    btfsc   log_state,0
    goto    ld_active
    bsf     log_state,0             ; ilk cagri: 0x0010'dan basla
    clrf    dump_h
    movlw   0x10
    movwf   dump_l
ld_active:
    movf    dump_h,w                ; dump == ptr ise bitti
    xorwf   ee_ptr_h,w
    btfss   STATUS,B_Z
    goto    ld_read
    movf    dump_l,w
    xorwf   ee_ptr_l,w
    btfss   STATUS,B_Z
    goto    ld_read
    goto    ld_finish
ld_read:
    movf    dump_h,w
    movwf   ee_ah
    movf    dump_l,w
    movwf   ee_al
    call    ee_read_rec
    movf    i2c_err,f
    btfss   STATUS,B_Z
    goto    ld_abort
    movlw   8                       ; sonraki kayit adresi
    addwf   dump_l,f
    btfsc   STATUS,B_C
    incf    dump_h,f
    movf    ee_flags,w              ; gecerli kayit mi? (ust nibble = 0xA)
    andlw   0xF0
    xorlw   0xA0
    btfss   STATUS,B_Z
    return                          ; bos/bozuk: gonderme, siradakine gec
    movf    ee_hh,w
    movwf   rec_hh
    movf    ee_mi,w
    movwf   rec_mm
    movf    ee_ss,w
    movwf   rec_ss
    movf    ee_adc,w
    movwf   rec_adc
    call    proto_send_record
    return
ld_abort:
    call    i2c_recover
ld_finish:
    call    proto_send_end
    bcf     cmd_flags,CMD_EEDUMP_BIT
    bcf     log_state,0
    return

; =====================================================================
; Alt rutinler
; =====================================================================

; DS3231'den saat/tarih -> ee_ss, ee_mi, ee_hh, ee_dd, ee_mo, ee_yy (BCD)
; (24 saat modu varsayilir; DS3231 acilista 24 saat)
rtc_read:
    call    i2c_start
    movlw   RTC_WR
    call    i2c_write
    movlw   0x00                    ; saniye yazmacindan basla
    call    i2c_write
    call    i2c_restart
    movlw   RTC_RD
    call    i2c_write
    call    i2c_read_ack
    andlw   0x7F
    movwf   ee_ss
    call    i2c_read_ack
    andlw   0x7F
    movwf   ee_mi
    call    i2c_read_ack
    andlw   0x3F
    movwf   ee_hh
    call    i2c_read_ack            ; haftanin gunu: atilir
    call    i2c_read_ack
    andlw   0x3F
    movwf   ee_dd
    call    i2c_read_ack
    andlw   0x1F                    ; bit7 = yuzyil bayragi
    movwf   ee_mo
    call    i2c_read_nack           ; son byte: NACK
    movwf   ee_yy
    call    i2c_stop
    return

; =====================================================================
; log_set_time : cmd_flags.CMD_SETTIME set iken cagrilir ($S komutu).
; DS3231'e set_yy..set_ss'i yazar, bayragi temizler.
; =====================================================================
log_set_time:
    bcf     cmd_flags,CMD_SETTIME
    call    rtc_set
    movf    i2c_err,f
    btfss   STATUS,B_Z
    call    i2c_recover             ; RTC yoksa / hata: sistemi kilitleme
    return

; DS3231 saatini set_yy..set_ss'e ayarlar (24 saat modu), sonra
; durum yazmacindaki OSF (osilator durdu) bayragini temizler.
; Yazmaclar: 00=sn 01=dk 02=saat 03=haftanin gunu 04=gun 05=ay 06=yil
rtc_set:
    call    i2c_start
    movlw   RTC_WR
    call    i2c_write
    movlw   0x00                    ; saniye yazmacindan basla
    call    i2c_write
    movf    set_ss,w
    call    i2c_write
    movf    set_mi,w
    call    i2c_write
    movf    set_hh,w
    call    i2c_write               ; bit6=0 -> 24 saat modu
    movlw   1                       ; haftanin gunu: kullanilmiyor
    call    i2c_write
    movf    set_dd,w
    call    i2c_write
    movf    set_mo,w
    call    i2c_write
    movf    set_yy,w
    call    i2c_write
    call    i2c_stop
    call    i2c_start               ; durum yazmaci (0x0F) = 0 -> OSF temiz
    movlw   RTC_WR
    call    i2c_write
    movlw   0x0F
    call    i2c_write
    movlw   0x00
    call    i2c_write
    call    i2c_stop
    return

; START + EEPROM(W) + adres yuksek + adres dusuk  (adres: ee_ah:ee_al)
ee_addr_phase:
    call    i2c_start
    movlw   EE_WR
    call    i2c_write
    movf    ee_ah,w
    call    i2c_write
    movf    ee_al,w
    call    i2c_write
    return

; Tamponu ee_ah:ee_al adresine yazar + ACK polling. Donus: C=1 hata
ee_write_rec:
    call    ee_addr_phase
    movf    ee_flags,w
    call    i2c_write
    movf    ee_yy,w
    call    i2c_write
    movf    ee_mo,w
    call    i2c_write
    movf    ee_dd,w
    call    i2c_write
    movf    ee_hh,w
    call    i2c_write
    movf    ee_mi,w
    call    i2c_write
    movf    ee_ss,w
    call    i2c_write
    movf    ee_adc,w
    call    i2c_write
    call    i2c_stop                ; ic yazma dongusu burada baslar (<=5 ms)
    goto    ee_ack_poll

; ee_ptr_h:l degerini 0x0000'a yazar + ACK polling. Donus: C=1 hata
ee_write_ptr:
    clrf    ee_ah
    clrf    ee_al
    call    ee_addr_phase
    movf    ee_ptr_h,w
    call    i2c_write
    movf    ee_ptr_l,w
    call    i2c_write
    call    i2c_stop
    goto    ee_ack_poll

; Yazma bitene kadar EEPROM'u yoklar. Donus: C=0 hazir, C=1 zaman asimi/hata
ee_ack_poll:
    movlw   80                      ; ~80 x 130 us ~ 10 ms
    movwf   ee_poll
ep_loop:
    call    i2c_start
    movlw   EE_WR
    call    i2c_write               ; C=0 -> EEPROM ACK verdi
    btfss   STATUS,B_C
    goto    ep_done
    call    i2c_stop
    decfsz  ee_poll,f
    goto    ep_loop
    bsf     STATUS,B_C
    return
ep_done:
    call    i2c_stop
    bcf     STATUS,B_C
    return

; Isaretciyi 0x0000'dan okur -> ee_ptr_h, ee_ptr_l
ee_read_ptr:
    clrf    ee_ah
    clrf    ee_al
    call    ee_addr_phase
    call    i2c_restart
    movlw   EE_RD
    call    i2c_write
    call    i2c_read_ack
    movwf   ee_ptr_h
    call    i2c_read_nack
    movwf   ee_ptr_l
    call    i2c_stop
    return

; ee_ah:ee_al adresinden 8 byte'i tampona okur
ee_read_rec:
    call    ee_addr_phase
    call    i2c_restart
    movlw   EE_RD
    call    i2c_write
    call    i2c_read_ack
    movwf   ee_flags
    call    i2c_read_ack
    movwf   ee_yy
    call    i2c_read_ack
    movwf   ee_mo
    call    i2c_read_ack
    movwf   ee_dd
    call    i2c_read_ack
    movwf   ee_hh
    call    i2c_read_ack
    movwf   ee_mi
    call    i2c_read_ack
    movwf   ee_ss
    call    i2c_read_nack           ; son byte: NACK
    movwf   ee_adc
    call    i2c_stop
    return

    END
