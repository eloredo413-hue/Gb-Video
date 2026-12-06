; Game Boy Color video player, in color.
;
; Picture: 160x96 (240 tiles), letterboxed on the 160x144 screen. Each
; picture has 8 palettes of 4 colors; each tile uses one (its BG map
; attribute). A new picture every PERIOD screen refreshes.
;
; * The main loop builds the next picture in one WRAM buffer: new tiles
;   from the ROM overwrite old ones in place (it waits until the buffer has
;   been copied to VRAM). It also copies the picture's palettes and its list
;   of BG map attribute changes to WRAM, and keeps the sound ring topped up.
; * The VBlank interrupt hands the buffer to HBlank DMA, which copies it into
;   the hidden VRAM bank over two refreshes (120 x 16 bytes each), and
;   writes the attribute changes into the hidden BG map (up to
;   ATTR_PER_VBLANK per refresh). At the start of the next period it shows
;   the new picture: LCDC bit 3 switches between the map at $9800 (tiles
;   from bank 0) and the one at $9C00 (bank 1), and the new palettes go in
;   in the same VBlank.
; * Sound: channel 3 outputs a constant level and a timer interrupt writes
;   the master volume NR50 16384 times a second, so the volume is the
;   waveform (left + right give 15 levels), from a 256-byte ring in WRAM.
; Runs in double-speed mode. On an original Game Boy it shows a message.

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

DEF wRing  EQU $C000           ; 256-byte sound ring
DEF wPal   EQU $C100           ; 2 x 64 bytes of palettes
DEF wAttr0 EQU $C200           ; 2 attribute lists, up to 3 x 64 x PERIOD bytes each
DEF wAttr1 EQU $C200 + 3 * ATTR_PER_VBLANK * PERIOD
DEF wTiles EQU $D000           ; 3840 bytes, copied to VRAM by HBlank DMA
    ASSERT wAttr1 + 3 * ATTR_PER_VBLANK * PERIOD <= $D000

SECTION "HRAM vars", HRAM
hRd:        db      ; sound ring read index (timer interrupt)
hNib:       db      ; 1 = high nibble was just played
hWr:        db      ; sound ring write index (main loop)
hAudBankLo: db
hAudBankHi: db
hAudPtrLo:  db
hAudPtrHi:  db
hVidBankLo: db
hVidBankHi: db
hVidPtrLo:  db
hVidPtrHi:  db
hSlot:      db      ; palette/attribute slot the main loop fills next
hReady:     db      ; 1 = a decoded picture waits
hReadySlot: db
hReadyN:    db      ; its number of attribute changes
hXfer:      db      ; 1 = the hidden VRAM bank got a new picture this period
hShowSlot:  db      ; palettes to load when it is shown
hPart2:     db      ; 1 = second half still to start
hBack:      db      ; hidden VRAM bank
hPhase:     db      ; refresh within the period
hStarted:   db      ; sound timer running
hFrames:    db      ; refresh counter
hCount:     db
hAttrLo:    db      ; attribute changes still to write
hAttrHi:    db
hAttrN:     db
hEnd:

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
    jp nz, .phase1

    ; start of a period: show the picture that was copied last period
    ldh a, [hXfer]
    or a
    jp z, .noSwap
    ldh a, [rLCDC]
    xor %1000
    ldh [rLCDC], a
    ldh a, [hBack]
    xor 1
    ldh [hBack], a
    xor a
    ldh [hXfer], a
    ld a, $80                   ; its palettes, in the same VBlank
    ldh [rBCPS], a
    ldh a, [hShowSlot]
    rrca
    rrca                        ; slot * 64
    add LOW(wPal)
    ld l, a
    ld h, HIGH(wPal)
    ld c, LOW(rBCPD)
    REPT 64
    ld a, [hl+]
    ldh [c], a
    ENDR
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
    ld a, HIGH(wTiles)
    ldh [rHDMA1], a
    xor a
    ldh [rHDMA2], a
    ldh [rHDMA3], a             ; -> $8000
    ldh [rHDMA4], a
    ld a, $80 | (120 - 1)       ; HBlank DMA, 1920 bytes
    ldh [rHDMA5], a
    ldh a, [hReadySlot]         ; its palettes and attribute changes
    ldh [hShowSlot], a
    or a
    ld a, LOW(wAttr0)
    ld b, HIGH(wAttr0)
    jr z, .slot0
    ld a, LOW(wAttr1)
    ld b, HIGH(wAttr1)
.slot0
    ldh [hAttrLo], a
    ld a, b
    ldh [hAttrHi], a
    ldh a, [hReadyN]
    ldh [hAttrN], a
    jr .phaseDone

