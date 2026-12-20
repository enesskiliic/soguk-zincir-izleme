; =============================================================================
; io.asm - On-board I/O: NTC ADC, fan PWM, door switch, mute button,
;          LEDs and buzzer (Cold Chain Monitor, PIC16F877, PIC-AS)
; Owner   : Bil-1 (pins in config.inc, wiring in firmware/README.md)
;
;   RA0/AN0  NTC divider          -> adc_value (8-bit, ADRESH), once per second
;   RC2/CCP1 fan PWM, 10 kHz      <- fan_pct (0..100 %), on CMD_FAN
;   RB0      door switch          -> door_open (pin high = door open)
;   RB1      mute button to GND   -> sets CMD_MUTE when pressed
;   RD1/RD2  red / green LED      <- alarm_cond
;   RD3      buzzer (BC337)       <- alarm_on, beeps 0.5 s on / 0.5 s off
;
; Calls (main loop only, bank 0 on entry and on return):
;   io_init        sys_init
;   io_inputs      every 10 ms (door + button debounce)
;   io_outputs     every 10 ms (LEDs, buzzer)
;   io_adc_sample  every 1 s, before alarm_second
;   io_apply_fan   when cmd_flags.CMD_FAN is set (clears the flag)
; =============================================================================

        PROCESSOR 16F877
        #include <xc.inc>
        #include "config.inc"

        PSECT udata_bank0,global,class=BANK0,space=1,delta=1,noexec
        PSECT udata_bank1,global,class=BANK1,space=1,delta=1,noexec
        PSECT code,global,class=CODE,delta=2

        GLOBAL adc_value, door_open, alarm_on, alarm_cond, fan_pct, cmd_flags
        GLOBAL tick_count
        GLOBAL io_init, io_inputs, io_outputs, io_adc_sample, io_apply_fan

B_C             EQU 0           ; STATUS bits (no names in this DFP)
B_Z             EQU 2
ADC_GO_BIT      EQU 2           ; ADCON0.GO/DONE
DEBOUNCE_TICKS  EQU 5           ; input must be stable 5 x 10 ms = 50 ms

        PSECT udata_bank1
door_cnt:       DS 1            ; ticks the door pin differs from door_open
btn_cnt:        DS 1            ; ticks the button differs from btn_down
btn_down:       DS 1            ; debounced button: 1 = pressed

        PSECT code

; -----------------------------------------------------------------------------
; io_init - pins, ADC, PWM
; -----------------------------------------------------------------------------
io_init:
        BANKSEL PORTD                   ; outputs off before they are enabled
        bcf     PORTD, LED_RED_BIT
        bcf     PORTD, LED_GREEN_BIT
        bcf     PORTD, BUZZER_BIT
        clrf    CCPR1L                  ; fan off until CMD_FAN is applied

        BANKSEL TRISD                   ; ---- bank 1 ----
        bcf     BANKMASK(TRISD), LED_RED_BIT
        bcf     BANKMASK(TRISD), LED_GREEN_BIT
        bcf     BANKMASK(TRISD), BUZZER_BIT
        bsf     BANKMASK(TRISB), DOOR_BIT
        bsf     BANKMASK(TRISB), MUTE_BTN_BIT
        bcf     BANKMASK(TRISB), 3      ; prevent a weak pull-up on RB3/PGM (LVP)
        bcf     BANKMASK(OPTION_REG), 7 ; RBPU = 0: PORTB internal pull-ups on
        bsf     BANKMASK(TRISA), 0      ; RA0 input
        movlw   0Eh                     ; ADFM = 0 (left), AN0 analog, rest digital
        movwf   BANKMASK(ADCON1)
        bcf     BANKMASK(TRISC), 2      ; RC2 = CCP1 output (only this bit)
        movlw   99                      ; 100 counts x 1 us (1:4) = 10 kHz
        movwf   BANKMASK(PR2)
        clrf    BANKMASK(door_cnt)
        clrf    BANKMASK(btn_cnt)
        clrf    BANKMASK(btn_down)

        BANKSEL ADCON0                  ; ---- bank 0 ----
        movlw   81h                     ; Fosc/32 (Tad 2 us), channel AN0, ADON
        movwf   ADCON0
        movlw   0Ch                     ; CCP1 = PWM mode
        movwf   CCP1CON
        movlw   05h                     ; Timer2 on, prescaler 1:4
        movwf   T2CON
        return

