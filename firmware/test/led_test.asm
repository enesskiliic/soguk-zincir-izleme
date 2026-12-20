; Kart/devre testi: RB3/PGM disinda portlar ~0.59 sn aralikla degisir.
PROCESSOR 16F877
#include <xc.inc>
CONFIG FOSC = HS, WDTE = OFF, PWRTE = ON, BOREN = ON, LVP = ON, CPD = OFF, WRT = OFF, CP = OFF

PSECT udata_bank0
d1:     DS 1
d2:     DS 1
d3:     DS 1
pat:    DS 1

PSECT resetVec,class=CODE,delta=2
resetVec:
        BANKSEL ADCON1
        movlw   0x06            ; PORTA/PORTE dijital
        movwf   ADCON1
        clrf    TRISA
        clrf    TRISB
        clrf    TRISC
        clrf    TRISD
        clrf    TRISE
        BANKSEL PORTA
        movlw   0xFF
        movwf   pat
loop:
        movf    pat, w
        movwf   PORTA
        andlw   0xF7            ; RB3/PGM her zaman dusuk
        movwf   PORTB
        movf    pat, w
        movwf   PORTC
        movwf   PORTD
        movwf   PORTE
        call    delay
        comf    pat, f
        goto    loop

delay:                          ; ~0.59 s @ 16 MHz
        movlw   12
        movwf   d3
dl3:    clrf    d2
dl2:    clrf    d1
dl1:    decfsz  d1, f
        goto    dl1
        decfsz  d2, f
        goto    dl2
        decfsz  d3, f
        goto    dl3
        return

        END     resetVec