.phase1
    dec a
    jr nz, .phaseDone
    ldh a, [hPart2]
    or a
    jr z, .phaseDone
    xor a
    ldh [hPart2], a
    ld a, HIGH(wTiles + $780)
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

    ; attribute changes for the hidden map (VRAM bank 1)
    ldh a, [hAttrN]
    or a
    jr z, .attrDone
    cp ATTR_PER_VBLANK + 1
    jr c, .few
    ld a, ATTR_PER_VBLANK
.few
    ld c, a
    ldh a, [hAttrN]
    sub c
    ldh [hAttrN], a
    ldh a, [hAttrLo]
    ld l, a
    ldh a, [hAttrHi]
    ld h, a
    ld a, 1
    ldh [rVBK], a
.attr
    ld a, [hl+]
    ld e, a
    ld a, [hl+]
    ld d, a
    ld a, [hl+]
    ld [de], a
    dec c
    jr nz, .attr
    ldh a, [hBack]              ; HBlank DMA writes to the hidden bank
    ldh [rVBK], a
    ld a, l
    ldh [hAttrLo], a
    ld a, h
    ldh [hAttrHi], a
.attrDone
    pop hl
    pop de
    pop bc
    pop af
    reti

; Top up the sound ring from the ROM. Keeps all registers but af.
Refill:
    push bc
    push de
    push hl
    ldh a, [hWr]
    ld e, a
    ld d, HIGH(wRing)
    ld b, a
    ldh a, [hRd]
    sub b
    dec a
    jr z, .full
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
    ldh a, [hVidBankHi]         ; back to the video bank
    ld [$3000], a
    ldh a, [hVidBankLo]
    ld [$2000], a
.full
    pop hl
    pop de
    pop bc
    ret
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

    ; VRAM: both banks cleared, maps with palette 0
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

    ; all palettes black until the first picture
    ld a, $80
    ldh [rBCPS], a
    ld b, 64
    xor a
.pal
    ldh [rBCPD], a
    dec b
    jr nz, .pal

    ld hl, wTiles               ; the picture buffer starts black, like VRAM
    ld bc, 240 * 16
    ld d, 0
    call Fill

    ; state
    xor a
    ld hl, hRd
    ld b, hEnd - hRd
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
    call Refill

    ld a, LCDC_ON
    ldh [rLCDC], a
    xor a
    ldh [rIF], a
    ld a, IE_VBLANK
    ldh [rIE], a
    ei

MainLoop:
    call Refill
    ldh a, [hReady]             ; wait until the last picture was taken
    or a
    jr nz, MainLoop
    ldh a, [hPart2]             ; ... and has been copied out of the buffer
    or a
    jr nz, MainLoop
    ldh a, [rHDMA5]
    inc a                       ; $FF: no transfer running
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
    ldh a, [hSlot]              ; palettes
    rrca
    rrca
    add LOW(wPal)
    ld e, a
    ld d, HIGH(wPal)
    ld c, 64
.palCopy
    ld a, [hl+]
    ld [de], a
    inc e
    dec c
    jr nz, .palCopy
    ld a, [hl+]                 ; attribute changes: N x 3 bytes
    ldh [hReadyN], a
    ld c, a
    ldh a, [hSlot]
    or a
    ld de, wAttr0
    jr z, .attrSlot
    ld de, wAttr1
.attrSlot
    ld a, c
    or a
    jr z, .tiles
.attrCopy
    REPT 3
    ld a, [hl+]
    ld [de], a
    inc de
    ENDR
    dec c
    jr nz, .attrCopy

.tiles
    ld de, wTiles
    ld a, 30
    ldh [hCount], a
.byte
    call Refill
    ld a, [hl+]
    ld c, a
    ld b, 8
.bit
    sla c
    jr c, .new
    ld a, e                     ; unchanged: skip it
    add 16
    ld e, a
    jr nc, .next
    inc d
    jr .next
.new
    REPT 15
    ld a, [hl+]
    ld [de], a
    inc e
    ENDR
    ld a, [hl+]
    ld [de], a
    inc de
.next
    dec b
    jr nz, .bit
    ldh a, [hCount]
    dec a
    ldh [hCount], a
    jr nz, .byte

    ld a, l
    ldh [hVidPtrLo], a
    ld a, h
    ldh [hVidPtrHi], a
    ldh a, [hSlot]
    ldh [hReadySlot], a
    xor 1
    ldh [hSlot], a
    ld a, 1
    ldh [hReady], a
    jp MainLoop

.end                            ; let the last picture show, then start over
    call Refill
    ldh a, [hReady]
    or a
    jr nz, .end
    xor a
    ldh [hFrames], a
.hold
    call Refill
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
