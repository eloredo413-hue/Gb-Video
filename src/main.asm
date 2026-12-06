; Game Boy Color video player.
;
; Picture: 160x96 (240 tiles) in 4 shades, letterboxed on the 160x144 screen.
; A new picture every PERIOD screen refreshes.
;
; * The main loop decodes the next picture into one of two WRAM buffers:
;   each tile is either new data from the ROM or a copy of the same tile
;   from the other buffer (which holds the previous picture).
; * The VBlank interrupt hands a finished buffer to HBlank DMA, which copies
;   it into the hidden VRAM bank over two refreshes (120 x 16 bytes each).
;   At the start of the next period the two VRAM banks swap: the BG map at
;   $9800 uses tiles from bank 0, the one at $9C00 from bank 1, and LCDC
;   bit 3 picks the map.
; * Sound: channel 3 outputs a constant level and a timer interrupt writes
;   the master volume NR50 16384 times a second, so the volume is the
;   waveform (left + right give 15 levels). The VBlank interrupt keeps a
;   256-byte ring of samples in WRAM topped up from the ROM.
; Runs in double-speed mode.

INCLUDE "config.inc"
INCLUDE "src/font.inc"

DEF rP1    EQU $FF00
DEF rTMA   EQU $FF06
DEF rTAC   EQU $FF07
DEF rIF    EQU $FF0F
DEF rNR30  EQU $FF1A
DEF rNR32  EQU $FF1C
DEF rNR33  EQU $FF1D
DEF rNR34  EQU $FF1E
DEF rNR12  EQU $FF12
DEF rNR22  EQU $FF17
DEF rNR42  EQU $FF21
DEF rNR50  EQU $FF24
DEF rNR51  EQU $FF25
DEF rNR52  EQU $FF26
DEF rWAVE  EQU $FF30
DEF rLCDC  EQU $FF40
DEF rSTAT  EQU $FF41
DEF rSCY   EQU $FF42
DEF rSCX   EQU $FF43
DEF rLY    EQU $FF44
DEF rBGP   EQU $FF47
DEF rKEY1  EQU $FF4D
DEF rVBK   EQU $FF4F
DEF rHDMA1 EQU $FF51
DEF rHDMA2 EQU $FF52
DEF rHDMA3 EQU $FF53
DEF rHDMA4 EQU $FF54
DEF rHDMA5 EQU $FF55
DEF rBCPS  EQU $FF68
DEF rBCPD  EQU $FF69
DEF rSVBK  EQU $FF70
DEF rIE    EQU $FFFF

DEF LCDC_ON  EQU %10010001     ; LCD on, tiles at $8000, BG map $9800, BG on
DEF IE_VBLANK EQU %001
DEF IE_TIMER  EQU %100
DEF TOP_ROW   EQU 3            ; picture rows 3..14 of the 18 visible
DEF BLACK_TILE EQU 240

DEF wBufA EQU $C000            ; 3840 bytes each, $1000 apart
DEF wBufB EQU $D000
DEF wRing EQU $CF00            ; 256-byte audio ring

SECTION "HRAM vars", HRAM
hRd:        db      ; audio ring read index (timer interrupt)
hNib:       db      ; 1 = high nibble was just played
hWr:        db      ; audio ring write index (VBlank refill)
hAudBankLo: db
hAudBankHi: db
hAudPtrLo:  db
hAudPtrHi:  db
hVidBankLo: db
hVidBankHi: db
hVidPtrLo:  db
hVidPtrHi:  db
hTarget:    db      ; high byte of the buffer being decoded
hReady:     db      ; 1 = a decoded picture waits in hReadyBuf
hReadyBuf:  db
hXferSrc:   db      ; buffer being copied to VRAM
hXfer:      db      ; 1 = the hidden VRAM bank got a new picture this period
hPart2:     db      ; 1 = second half still to start
hBack:      db      ; hidden VRAM bank
hPhase:     db      ; refresh within the period
hStarted:   db      ; sound timer running
hFrames:    db      ; refresh counter
hCount:     db

SECTION "VBlank vector", ROM0[$40]
    jp VBlankISR

SECTION "Timer vector", ROM0[$50]
    jp TimerISR

SECTION "Header", ROM0[$100]
    nop
    jp Start
    ds $150 - @, 0

