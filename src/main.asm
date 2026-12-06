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
; * Buttons: Start or A pauses, B starts over, Left/Right skip about 5 s
;   (hold to keep going), Up/Down 30 s, Select shows the time bar. Skipping
;   jumps to a restart point: every few seconds the encoder sends a whole
;   picture, listed in the index at $3800.
; * FULL (set by the encoder for its stretch and zoom modes): the picture is
;   the whole 160x144 screen, 360 tiles at $8180-$97FF in each VRAM bank.
;   That is more than one tile addressing mode reaches, so a LYC interrupt
;   switches LCDC bit 4 at line 72: the top half takes its tiles in $8000
;   mode, the bottom half in $8800 mode. HBlank DMA copies a picture in three
;   parts, the attribute lists live in WRAM bank 2 and the time bar is made of
;   sprites (src/osd_sprite.inc).
; Runs in double-speed mode. On an original Game Boy it shows a message.

INCLUDE "config.inc"
INCLUDE "src/font.inc"
INCLUDE "src/osd.inc"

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
DEF rLYC   EQU $FF45
DEF rOCPS  EQU $FF6A
DEF rOCPD  EQU $FF6B
DEF rBCPS  EQU $FF68
DEF rBCPD  EQU $FF69
DEF rSVBK  EQU $FF70
DEF rIE    EQU $FFFF

DEF IE_VBLANK EQU %001
DEF IE_STAT   EQU %010
DEF IE_TIMER  EQU %100
DEF wRing  EQU $C000           ; 256-byte sound ring
DEF wPal   EQU $C100           ; 2 x 64 bytes of palettes
IF DEF(FULL)
DEF LCDC_ON  EQU %10010011     ; LCD on, $8000 tiles (top half), BG map $9800, sprites, BG on
DEF IE_START EQU IE_VBLANK | IE_STAT
DEF TOP_ROW   EQU 0
DEF NT        EQU 360          ; tiles per picture
DEF PARTS     EQU 3            ; HBlank DMA runs: 128, 128 and 104 x 16 bytes
DEF RUN       EQU 128         ; blocks per HBlank DMA run (128 at most)
DEF TILE_VRAM EQU $8180
DEF wOsdTiles EQU $C180        ; 6 sprite tiles of the time bar
DEF wOam   EQU $C1E0           ; and their OAM entries
DEF wGlyphs EQU $C200
DEF wRows  EQU $C210
DEF wOsd   EQU $C220           ; (letterbox time bar, unused here)
DEF BLACK_TILE EQU 0
DEF wTiles EQU $C280           ; 5760 bytes (WRAM bank 1 from $D000)
DEF wAttr0 EQU $D000           ; in WRAM bank 2
DEF wAttr1 EQU $D000 + 3 * ATTR_PER_VBLANK * PERIOD
    ASSERT wTiles + NT * 16 <= $DE00
    ASSERT wAttr1 + 3 * ATTR_PER_VBLANK * PERIOD <= $DE00
ELSE
DEF LCDC_ON  EQU %10010001     ; LCD on, tiles at $8000, BG map $9800, BG on
DEF IE_START EQU IE_VBLANK
DEF TOP_ROW   EQU 3            ; picture rows 3..14 of the 18 visible
DEF NT        EQU 240
DEF PARTS     EQU 2            ; 2 x 120 x 16 bytes
DEF RUN       EQU 120
DEF TILE_VRAM EQU $8000
DEF BLACK_TILE EQU 240
DEF wAttr0 EQU $C200           ; 2 attribute lists, up to 3 x 64 x PERIOD bytes each
DEF wAttr1 EQU $C200 + 3 * ATTR_PER_VBLANK * PERIOD
DEF wOsd   EQU $C800           ; 15 tile numbers of the time bar
DEF wTiles EQU $D000           ; 3840 bytes, copied to VRAM by HBlank DMA
    ASSERT wAttr1 + 3 * ATTR_PER_VBLANK * PERIOD <= wOsd
ENDC
    ASSERT NT <= PARTS * RUN && NT > (PARTS - 1) * RUN && RUN <= 128

; Index (written by the encoder or the web converter)
DEF VideoBank   EQU $3800      ; first ROM bank of the video
DEF NumKeys     EQU $3802      ; restart points
DEF TotalMin    EQU $3803      ; length, BCD
DEF TotalSec    EQU $3804
DEF KeyInterval EQU $3805      ; pictures between restart points
DEF KeyTable    EQU $3810      ; 16 bytes each: video bank, address, sound bank,
                               ; address, hidden VRAM bank, min, sec, fraction
