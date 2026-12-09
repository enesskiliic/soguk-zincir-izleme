; =============================================================================
; alarm.asm - Alarm decision logic (Cold Chain Monitor, PIC16F877A, PIC-AS)
; Owner   : Bil-1
;
; Reads   : adc_value, door_open (written by the ADC / GPIO modules)
; Writes  : alarm_cond  1 = a problem exists right now (red LED on)
;           alarm_on    1 = alarm is sounding, i.e. alarm_cond and not muted
;                       (buzzer on, telemetry field A:)
;
; Rules (same behaviour as the GUI's mock_pic.py):
;   - Temperature alarm starts when adc_value < ADC_OK_MIN or > ADC_OK_MAX
;     (2-8 C) and ends only when adc_value is back in ADC_CLR_MIN..ADC_CLR_MAX.
;   - Door alarm starts when the door has been open DOOR_ALARM_SEC seconds.
;   - Mute ($M# or mute button -> CMD_MUTE) silences the current alarm:
;     alarm_on = 0, alarm_cond stays 1. The mute is cancelled when the problem
;     is gone, so the next problem sounds again. A mute while there is no
;     problem is ignored.
;
; Calls (main loop only, bank 0 on entry and on return):
;   alarm_init    sys_init
;   alarm_second  every 1 s, after the ADC sample, before log/telemetry
;   alarm_mute    when cmd_flags.CMD_MUTE is set (clears the flag)
; =============================================================================

        PROCESSOR 16F877A
        #include <xc.inc>
        #include "config.inc"

        PSECT udata_bank0,global,class=BANK0,space=1,delta=1,noexec
        PSECT udata_bank1,global,class=BANK1,space=1,delta=1,noexec
        PSECT code,global,class=CODE,delta=2

        GLOBAL adc_value, door_open, alarm_on, alarm_cond, cmd_flags
        GLOBAL alarm_init, alarm_second, alarm_mute

; STATUS bit numbers (C and Z are not defined as names in this DFP)
B_C             EQU 0
B_Z             EQU 2

; al_state bits
AL_TEMP         EQU 0           ; temperature alarm latched (hysteresis)
AL_MUTED        EQU 1           ; current alarm was muted

; ---- Private state (bank 1: bank 0 is nearly full) -------------------------
        PSECT udata_bank1
al_state:       DS 1
door_secs:      DS 1            ; seconds the door has been open, max 255

        PSECT code

; -----------------------------------------------------------------------------
; alarm_init - clear private state (sys_init clears alarm_on / alarm_cond)
; -----------------------------------------------------------------------------
alarm_init:
        BANKSEL al_state
        clrf    BANKMASK(al_state)
        clrf    BANKMASK(door_secs)
        BANKSEL adc_value
        return

; -----------------------------------------------------------------------------
; alarm_second - evaluate the alarm once per second
; -----------------------------------------------------------------------------
alarm_second:
        ; ---- Temperature, with hysteresis --------------------------------
        BANKSEL al_state
        btfsc   BANKMASK(al_state), AL_TEMP
        goto    as_temp_latched

        BANKSEL adc_value               ; not latched: trip outside 64..79
        movlw   ADC_OK_MIN
        subwf   adc_value, w            ; C = 0 -> adc < MIN
        btfss   STATUS, B_C
        goto    as_temp_set
        movlw   ADC_OK_MAX + 1
        subwf   adc_value, w            ; C = 1 -> adc > MAX
        btfss   STATUS, B_C
        goto    as_door
as_temp_set:
        BANKSEL al_state
        bsf     BANKMASK(al_state), AL_TEMP
        goto    as_door

as_temp_latched:                        ; latched: clear only inside 66..78
        BANKSEL adc_value
        movlw   ADC_CLR_MIN
        subwf   adc_value, w            ; C = 0 -> still below
        btfss   STATUS, B_C
        goto    as_door
        movlw   ADC_CLR_MAX + 1
        subwf   adc_value, w            ; C = 1 -> still above
        btfsc   STATUS, B_C
        goto    as_door
        BANKSEL al_state
        bcf     BANKMASK(al_state), AL_TEMP

        ; ---- Door open time ----------------------------------------------
as_door:
        BANKSEL door_open
        movf    door_open, f            ; Z = 1 -> closed
        BANKSEL door_secs               ; (BANKSEL does not change Z)
        btfss   STATUS, B_Z
        goto    as_door_open
        clrf    BANKMASK(door_secs)
        goto    as_eval
as_door_open:
        incfsz  BANKMASK(door_secs), f  ; count up, stop at 255
        goto    as_eval
        decf    BANKMASK(door_secs), f

        ; ---- alarm_cond = temperature alarm OR door open too long ---------
as_eval:                                ; bank 1 selected
        movlw   DOOR_ALARM_SEC
        subwf   BANKMASK(door_secs), w  ; C = 1 -> door_secs >= limit
        btfsc   BANKMASK(al_state), AL_TEMP
        bsf     STATUS, B_C             ; C = condition
        BANKSEL alarm_cond              ; (BANKSEL does not change C)
        clrf    alarm_cond
        btfsc   STATUS, B_C
        incf    alarm_cond, f

        movf    alarm_cond, f
        btfss   STATUS, B_Z
        goto    as_active
        BANKSEL al_state                ; no problem: cancel mute, stay quiet
        bcf     BANKMASK(al_state), AL_MUTED
        BANKSEL alarm_on
        clrf    alarm_on
        return
as_active:                              ; problem: sound unless muted
        BANKSEL al_state
        movlw   1
        btfsc   BANKMASK(al_state), AL_MUTED
        movlw   0
        BANKSEL alarm_on
        movwf   alarm_on
        return

; -----------------------------------------------------------------------------
; alarm_mute - handle CMD_MUTE ($M# from the PC or the mute button)
; -----------------------------------------------------------------------------
alarm_mute:
        BANKSEL cmd_flags
        bcf     cmd_flags, CMD_MUTE
        movf    alarm_cond, f
        btfsc   STATUS, B_Z
        return                          ; nothing to mute
        clrf    alarm_on                ; silence now, not at the next second
        BANKSEL al_state
        bsf     BANKMASK(al_state), AL_MUTED
        BANKSEL alarm_on
        return

        END