SECTION "NR50 tables", ROM0, ALIGN[8]
NrLut:          ; page 0: byte -> NR50 for the high nibble, page 1: low nibble
    NR50_LUTS

SECTION "Code", ROM0
TimerISR:
    push af
    push hl
    ldh a, [hRd]
    ld l, a
    ld h, HIGH(wRing)
    ldh a, [hNib]
    xor 1
    ldh [hNib], a
    ld a, [hl]
    ld l, a
    jr z, .low
    ld h, HIGH(NrLut)
    ld a, [hl]
    ldh [rNR50], a
    pop hl
    pop af
    reti
.low
    ld h, HIGH(NrLut) + 1
    ld a, [hl]
    ldh [rNR50], a
    ldh a, [hRd]
    inc a
    ldh [hRd], a
    pop hl
    pop af
    reti

VBlankISR:
    push af
    push bc
    push de
    push hl
    ldh a, [hFrames]
    inc a
    ldh [hFrames], a
    ldh a, [hPhase]
    or a
    jr nz, .phase1

    ; start of a period: show the picture that was copied last period
    ldh a, [hXfer]
    or a
    jr z, .noSwap
    ldh a, [rLCDC]
    xor %1000
    ldh [rLCDC], a
    ldh a, [hBack]
    xor 1
    ldh [hBack], a
    xor a
    ldh [hXfer], a
    ldh a, [hStarted]
    or a
    jr nz, .noSwap
    inc a                       ; first picture is up: start the sound
    ldh [hStarted], a
    ld a, TIMER_TMA
    ldh [rTMA], a
    ldh a, [rIE]
    or IE_TIMER
    ldh [rIE], a
    ld a, %101                  ; 262144 Hz (524288 Hz in double speed)
    ldh [rTAC], a
.noSwap
    ; copy the next picture (if decoded) into the hidden bank
    ldh a, [hReady]
    or a
    jr z, .phaseDone
    xor a
    ldh [hReady], a
    inc a
    ldh [hXfer], a
    ldh [hPart2], a
    ldh a, [hBack]
    ldh [rVBK], a
    ldh a, [hReadyBuf]
    ldh [hXferSrc], a
    ldh [rHDMA1], a
    xor a
    ldh [rHDMA2], a
    ldh [rHDMA3], a             ; -> $8000
    ldh [rHDMA4], a
    ld a, $80 | (120 - 1)       ; HBlank DMA, 1920 bytes
    ldh [rHDMA5], a
    jr .phaseDone

.phase1
    dec a
    jr nz, .phaseDone
    ldh a, [hPart2]
    or a
    jr z, .phaseDone
    xor a
    ldh [hPart2], a
    ldh a, [hXferSrc]
    add $07
    ldh [rHDMA1], a
    ld a, $80
    ldh [rHDMA2], a
    ldh [rHDMA4], a
    ld a, $07                   ; -> $8780
    ldh [rHDMA3], a
    ld a, $80 | (120 - 1)
    ldh [rHDMA5], a

.phaseDone
    ldh a, [hPhase]
    inc a
    cp PERIOD
    jr c, .ph
    xor a
.ph
    ldh [hPhase], a
    ei                          ; the sound timer may interrupt the rest

    ; top up the audio ring
    ldh a, [hWr]
    ld e, a
    ld d, HIGH(wRing)
    ld b, a
    ldh a, [hRd]
    sub b
    dec a
    jr z, .ringFull
    ld c, a
    ldh a, [hAudBankHi]         ; (high bit first: some emulators treat
    ld [$3000], a               ;  $3000 like $2000)
    ldh a, [hAudBankLo]
    ld [$2000], a
    ldh a, [hAudPtrLo]
    ld l, a
    ldh a, [hAudPtrHi]
    ld h, a
.copy
    ld a, [hl+]
    ld [de], a
    inc e
    bit 7, h
    jr nz, .nextBank
.copied
    dec c
    jr nz, .copy
    ld a, e
    ldh [hWr], a
    ld a, l
    ldh [hAudPtrLo], a
    ld a, h
    ldh [hAudPtrHi], a
    ldh a, [hVidBankHi]         ; give the decoder its bank back
    ld [$3000], a
    ldh a, [hVidBankLo]
    ld [$2000], a
.ringFull
    pop hl
    pop de
    pop bc
    pop af
    reti
