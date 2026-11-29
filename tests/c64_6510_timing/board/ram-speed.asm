; SPDX-License-Identifier: GPL-3.0-only
; ACME: acme -f cbm -o ram-speed.prg -l ram-speed.sym ram-speed.asm
; C906 elapsed-time test. All state is private RAM apart from reading the
; VIC raster and using KERNAL CHROUT. Leave the turbo and display as found.
!cpu 6510
vic_ctrl = $d011
vic_line = $d012
chrout = $ffd2
frames = 128

* = $0801
    !word basic_end
    !word 10
    !byte $9e
    !text "2061"
    !byte 0
basic_end:
    !word 0
start:
    php
    pha
    txa
    pha
    tya
    pha
    cld
    ldx #<heading
    ldy #>heading
    jsr print_string

    ; Identify PAL from a real raster line above 271. NTSC R8 wraps at 262.
    ; Begin at the start of the 9th raster bit's high phase.
    php
    sei
    lda #0
    sta is_pal
wait_low:
    bit vic_ctrl
    bmi wait_low
wait_high:
    bit vic_ctrl
    bpl wait_high
detect:
    bit vic_ctrl
    bpl detected
    lda vic_line
    cmp #16
    bcc detect
    bit vic_ctrl
    bpl detected
    inc is_pal
detected:
    plp
    lda is_pal
    beq show_ntsc
    ldx #<pal_text
    ldy #>pal_text
    bne show_model
show_ntsc:
    ldx #<ntsc_text
    ldy #>ntsc_text
show_model:
    jsr print_string

    ; A direct PRG launch resets the C64. Allow the two-second turbo
    ; reset window plus the default half-second IEC holdoff to finish.
    ; Even at the NTSC frame rate 160 frames takes over 2.6 seconds.
    ldx #160
settle_frame:
    bit vic_line
    bmi settle_frame
settle_rise:
    bit vic_line
    bpl settle_rise
    dex
    bne settle_frame
    lda #0
    sta blocks
    sta blocks+1
    sta blocks+2
    lda #frames
    sta remaining
    lda #$80
    sta previous
    php
    sei
sync_low:
    bit vic_line
    bmi sync_low
sync_high:
    bit vic_line
    bpl sync_high
    jmp timed_block

; Each backward branch and its destination fit in one four-byte word and
; in one page. LDX #0, 256 DEX, 255 taken BNE and one untaken = 1,281
; classic 6510 cycles. The two loops total 2,562. Give no credit for JMP,
; counting, I/O polling or time spent in any IRQ/NMI or DMA activity.
* = $08fe
timed_block:
    ldx #0
spin_a:
    dex
    bne spin_a
    ldx #0
    jmp spin_b
spin_b:
    dex
    bne spin_b
    lda vic_line
    and #$80
    cmp previous
    beq count_block
    sta previous
    cmp #$80
    bne count_block
    dec remaining
    beq measured
count_block:
    inc blocks
    bne timed_block
    inc blocks+1
    bne timed_block
    inc blocks+2
    jmp timed_block
measured:
    ; The last block may straddle the final raster edge. Exclude it.
    plp
    ldx #<blocks_text
    ldy #>blocks_text
    jsr print_string
    !for i,0,2 {
        lda blocks+i
        sta number+i
    }
    ldx #7                 ; print as integer
    jsr print_number
    lda #13
    jsr chrout

    ; Hundredths of MHz = blocks * 2562 * frame_hz / (128 * 10000).
    ; Round the calibration downward as well as the final result.
    ; PAL frame_hz = 150e6*38.25 / (7*26*32*63*312)
    ; NTSC frame_hz = 150e6*24   / (5*22*32*65*263)
    ; Factor is the formula above, per block, scaled by 65,536.
    ldx #<7847
    ldy #>7847
    lda is_pal
    beq set_factor
    ldx #<6574
    ldy #>6574
set_factor:
    stx factor
    sty factor+1
    lda #0
    ldx #4