DEF OSD_ROW   EQU 16
DEF OSD_COL   EQU 2
DEF OSD_BASE  EQU 241          ; first time-bar tile, in both VRAM banks
DEF PAD_A EQU 0
DEF PAD_B EQU 1
DEF PAD_SELECT EQU 2
DEF PAD_START EQU 3
DEF PAD_RIGHT EQU 4
DEF PAD_LEFT EQU 5
DEF PAD_UP EQU 6
DEF PAD_DOWN EQU 7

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
hReadyN:    db      ; its number of attribute changes (16 bits)
hReadyNHi:  db
hXfer:      db      ; 1 = the hidden VRAM bank got a new picture this period
hShowSlot:  db      ; palettes to load when it is shown
hPart2:     db      ; DMA runs still to start
hBack:      db      ; hidden VRAM bank
hPhase:     db      ; refresh within the period
hStarted:   db      ; sound timer running
hFrames:    db      ; refresh counter
hCount:     db
hAttrLo:    db      ; attribute changes still to write
hAttrHi:    db
hAttrN:     db
hAttrNHi:   db
hPaused:    db
hPad:       db      ; buttons held (1 = pressed)
hRepeat:    db      ; refreshes until a held Left/Right skips again
hPadFrame:  db
hKey:       db      ; restart point the picture on screen comes after
hSegLo:     db      ; pictures shown since it
hSegHi:     db
hMin:       db      ; time of the picture on screen, BCD
hSec:       db
hFracLo:    db      ; and 1/65536 s
hFracHi:    db
hOsd:       db      ; 1 = time bar always on (Select)
hOsdTimer:  db      ; refreshes it stays on after a skip
hOsdDirty:  db
hOsdShown:  db      ; what wOsd shows: $80 visible, $40 paused, or 0
hOsdSec:    db
hTmp:       db
hEnd:

SECTION "VBlank vector", ROM0[$40]
    jp VBlankISR

IF DEF(FULL)
SECTION "STAT vector", ROM0[$48]
    jp StatISR
ENDC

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

IF DEF(FULL)
; Line 71: from line 72 on, tiles come from $8800 addressing. Waits for
; HBlank so the change can't land in the middle of a line.
StatISR:
    push af
.wait
    ldh a, [rSTAT]
    and 3
    jr nz, .wait
    ldh a, [rLCDC]
    and ~%10000
    ldh [rLCDC], a
    pop af
    reti
ENDC

VBlankISR:
    push af
    push bc
    push de
    push hl
    IF DEF(FULL)
    ldh a, [rLCDC]              ; top half: $8000 tiles
    or %10000
    ldh [rLCDC], a
    ENDC
    ldh a, [hFrames]
    inc a
    ldh [hFrames], a
    ldh a, [hOsdTimer]
    or a
    jr z, .osdTimer
    dec a
    ldh [hOsdTimer], a
.osdTimer
    ldh a, [hPaused]            ; paused: nothing moves
    or a
    jp nz, .afterPhase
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
    jr z, .startSound
    ldh a, [hFracLo]            ; one more picture: advance the clock
    add LOW(PIC_FRAC)
    ldh [hFracLo], a
    ldh a, [hFracHi]
    adc HIGH(PIC_FRAC)
    ldh [hFracHi], a
    jr nc, .seg
    ldh a, [hSec]
    add 1                       ; (inc would leave the carry set for daa)
    daa
    cp $60
    jr c, .secOk
    ldh a, [hMin]
    add 1
    daa
    ldh [hMin], a
    xor a
.secOk
    ldh [hSec], a
.seg
    ldh a, [hSegLo]             ; ... and the place among the restart points
    add 1
    ldh [hSegLo], a
    ld b, a
    ldh a, [hSegHi]
    adc 0
    ldh [hSegHi], a
    ld c, a
    ld a, [KeyInterval]
    cp b
    jr nz, .noSwap
    ld a, [KeyInterval + 1]
    cp c
    jr nz, .noSwap
    xor a
    ldh [hSegLo], a
    ldh [hSegHi], a
    ldh a, [hKey]
    inc a
    ldh [hKey], a
    jr .noSwap