.nextBank
    ldh a, [hAudBankLo]
    add 1
    ldh [hAudBankLo], a
    ld b, a
    ldh a, [hAudBankHi]
    adc 0
    ldh [hAudBankHi], a
    ld [$3000], a
    ld a, b
    ld [$2000], a
    ld hl, $4000
    jr .copied

Start:
    ldh a, [rKEY1]              ; reads $FF on a Game Boy without color
    inc a
    jr nz, .cgb
    jp NeedsColor
.cgb
    di
    ld sp, $E000
    xor a
    ldh [rIE], a
    ldh [rIF], a
    ldh a, [rKEY1]
    bit 7, a
    jr nz, .fast
    ld a, $30
    ldh [rP1], a
    ld a, 1
    ldh [rKEY1], a
    stop                        ; switch to double speed
.fast
Restart:
    di
    ld sp, $E000
    xor a
    ldh [rIE], a
    ldh [rTAC], a
.waitVBlank
    ldh a, [rLY]
    cp 144
    jr c, .waitVBlank
    xor a
    ldh [rLCDC], a
    ldh [rSCX], a
    ldh [rSCY], a
    ldh [rSVBK], a              ; (0 = bank 1 at $D000)

    ; sound: channel 3 holds a constant level, routed to both sides
    ldh [rNR52], a              ; reset the sound chip
    ld a, $80
    ldh [rNR52], a
    xor a
    ldh [rNR12], a
    ldh [rNR22], a
    ldh [rNR42], a
    ldh [rNR30], a
    ld a, NR50_CENTER
    ldh [rNR50], a
    ld a, $FF
    ld c, LOW(rWAVE)
.wave
    ldh [c], a
    inc c
    bit 6, c                    ; until $FF40
    jr z, .wave
    ld a, $44
    ldh [rNR51], a
    ld a, $20                   ; 100% output level
    ldh [rNR32], a
    xor a
    ldh [rNR33], a
    ld a, $80
    ldh [rNR30], a              ; DAC on
    ld a, $87
    ldh [rNR34], a              ; trigger: the same level forever

    ; VRAM: both banks cleared (black)
    ld a, 1
    ldh [rVBK], a
    call ClearVRAM
    ld hl, $9C00                ; map $9C00 takes tiles from bank 1
    ld bc, $400
    ld d, %1000
    call Fill
    xor a
    ldh [rVBK], a
    call ClearVRAM
    ld hl, $9800
    call DrawMap
    ld hl, $9C00
    call DrawMap

    ; palette 0: black, dark grey, light grey, white
    ld a, $80
    ldh [rBCPS], a
    ld hl, Palette
    ld b, 8
.pal
    ld a, [hl+]
    ldh [rBCPD], a
    dec b
    jr nz, .pal

    ; WRAM buffers start black, like VRAM
    ld hl, wBufA
    ld bc, 240 * 16
    ld d, 0
    call Fill
    ld hl, wBufB                ; (stops short of the stack at $DFxx)
    ld bc, 240 * 16
    call Fill

    ; state
    xor a
    ld hl, hRd
    ld b, hCount - hRd + 1
.vars
    ld [hl+], a
    dec b
    jr nz, .vars
    ld a, 1
    ldh [hBack], a
    ld a, LOW(AUDIO_BANK)
    ldh [hAudBankLo], a
    ld a, HIGH(AUDIO_BANK)
    ldh [hAudBankHi], a
    ld a, $40
    ldh [hAudPtrHi], a
    ldh [hVidPtrHi], a
    ld a, HIGH(VIDEO_BANK)
    ldh [hVidBankHi], a
    ld [$3000], a
    ld a, LOW(VIDEO_BANK)
    ldh [hVidBankLo], a
    ld [$2000], a
    ld a, HIGH(wBufA)
    ldh [hTarget], a

    ld a, LCDC_ON
    ldh [rLCDC], a
    xor a
    ldh [rIF], a
    ld a, IE_VBLANK
    ldh [rIE], a
    ei

MainLoop:
    ldh a, [hReady]             ; wait until the last picture was taken
    or a
    jr nz, MainLoop
    ldh a, [hVidPtrLo]
    ld l, a
    ldh a, [hVidPtrHi]
    ld h, a