clear_product:
    sta product,x
    sta shifted,x
    dex
    bpl clear_product
    !for i,0,2 {
        lda blocks+i
        sta shifted+i
    }
    ldy #16
multiply:
    lsr factor+1
    ror factor
    bcc shift
    clc
    !for i,0,4 {
        lda product+i
        adc shifted+i
        sta product+i
    }
shift:
    asl shifted
    !for i,1,4 { rol shifted+i }
    dey
    bne multiply
    ldx #<rate_text
    ldy #>rate_text
    jsr print_string
    !for i,0,2 {
        lda product+2+i
        sta number+i
    }
    ldx #5                 ; decimal point before last two digits
    jsr print_number
    ldx #<units_text
    ldy #>units_text
    jsr print_string
    lda product+4
    bne over
    lda product+3
    cmp #>10000
    bcc under
    bne over
    lda product+2
    cmp #<(10000+1)
    bcc under
over:
    ldx #<over_text
    ldy #>over_text
    bne print_result
under:
    ldx #<under_text
    ldy #>under_text
print_result:
    jsr print_string
    pla
    tay
    pla
    tax
    pla
    plp
    rts

print_string:
    stx next_char+1
    sty next_char+2
    ldy #0
next_char:
    lda $ffff,y
    beq string_done
    jsr chrout             ; KERNAL CHROUT preserves X and Y
    iny
    bne next_char
string_done:
    rts

; Print a 24-bit unsigned integer as decimal. X selects the position of
; the final integer digit. The eight table entries cover 0..16,777,215.
print_number:
    stx units_digit
    lda #0
    sta printing
    ldx #0
next_digit:
    ldy #$30
subtract_digit:
    sec
    lda number
    sbc powers_lo,x
    sta trial
    lda number+1
    sbc powers_mid,x
    sta trial+1
    lda number+2
    sbc powers_hi,x
    bcc digit_ready
    sta number+2
    lda trial+1
    sta number+1
    lda trial
    sta number
    iny
    bne subtract_digit
digit_ready:
    cpx units_digit
    bcs emit_digit
    cpy #$30
    bne emit_digit
    lda printing
    beq advance_digit
emit_digit:
    sty printing
    tya
    jsr chrout
    cpx units_digit
    bne advance_digit
    cpx #7
    beq advance_digit
    lda #$2e
    jsr chrout
advance_digit:
    inx
    cpx #8
    bne next_digit
    rts

powers_lo:  !byte <10000000,<1000000,<100000,<10000,<1000,<100,<10,<1
powers_mid: !byte >10000000,>1000000,>100000,>10000,>1000,>100,>10,>1
powers_hi:  !byte ^10000000,^1000000,^100000,^10000,^1000,^100,^10,^1

heading:     !byte 13
             !text "C64 RAM LOOP SPEED V2.0"
             !byte 13,0
pal_text:    !text "PAL / 128 VIC FRAMES / 2.554 S"
             !byte 13,0
ntsc_text:   !text "NTSC / 128 VIC FRAMES / 2.140 S"
             !byte 13,0
blocks_text: !text "COMPLETE 2562-CYCLE BLOCKS: "
             !byte 0
rate_text:   !text "SUSTAINED AT LEAST "
             !byte 0
units_text:  !text " MHZ"
             !byte 13,0
over_text:   !text "PASS: OVER 100 MHZ ON THIS LOOP"
             !byte 13,0
under_text:  !text "100 MHZ NOT EXCEEDED ON THIS LOOP"
             !byte 13,0

blocks:      !fill 3
is_pal:      !byte 0
remaining:   !byte 0
previous:    !byte 0
factor:      !fill 2
shifted:     !fill 5
product:     !fill 5
number:      !fill 3
trial:       !fill 2
units_digit: !byte 0
printing:    !byte 0

!if (spin_a & 3) != 0 { !error "spin A alignment" }
!if (spin_b & 3) != 0 { !error "spin B alignment" }