.startSound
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
    ld a, PARTS - 1
    ldh [hPart2], a
    ldh a, [hBack]
    ldh [rVBK], a
    ld a, HIGH(wTiles)
    ldh [rHDMA1], a
    ld a, LOW(wTiles)
    ldh [rHDMA2], a
    ld a, HIGH(TILE_VRAM)
    ldh [rHDMA3], a
    ld a, LOW(TILE_VRAM)
    ldh [rHDMA4], a
    ld a, $80 | (RUN - 1)       ; HBlank DMA, RUN x 16 bytes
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
    ldh a, [hReadyNHi]
    ldh [hAttrNHi], a
    jr .phaseDone

.phase1                         ; the next DMA run, one per refresh
    cp PARTS
    jr nc, .phaseDone
    ld b, a
    ldh a, [hPart2]
    or a
    jr z, .phaseDone
    dec a
    ldh [hPart2], a
    ld a, b
    dec a
    ld hl, wTiles + RUN * 16
    ld de, TILE_VRAM + RUN * 16
    ld c, $80 | (RUN - 1)
    jr z, .run
    ld hl, wTiles + RUN * 32
    ld de, TILE_VRAM + RUN * 32
    ld c, $80 | (NT - 2 * RUN - 1)
.run
    ld a, h
    ldh [rHDMA1], a
    ld a, l
    ldh [rHDMA2], a
    ld a, d
    ldh [rHDMA3], a
    ld a, e
    ldh [rHDMA4], a
    ld a, c
    ldh [rHDMA5], a

.phaseDone
    ldh a, [hPhase]
    inc a
    cp PERIOD
    jr c, .ph
    xor a
.ph
    ldh [hPhase], a
.afterPhase
    ei                          ; the sound timer may interrupt the rest

    ; attribute changes for the hidden map (VRAM bank 1)
    ldh a, [hAttrNHi]
    ld b, a
    ldh a, [hAttrN]
    ld c, a
    or b
    jr z, .attrDone
    ld a, b
    or a
    jr nz, .many
    ld a, c
    cp ATTR_PER_VBLANK + 1
    jr c, .few
.many
    ld c, ATTR_PER_VBLANK
.few
    ldh a, [hAttrN]
    sub c
    ldh [hAttrN], a
    ldh a, [hAttrNHi]
    sbc 0
    ldh [hAttrNHi], a
    ldh a, [hAttrLo]
    ld l, a
    ldh a, [hAttrHi]
    ld h, a
    IF DEF(FULL)
    ldh a, [rSVBK]
    ld b, a
    ld a, 2
    ldh [rSVBK], a
    ENDC
    ld a, 1
    ldh [rVBK], a
.attr
    di                          ; (no sound interrupt between the check and the write)
    ldh a, [rSTAT]              ; VBlank over (mode 2 or 3: VRAM soon locked):
    bit 1, a                    ; the rest waits for the next one
    jr nz, .attrLate
    ld a, [hl+]
    ld e, a
    ld a, [hl+]
    ld d, a
    ld a, [hl+]
    ld [de], a
    ei
    dec c
    jr nz, .attr
.attrLate
    ei
    ldh a, [hAttrN]             ; give back the ones not written
    add c
    ldh [hAttrN], a
    ldh a, [hAttrNHi]
    adc 0
    ldh [hAttrNHi], a
    IF DEF(FULL)
    ld a, b
    ldh [rSVBK], a
    ENDC
    ldh a, [hBack]              ; HBlank DMA writes to the hidden bank
    ldh [rVBK], a
    ld a, l
    ldh [hAttrLo], a
    ld a, h
    ldh [hAttrHi], a
    IF DEF(FULL)
    jr .osdDone                 ; the time bar waits for a VBlank without attributes
    ENDC
.attrDone
    ldh a, [hOsdDirty]
    or a
    jr z, .osdDone
    IF DEF(FULL)
    xor a
    ldh [hOsdDirty], a
    ldh [rVBK], a
    ld hl, wOsdTiles            ; sprite tiles, then their OAM entries
    ld de, $8000
    ld c, 16 * OSD_SPRITES
.osd
    ld a, [hl+]
    ld [de], a
    inc e
    dec c
    jr nz, .osd
    ld de, $FE00
    ld c, 4 * OSD_SPRITES
.oam
    ld a, [hl+]
    ld [de], a
    inc e
    dec c
    jr nz, .oam
    ELSE
    xor a                       ; time bar, in both maps
    ldh [hOsdDirty], a
    ldh [rVBK], a
    ld hl, wOsd
    ld de, $9800 + OSD_ROW * 32 + OSD_COL
    ld c, 15
