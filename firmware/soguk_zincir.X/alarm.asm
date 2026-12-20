; =============================================================================
; alarm.asm - Alarm decision logic (Cold Chain Monitor, PIC16F877, PIC-AS)
; Owner   : Bil-1
;
; Reads   : adc_value, door_open (written by the ADC / GPIO modules)
; Writes  : alarm_cond  1 = a problem exists right now (red LED on, field C:)
;           alarm_on    1 = alarm is sounding, i.e. alarm_cond and not muted
;                       (buzzer on, telemetry field A:)
;
; Rules (same behaviour as the GUI's mock_pic.py):
;   - Temperature alarm starts when adc_value < ADC_OK_MIN or > ADC_OK_MAX
;     (2-8 C) and clears anywhere inside that range.
;   - The debounced door state is evaluated with each reading.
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

        PROCESSOR 16F877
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

AL_MUTED        EQU 0           ; current alarm was muted

; ---- Private state (bank 1: bank 0 is nearly full) -------------------------
        PSECT udata_bank1
al_state:       DS 1

        PSECT code

; -----------------------------------------------------------------------------
; alarm_init - clear private state (sys_init clears alarm_on / alarm_cond)
; -----------------------------------------------------------------------------
alarm_init:
        BANKSEL al_state
        clrf    BANKMASK(al_state)
        BANKSEL adc_value
        return

; -----------------------------------------------------------------------------
; alarm_second - evaluate the alarm once per second
; -----------------------------------------------------------------------------
alarm_second:
        BANKSEL adc_value
        clrf    alarm_cond
        movlw   ADC_OK_MIN
        subwf   adc_value, w            ; C = 0 -> adc < MIN
        btfss   STATUS, B_C
        goto    as_active
        movlw   ADC_OK_MAX + 1
        subwf   adc_value, w            ; C = 1 -> adc > MAX
        btfsc   STATUS, B_C
        goto    as_active
        movf    door_open, f            ; Z = 1 -> closed
        btfss   STATUS, B_Z
        goto    as_active
        BANKSEL al_state                ; no problem: cancel mute, stay quiet
        bcf     BANKMASK(al_state), AL_MUTED
        BANKSEL alarm_on
        clrf    alarm_on
        return
as_active:                              ; problem: sound unless muted
        incf    alarm_cond, f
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