; -----------------------------------------------------------------------------
; io_adc_sample - convert AN0, adc_value = ADRESH (takes about 25 us)
; -----------------------------------------------------------------------------
io_adc_sample:
        BANKSEL ADCON0
        bsf     ADCON0, ADC_GO_BIT
ias_wait:
        btfsc   ADCON0, ADC_GO_BIT
        goto    ias_wait
        movf    ADRESH, w
        movwf   adc_value
        return

; -----------------------------------------------------------------------------
; io_apply_fan - CCPR1L = fan_pct. With PR2 = 99 the 10-bit duty is
; CCPR1L x 4 out of 400, so fan_pct 0..100 is directly 0..100 %.
; -----------------------------------------------------------------------------
io_apply_fan:
        BANKSEL cmd_flags
        bcf     cmd_flags, CMD_FAN
        movf    fan_pct, w
        movwf   CCPR1L
        return

; -----------------------------------------------------------------------------
; io_inputs - debounce door switch and mute button (every 10 ms)
; -----------------------------------------------------------------------------
io_inputs:
        ; ---- Door: RB0 high = open (switch pressed to GND when closed) ----
        BANKSEL PORTB
        movlw   0
        btfsc   PORTB, DOOR_BIT
        movlw   1                       ; W = raw door state
        xorwf   door_open, w            ; Z = 1 -> same as debounced value
        BANKSEL door_cnt
        btfsc   STATUS, B_Z
        goto    ii_door_same
        incf    BANKMASK(door_cnt), f
        movlw   DEBOUNCE_TICKS
        xorwf   BANKMASK(door_cnt), w
        btfss   STATUS, B_Z
        goto    ii_button
        clrf    BANKMASK(door_cnt)      ; stable long enough: accept it
        BANKSEL door_open
        movlw   1
        xorwf   door_open, f
        goto    ii_button
ii_door_same:
        clrf    BANKMASK(door_cnt)

        ; ---- Mute button: RB1 low = pressed; a new press sets CMD_MUTE ----
ii_button:
        BANKSEL PORTB
        movlw   0
        btfss   PORTB, MUTE_BTN_BIT
        movlw   1                       ; W = raw pressed
        BANKSEL btn_down
        xorwf   BANKMASK(btn_down), w   ; Z = 1 -> same as debounced value
        btfsc   STATUS, B_Z
        goto    ii_btn_same
        incf    BANKMASK(btn_cnt), f
        movlw   DEBOUNCE_TICKS
        xorwf   BANKMASK(btn_cnt), w
        btfss   STATUS, B_Z
        goto    ii_done
        clrf    BANKMASK(btn_cnt)
        movlw   1
        xorwf   BANKMASK(btn_down), f
        btfss   BANKMASK(btn_down), 0   ; released -> nothing to do
        goto    ii_done
        BANKSEL cmd_flags               ; pressed -> same as $M# from the PC
        bsf     cmd_flags, CMD_MUTE
        return
ii_btn_same:
        clrf    BANKMASK(btn_cnt)
ii_done:
        BANKSEL PORTB
        return

; -----------------------------------------------------------------------------
; io_outputs - LEDs from alarm_cond, buzzer from alarm_on (every 10 ms)
; -----------------------------------------------------------------------------
io_outputs:
        BANKSEL PORTD
        movf    alarm_cond, f
        btfsc   STATUS, B_Z
        goto    io_led_ok
        bsf     PORTD, LED_RED_BIT      ; problem: red on, green off
        bcf     PORTD, LED_GREEN_BIT
        goto    io_buzzer
io_led_ok:
        bcf     PORTD, LED_RED_BIT      ; all good: green on
        bsf     PORTD, LED_GREEN_BIT
io_buzzer:
        movf    alarm_on, f             ; buzzer on in the first half second
        btfsc   STATUS, B_Z
        goto    io_buz_off
        movlw   TICKS_PER_SEC / 2
        subwf   tick_count, w           ; C = 1 -> second half: off
        btfsc   STATUS, B_C
        goto    io_buz_off
        bsf     PORTD, BUZZER_BIT
        return
io_buz_off:
        bcf     PORTD, BUZZER_BIT
        return

        END