.osd
    ld a, [hl+]
    ld [de], a
    set 2, d                    ; $98xx -> $9Cxx
    ld [de], a
    res 2, d
    inc e
    dec c
    jr nz, .osd
    ENDC
    ldh a, [hBack]
    ldh [rVBK], a
.osdDone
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
    IF DEF(FULL)
    ld hl, $FE00                ; no sprites until the time bar
    ld c, 160
    xor a
.oam
    ld [hl+], a
    dec c
    jr nz, .oam
    ld a, $80                   ; sprite palette 0: colour 1 black, colour 3 white
    ldh [rOCPS], a
    ld hl, ObjPal
    ld c, 8
.obp
    ld a, [hl+]
    ldh [rOCPD], a
    dec c
    jr nz, .obp
    ld a, 71
    ldh [rLYC], a
    ld a, %01000000             ; STAT interrupt on LY = LYC
    ldh [rSTAT], a
    ELSE
    call LoadOsdFont            ; bank 0
    ld a, 1
    ldh [rVBK], a
    call LoadOsdFont            ; bank 1
    xor a
    ldh [rVBK], a
    ENDC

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
    ld bc, NT * 16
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
    dec a
    ldh [hPad], a               ; buttons already held don't count
    ld a, 1
    ldh [hBack], a
    ld a, LOW(AUDIO_BANK)
    ldh [hAudBankLo], a
    ld a, HIGH(AUDIO_BANK)
    ldh [hAudBankHi], a
    ld a, $40
    ldh [hAudPtrHi], a
    ldh [hVidPtrHi], a
    ld a, [VideoBank + 1]
    ldh [hVidBankHi], a
    ld [$3000], a
    ld a, [VideoBank]
    ldh [hVidBankLo], a
    ld [$2000], a
    call Refill

    ld a, LCDC_ON
    ldh [rLCDC], a
    xor a
    ldh [rIF], a
    ld a, IE_START
    ldh [rIE], a
    ei

MainLoop:
    call Refill
    call Controls
    ldh a, [hReady]             ; wait until the last picture was taken
    or a
    jr nz, MainLoop
    ldh a, [hPart2]             ; ... and has been copied out of the buffer
    or a
    jr nz, MainLoop
    ldh a, [rHDMA5]
    bit 7, a                    ; set: no transfer running (done or stopped)
    jr z, MainLoop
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
    ld a, [hl+]                 ; attribute changes: N (16 bits) x 3 bytes
    ldh [hReadyN], a
    ld c, a
    ld a, [hl+]
    ldh [hReadyNHi], a
    ld b, a
    ldh a, [hSlot]
    or a
    ld de, wAttr0
    jr z, .attrSlot
    ld de, wAttr1
.attrSlot
    IF DEF(FULL)
    ld a, 2                     ; (no DMA runs while the main loop decodes)
    ldh [rSVBK], a
    ENDC
    ld a, b
    or c
    jr z, .attrsDone
.attrCopy
    REPT 3
    ld a, [hl+]
    ld [de], a
    inc de
    ENDR
    dec bc
    ld a, b
    or c
    jr nz, .attrCopy
.attrsDone
    IF DEF(FULL)
    ld a, 1
    ldh [rSVBK], a
    ENDC

.tiles
    ld de, wTiles
    ld a, NT / 8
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
    call Controls
    ldh a, [hReady]
    or a
    jr nz, .end
    xor a
    ldh [hFrames], a
.hold
    call Refill
    call Controls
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

IF DEF(FULL)
DrawMap:                        ; hl = map, all 18 rows from the picture
    ld de, FullMap
    ld b, 18
.row
    ld c, 20
.col
    ld a, [de]
    inc de
    ld [hl+], a
    dec c
    jr nz, .col
    ld a, l
    add 12
    ld l, a
    jr nc, .nc
    inc h
.nc
    dec b
    jr nz, .row
    ret

FullMap:                        ; tile at TILE_VRAM + 16 * I
FOR I, NT
    IF I < 180
        db LOW((TILE_VRAM + 16 * I - $8000) / 16)              ; $8000 addressing
    ELSE
        db LOW((TILE_VRAM + 16 * I - $8800) / 16 + 128)        ; $8800 addressing
    ENDC
ENDR
ObjPal:
    dw $7FFF, $0000, $7FFF, $7FFF

    INCLUDE "src/osd_sprite.inc"
ELSE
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

