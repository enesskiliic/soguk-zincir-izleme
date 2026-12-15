; Tum portlarin tum pinlerini ~0.5 sn aralikla yakip sondurur (kart/devre testi)
PROCESSOR 16F877A
#include <xc.inc>
CONFIG FOSC = XT, WDTE = OFF, PWRTE = ON, BOREN = ON, LVP = OFF, CPD = OFF, WRT = OFF, CP = OFF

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
        movwf   PORTB
        movwf   PORTC
        movwf   PORTD
        movwf   PORTE
        call    delay
        comf    pat, f
        goto    loop

delay:                          ; ~0.59 s @ 4 MHz
        movlw   3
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