.cmd
    ld a, [hl+]
    or a
    jr z, .picture
    dec a
    jp nz, .end
    ldh a, [hVidBankLo]         ; $01: next bank
    add 1
    ldh [hVidBankLo], a
    ld b, a
    ldh a, [hVidBankHi]
    adc 0
    ldh [hVidBankHi], a
    ld [$3000], a
    ld a, b
    ld [$2000], a
    ld hl, $4000
    jr .cmd

.picture
    ldh a, [hTarget]
    ld d, a
    ld e, 0
    ld a, 30
    ldh [hCount], a
.byte
    ld a, [hl+]
    ld c, a
    ld b, 8
.bit
    sla c
    jr c, .new
    push hl                     ; unchanged: copy from the other buffer
    ld a, d
    xor $10
    ld h, a
    ld l, e
    REPT 15
    ld a, [hl+]
    ld [de], a
    inc e
    ENDR
    ld a, [hl]
    ld [de], a
    inc de
    pop hl
    dec b
    jr nz, .bit
    jr .byteDone
.new
    REPT 15
    ld a, [hl+]
    ld [de], a
    inc e
    ENDR
    ld a, [hl+]
    ld [de], a
    inc de
    dec b
    jr nz, .bit
.byteDone
    ldh a, [hCount]
    dec a
    ldh [hCount], a
    jr nz, .byte

    ld a, l
    ldh [hVidPtrLo], a
    ld a, h
    ldh [hVidPtrHi], a
    ldh a, [hTarget]
    ldh [hReadyBuf], a
    xor HIGH(wBufA ^ wBufB)
    ldh [hTarget], a
    ld a, 1
    ldh [hReady], a
    jp MainLoop

.end                            ; let the last picture show, then start over
    ldh a, [hReady]
    or a
    jr nz, .end
    xor a
    ldh [hFrames], a
.hold
    ldh a, [hFrames]
    cp PERIOD * 2 + 90
    jr c, .hold
    jp Restart

ClearVRAM:
    ld hl, $8000
    ld bc, $2000
    ld d, 0
    ; fall through
Fill:                           ; hl = dest, bc = count, d = value
    ld a, d
    ld [hl+], a
    dec bc
    ld a, b
    or c
    jr nz, Fill
    ret

DrawMap:                        ; hl = map; black rows around 20x12 picture tiles
    ld b, 0                     ; row
.row
    ld c, 0                     ; column
.col
    ld a, b
    sub TOP_ROW
    jr c, .black
    cp 12
    jr nc, .black
    ld e, a                     ; tile = row * 20 + column
    add a
    add a
    add e
    add a
    add a
    add c
    jr .put
.black
    ld a, BLACK_TILE
.put
    ld [hl+], a
    inc c
    ld a, c
    cp 32
    jr nz, .col
    inc b
    ld a, b
    cp 18
    jr nz, .row
    ret

Palette:
    GREY_PALETTE

; An original Game Boy (or Pocket) can't play the video: say so on screen.
NeedsColor:
    di
    ld sp, $E000
.wait
    ldh a, [rLY]
    cp 144
    jr c, .wait
    xor a
    ldh [rLCDC], a
    ldh [rNR52], a              ; sound off
    ldh [rSCX], a
    ldh [rSCY], a
    ld hl, $8000
    ld de, FontTiles
    ld bc, FontTilesEnd - FontTiles
.tiles
    ld a, [de]
    inc de
    ld [hl+], a
    dec bc
    ld a, b
    or c
    jr nz, .tiles
    ld hl, $9800
    ld bc, $400
    ld d, 0
    call Fill
    ld de, Message
.line
    ld a, [de]                  ; each line: map address, text, 0
    inc de
    cp $FF
    jr z, .show
    ld l, a
    ld a, [de]
    inc de
    ld h, a
.char
    ld a, [de]
    inc de
    cp $FF
    jr z, .line
    ld [hl+], a
    jr .char
.show
    ld a, %11100100
    ldh [rBGP], a
    ld a, LCDC_ON
    ldh [rLCDC], a
.stop
    halt
    jr .stop

FontTiles:
    FONT_TILES
FontTilesEnd:

MACRO TEXT                      ; row, text (centered)
    dw $9800 + \1 * 32 + (20 - STRLEN(\2)) / 2
    db \2, $FF
ENDM
Message:
    TEXT 6, "THIS VIDEO NEEDS"
    TEXT 8, "A GAME BOY COLOR"
    TEXT 10, "OR GAME BOY ADVANCE"
    db $FF