ENDC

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
    ld a, %10010001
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

; ---- buttons and the time bar (main loop, once per refresh) ----
Controls:
    ldh a, [hFrames]
    ld b, a
    ldh a, [hPadFrame]
    cp b
    ret z
    ld a, b
    ldh [hPadFrame], a
    call ReadPad                ; b = pressed now
    bit PAD_B, b
    jp nz, Restart
    ld a, b
    and 1 << PAD_START | 1 << PAD_A
    call nz, TogglePause
    bit PAD_SELECT, b
    jr z, .noSelect
    ldh a, [hOsd]
    xor 1
    ldh [hOsd], a
.noSelect
    ldh a, [hKey]
    ld c, a
    bit PAD_RIGHT, b
    jr nz, .next
    bit PAD_UP, b
    jr nz, .up
    bit PAD_DOWN, b
    jr nz, .down
    bit PAD_LEFT, b
    jr z, UpdateOsd
    ldh a, [hSegHi]             ; more than 2 s in: back to this point's start
    or a
    jr nz, .seek
    ldh a, [hSegLo]
    cp 30
    jr nc, .seek
    dec c                       ; else the one before
    jr .seek
.next
    inc c
    jr .seek
.up
    ld a, c
    add 6
    ld c, a
    jr .seek
.down
    ld a, c
    sub 6
    ld c, a
    jr nc, .seek
    ld c, 0
.seek
    bit 7, c                    ; below 0
    jr z, .notNeg
    ld c, 0
.notNeg
    ld a, [NumKeys]
    dec a
    cp c
    jr nc, .inRange
    ld c, a                     ; past the last one
.inRange
    ld a, c
    call Seek
    ld sp, $E000                ; leave whatever the main loop was doing
    jp MainLoop

; Build the time bar in wOsd when what it shows changes.
UpdateOsd:
    ldh a, [hOsd]
    ld b, a
    ldh a, [hOsdTimer]
    or b
    ld b, a
    ldh a, [hPaused]
    or b
    ld b, 0
    jr z, .hidden
    ld b, $80
    ldh a, [hPaused]
    or a
    jr z, .hidden
    ld b, $C0
.hidden
    ldh a, [hOsdShown]
    cp b
    jr nz, .draw
    bit 7, b
    ret z                       ; hidden, still hidden
    ldh a, [hOsdSec]
    ld c, a
    ldh a, [hSec]
    cp c
    ret z
.draw
    ld a, b
    ldh [hOsdShown], a
    ldh a, [hSec]
    ldh [hOsdSec], a
    IF DEF(FULL)
    bit 7, b
    jr z, .oam
    call BuildGlyphs
    xor a
.compose
    push af
    swap a                      ; tile * 16
    add LOW(wOsdTiles)
    ld l, a
    ld h, HIGH(wOsdTiles)
    pop af
    push af
    call ComposeTile
    pop af
    inc a
    cp OSD_SPRITES
    jr nz, .compose
.oam
    ldh a, [hOsdShown]
    rlca
    and 1
    ld hl, wOam
    call OsdOam
    jr .done
    ENDC
    ld hl, wOsd
    bit 7, b
    jr nz, .text
    ld a, BLACK_TILE
    ld c, 15
.blank
    ld [hl+], a
    dec c
    jr nz, .blank
    jr .done
.text
    ld a, OSD_BASE + OSD_PLAY
    bit 6, b
    jr z, .play
    ld a, OSD_BASE + OSD_PAUSE
.play
    ld [hl+], a
    ld a, BLACK_TILE
    ld [hl+], a
    ldh a, [hMin]
    ld d, a
    ldh a, [hSec]
    ld e, a
    call PutTime
    ld a, BLACK_TILE
    ld [hl+], a
    ld a, OSD_BASE + OSD_SLASH
    ld [hl+], a
    ld a, BLACK_TILE
    ld [hl+], a
    ld a, [TotalMin]
    ld d, a
    ld a, [TotalSec]
    ld e, a
    call PutTime
.done
    ld a, 1
    ldh [hOsdDirty], a
    ret

PutTime:                        ; d = minutes, e = seconds (BCD) -> "MM:SS" at hl
    ld a, d
    call .pair
    ld a, OSD_BASE + OSD_COLON
    ld [hl+], a
    ld a, e
.pair
    ld c, a
    swap a
    and $0F
    add OSD_BASE
    ld [hl+], a
    ld a, c
    and $0F
    add OSD_BASE
    ld [hl+], a
    ret

; b = buttons pressed since the last call (a held Left/Right repeats)
ReadPad:
    ld a, $20                   ; d-pad
    ldh [rP1], a
    ldh a, [rP1]
    ldh a, [rP1]
    cpl
    and $0F
    swap a
    ld c, a
    ld a, $10                   ; buttons
    ldh [rP1], a
    ldh a, [rP1]
    ldh a, [rP1]
    ldh a, [rP1]
    ldh a, [rP1]
    cpl
    and $0F
    or c
    ld c, a
    ld a, $30
    ldh [rP1], a
    ldh a, [hPad]
    cpl
    and c
    ld b, a
    ld a, c
    ldh [hPad], a
    and 1 << PAD_LEFT | 1 << PAD_RIGHT
    ret z
    ld a, b
    and 1 << PAD_LEFT | 1 << PAD_RIGHT
    jr z, .held
    ld a, 30                    ; first press: wait half a second before repeating
    ldh [hRepeat], a
    ret
.held
    ldh a, [hRepeat]
    dec a
    ldh [hRepeat], a
    ret nz
    ld a, 10
    ldh [hRepeat], a
    ld a, c
    and 1 << PAD_LEFT | 1 << PAD_RIGHT
    or b
    ld b, a
    ret

TogglePause:
    ldh a, [hPaused]
    xor 1
    ldh [hPaused], a
    jr z, .resume
    xor a
    ldh [rTAC], a
    ld a, NR50_CENTER
    ldh [rNR50], a
    ret
.resume
    ldh a, [hStarted]
    or a
    ret z
    ld a, %101
    ldh [rTAC], a
    ret

; Jump to restart point a: the next picture decoded is a whole one.
Seek:
    di
    ld e, a
    ldh [hKey], a
    xor a
    ldh [rTAC], a
    ld a, NR50_CENTER
    ldh [rNR50], a
    ldh a, [rHDMA5]             ; stop a copy in progress
    bit 7, a
    jr nz, .idle
    xor a
    ldh [rHDMA5], a
.idle
    ld l, e
    ld h, 0
    add hl, hl
    add hl, hl
    add hl, hl
    add hl, hl
    ld bc, KeyTable
    add hl, bc
    ld a, [hl+]
    ldh [hVidBankLo], a
    ld a, [hl+]
    ldh [hVidBankHi], a
    ld a, [hl+]
    ldh [hVidPtrLo], a
    ld a, [hl+]
    ldh [hVidPtrHi], a
    ld a, [hl+]
    ldh [hAudBankLo], a
    ld a, [hl+]
    ldh [hAudBankHi], a
    ld a, [hl+]
    ldh [hAudPtrLo], a
    ld a, [hl+]
    ldh [hAudPtrHi], a
    ld a, [hl+]                 ; VRAM bank this picture goes to
    ldh [hBack], a
    ldh [rVBK], a
    ld b, a
    ldh a, [rLCDC]              ; meanwhile show the other one
    and ~%1000
    bit 0, b
    jr nz, .shown
    or %1000
.shown
    ldh [rLCDC], a
    ld a, [hl+]
    ldh [hMin], a
    ld a, [hl+]
    ldh [hSec], a
    ld a, [hl+]
    ldh [hFracLo], a
    ld a, [hl+]
    ldh [hFracHi], a
    ldh a, [hVidBankHi]
    ld [$3000], a
    ldh a, [hVidBankLo]
    ld [$2000], a
    xor a
    ldh [hReady], a
    ldh [hXfer], a
    ldh [hPart2], a
    ldh [hPhase], a
    ldh [hStarted], a
    ldh [hAttrN], a
    ldh [hAttrNHi], a
    ldh [hRd], a
    ldh [hWr], a
    ldh [hNib], a
    ldh [hSegLo], a
    ldh [hSegHi], a
    ldh [hSlot], a
    ldh [hPaused], a
    ld a, 90                    ; show the time for 1.5 s
    ldh [hOsdTimer], a
    ei
    ret

LoadOsdFont:                    ; into the current VRAM bank
    ld hl, $8000 + OSD_BASE * 16
    ld de, OsdFont
    ld c, OSD_TILES * 16
.copy
    ld a, [de]
    inc de
    ld [hl+], a
    dec c
    jr nz, .copy
    ret

OsdFont:
    OSD_FONT

SECTION "Index", ROM0[$3800]
    INCBIN "index.bin"
