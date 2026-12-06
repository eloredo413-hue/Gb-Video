; Video player for the original Game Boy (also runs on Color and Advance).
;
; No interrupts: one loop follows the screen scanline by scanline.
; * Every scanline it writes one sound sample to NR50 (channel 3 outputs a
;   constant level, so the master volume is the waveform): 9198 Hz.
; * In the HBlank of each visible scanline it copies 8 bytes into VRAM:
;   half a tile per line, up to 72 tiles per screen refresh.
; * The picture is 160x72 (180 tiles), so two copies fit in VRAM. Buffer A:
;   tiles 1..180 at $8010 ($8000 addressing, BG map $9800). Buffer B: from
;   $8C30 ($8800 addressing, BG map $9C00); the time-bar font sits between. New tiles go to the hidden one;
;   flipping LCDC bits 3 and 4 in VBlank shows it.
; * Buttons, read in VBlank: Start or A pauses, B starts over, Left/Right
;   skip about 5 s, Up/Down 30 s, Select shows the time bar. Skipping jumps
;   to a restart point (two whole pictures in a row), listed at $3800.
; * FULL (the encoder's stretch and zoom modes): the picture is the whole
;   160x144 screen, 360 tiles at $8180-$97FF. There is room for only one
;   copy, so tiles change on screen as they arrive (a big change draws in
;   from top to bottom over a few refreshes). 360 tiles are more than one
;   addressing mode reaches: in the HBlank of line 71 the loop switches LCDC
;   bit 4, so the bottom half takes its tiles in $8800 mode. The time bar is
;   made of sprites (src/osd_sprite.inc).
; Data: one record per refresh, see tools/encode_dmg.py.

INCLUDE "config.inc"
INCLUDE "src/osd.inc"

DEF rSTAT  EQU $FF41
DEF rLCDC  EQU $FF40
DEF rSCY   EQU $FF42
DEF rSCX   EQU $FF43
DEF rLY    EQU $FF44
DEF rBGP   EQU $FF47
DEF rOBP0  EQU $FF48
DEF rP1    EQU $FF00
DEF rIF    EQU $FF0F
DEF rIE    EQU $FFFF
DEF rNR12  EQU $FF12
DEF rNR22  EQU $FF17
DEF rNR42  EQU $FF21
DEF rNR30  EQU $FF1A
DEF rNR32  EQU $FF1C
DEF rNR33  EQU $FF1D
DEF rNR34  EQU $FF1E
DEF rNR50  EQU $FF24
DEF rNR51  EQU $FF25
DEF rNR52  EQU $FF26
DEF rWAVE  EQU $FF30

IF DEF(FULL)
DEF LCDC_TOP EQU %10010011     ; on, BG map $9800, tiles at $8000, sprites, BG on
DEF LCDC_BOT EQU %10000011     ; the same with tiles in $8800 mode (lines 72..143)
DEF LCDC_A EQU LCDC_TOP
DEF TILE_VRAM EQU $8180
DEF wGlyphs EQU $C100
DEF wRows EQU $C110
DEF SCROLL_Y EQU 0
ELSE
DEF LCDC_A EQU %10010001       ; on, BG map $9800, tiles at $8000, BG on
DEF SCROLL_Y EQU -4
ENDC
DEF TOP_ROW EQU 4              ; picture in map rows 4..12; SCY = -4 centres it
DEF BUF_B   EQU $8C30          ; buffer B's first tile
DEF BLACK_A EQU 0              ; all-zero tiles (colour 0 = black)
DEF BLACK_B EQU 119            ; $9770, just after buffer B
DEF OSD_BASE EQU 181           ; time-bar tiles at $8B50: the same numbers in both maps
DEF OSD_ROW EQU 15
DEF OSD_COL EQU 2
DEF REFRESH_FRAC EQU 1097      ; 1/65536 s per refresh

; Index (written by the encoder or the web converter)
DEF VideoBank   EQU $3800
DEF NumKeys     EQU $3802
DEF TotalMin    EQU $3803
DEF TotalSec    EQU $3804
DEF KeyInterval EQU $3805      ; screen refreshes between restart points
DEF KeyTable    EQU $3810      ; 16 bytes each: bank, address, LCDC, -, min, sec, fraction
DEF wOsd EQU $C000

DEF PAD_A EQU 0
DEF PAD_B EQU 1
DEF PAD_SELECT EQU 2
DEF PAD_START EQU 3
DEF PAD_RIGHT EQU 4
DEF PAD_LEFT EQU 5
DEF PAD_UP EQU 6
DEF PAD_DOWN EQU 7

SECTION "HRAM vars", HRAM
hK:      db                    ; tiles left in this record
hPairs:  db
hBankLo: db
hBankHi: db
hPaused: db
hPad:    db
hRepeat: db
hKey:    db
hSegLo:  db
hSegHi:  db
hMin:    db
hSec:    db
hFracLo: db
hFracHi: db
hOsd:    db
hOsdTimer: db
hOsdShown: db
hOsdSec: db
hPressed: db
hNoSwap: db
hLcdc2:  db                    ; LCDC for the second line of each pair (FULL)
hOsdStep: db                   ; half tile being redrawn (FULL), OSD_IDLE = idle
hTmp:    db                    ; 1 = after a skip: the first record's swap would show garbage
hEnd:

SECTION "Header", ROM0[$100]
    nop
    jp Start
    ds $150 - @, 0

; Wait for the start of HBlank (mode 3 -> mode 0).
MACRO WAIT_HBLANK
.m3\@
    ldh a, [rSTAT]
    and 3
    cp 3
    jr nz, .m3\@
.m0\@
    ldh a, [rSTAT]
    and 3
    jr nz, .m0\@
ENDM

MACRO SAMPLE                   ; bc = sound data
    ld a, [bc]
    inc bc
    ldh [rNR50], a
ENDM

MACRO COPY8                    ; hl = source, de = VRAM (inside one tile)
    REPT 8
    ld a, [hl+]
    ld [de], a
    inc e
    ENDR
ENDM

MACRO WAIT_GE                  ; until scanline \1 or later (a late start just samples at once);
.w\@                            ; \2 = cycles to wait more when on time
    ldh a, [rLY]
    cp 144
    jr c, .late\@                ; already past line 153
    cp \1
    jr c, .w\@
    IF _NARG > 1
    jr nz, .late\@
    DELAY \2
    ENDC
.late\@
ENDM

MACRO WAIT_LY                  ; \1 = scanline
.w\@
    ldh a, [rLY]
    cp \1
    jr nz, .w\@
ENDM

MACRO DELAY                    ; about \1 cycles, so VBlank samples line up with HBlank ones
    REPT (\1) / 4
    nop
    nop
    nop
    nop
    ENDR
ENDM

SECTION "Code", ROM0[$150]
Start:
    di
    ld sp, $E000
    xor a
    ldh [rIE], a
    ld hl, hK                   ; all variables 0
.vars
    ld [hl+], a
    ld a, l
    cp LOW(hEnd)
    ld a, 0
    jr nz, .vars
    dec a
    ldh [hPad], a               ; buttons already held don't count
.waitVBlank
    ldh a, [rLY]
    cp 144
    jr c, .waitVBlank
    xor a
    ldh [rLCDC], a
    ldh [rSCX], a
    ld a, SCROLL_Y
    ldh [rSCY], a
    ld a, %00011011            ; colour 0 black ... colour 3 white
    ldh [rBGP], a

    ; sound: channel 3 holds a constant level, routed to both sides
    xor a
    ldh [rNR52], a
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
    bit 6, c
    jr z, .wave
    ld a, $44
    ldh [rNR51], a
    ld a, $20
    ldh [rNR32], a
    xor a
    ldh [rNR33], a
    ld a, $80
    ldh [rNR30], a
    ld a, $87
    ldh [rNR34], a

    ; VRAM: all black, then the two maps
    ld hl, $8000
.clear
    xor a
    ld [hl+], a
    bit 5, h                    ; until $A000
    jr z, .clear
    IF DEF(FULL)
    ld hl, $9800                ; one map, 18 rows of picture
    ld de, FullMap
    ld b, 18
.mrow
    ld c, 20
.mcol
    ld a, [de]
    inc de
    ld [hl+], a
    dec c
    jr nz, .mcol
    ld a, l
    add 12
    ld l, a
    jr nc, .mnc
    inc h
.mnc
    dec b
    jr nz, .mrow
    ld hl, $FE00                ; no sprites until the time bar
    ld c, 160
    xor a
.oam
    ld [hl+], a
    dec c
    jr nz, .oam
    ld a, %00001100             ; sprites: colour 1 black, colours 2 and 3 white
    ldh [rOBP0], a
    ld a, OSD_IDLE
    ldh [hOsdStep], a
    ld a, LCDC_TOP
    ldh [hLcdc2], a
    ELSE
    ld hl, $9800
    ld de, MapA
    call DrawMap
    ld hl, $9C00
    ld de, MapB
    call DrawMap
    ld hl, $8000 + OSD_BASE * 16
    ld de, OsdFont
    ld c, OSD_TILES * 16
.font
    ld a, [de]
    inc de
    ld [hl+], a
    dec c
    jr nz, .font
    ENDC

    ld a, [VideoBank + 1]
    ldh [hBankHi], a
    ld [$3000], a
    ld a, [VideoBank]
    ldh [hBankLo], a
    ld [$2000], a
    ld hl, $4000

    ld a, LCDC_A
    ldh [rLCDC], a
    WAIT_LY 144

; ---- one screen refresh per loop, starting at scanline 144 ----
Refresh:
    IF DEF(FULL)
    ld a, LCDC_TOP              ; top half: $8000 tiles
    ldh [rLCDC], a
    ldh [hLcdc2], a
    ENDC
    ldh a, [hPaused]
    or a
    jr z, Record
    xor a                       ; paused: no tiles, silence, the record waits
    ldh [hK], a
    ld bc, Silence
    jr Record.vblank
Record:
    ld a, [hl+]                 ; flags
    ld b, a
    bit 0, a
    jr z, .noSwap
    ldh a, [hNoSwap]
    or a
    jr nz, .noSwap
    ldh a, [rLCDC]
    xor %11000                  ; map $9800 + $8000 tiles <-> map $9C00 + $8800 tiles
    ldh [rLCDC], a
.noSwap
    xor a
    ldh [hNoSwap], a
    ld a, b
    bit 1, a
    jp nz, NextBank
    bit 2, a
    jp nz, Start
    ld a, [hl+]
    ldh [hK], a
    ld b, h                     ; sound for this refresh
    ld c, l
    ld de, 154
    add hl, de
    or a
    jr z, .noTile
    ld a, [hl+]                 ; first tile's address
    ld e, a
    ld a, [hl+]
    ld d, a
.noTile
.vblank
    SAMPLE                      ; scanline 144
    ; the buttons are handled in the gaps between samples, a step per line
    ; (a step that runs long only delays the next sample a little)
    FOR LINE, 145, 153
    IF LINE > 149
    WAIT_GE LINE, 52
    ELSE
    WAIT_GE LINE
    ENDC
    SAMPLE
    IF LINE <= 149
    push bc
    push de
    push hl
    IF LINE == 145
    call ReadPad
    ld a, b
    ldh [hPressed], a
    ELIF LINE == 146
    call CtlButtons             ; (B, Up/Down/Left/Right don't come back)
    ELIF LINE == 147
    call CtlClock
    ELIF LINE == 148
    call UpdateOsd              ; may run into 149: only when the time bar changes
    ELIF LINE == 149
    IF DEF(FULL)
    call OsdStep                ; a sprite tile: runs to about line 152
    ENDC
    ENDC
    pop hl
    pop de
    pop bc
    ENDC
    ENDR
    WAIT_LY 0                   ; LY reads 0 during scanline 153
    DELAY 52
    SAMPLE

    ld a, 72
    ldh [hPairs], a
.pair
    ldh a, [hK]
    or a
    jr z, .soundOnly
    WAIT_HBLANK
    SAMPLE
    COPY8
    ; the first line of a pair has time to spare: the bookkeeping goes here
    IF DEF(FULL)
    ldh a, [hPairs]             ; lines 70 and 71: switch tile modes after line 71
    cp 72 - 35
    jr nz, .same
    ld a, LCDC_BOT
    ldh [hLcdc2], a
.same
    ENDC
    ldh a, [hK]
    dec a
    ldh [hK], a
    WAIT_HBLANK
    IF DEF(FULL)
    ldh a, [hLcdc2]
    ldh [rLCDC], a
    ENDC
    SAMPLE
    COPY8
    ld a, [hl+]                 ; next tile's address (after the last: 2 spare bytes)
    ld e, a
    ld a, [hl+]
    ld d, a
    jr .pairDone
.soundOnly
    IF DEF(FULL)
    ldh a, [hPairs]
    cp 72 - 35
    jr nz, .same2
    ld a, LCDC_BOT
    ldh [hLcdc2], a
.same2
    ENDC
    WAIT_HBLANK
    SAMPLE
    WAIT_HBLANK
    IF DEF(FULL)
    ldh a, [hLcdc2]
    ldh [rLCDC], a
    ENDC
    SAMPLE
.pairDone
    ldh a, [hPairs]
    dec a
    ldh [hPairs], a
    jp nz, .pair
    WAIT_LY 144
    jp Refresh

NextBank:                       ; (still early in scanline 144)
    ldh a, [hBankLo]
    add 1
    ldh [hBankLo], a
    ld b, a
    ldh a, [hBankHi]
    adc 0
    ldh [hBankHi], a
    ld [$3000], a
    ld a, b
    ld [$2000], a
    ld hl, $4000
    jp Record

Silence:
    ds 154, NR50_CENTER

; hl = map, de = the buffer's tile numbers (180 picture tiles, then black)
DrawMap:
    ld b, 0                     ; map row
.row
    ld c, 0
.col
    ld a, b
    sub TOP_ROW
    jr c, .black
    cp 9
    jr nc, .black
    push hl                     ; tile = row * 20 + column, then the buffer's numbering
    ld l, a
    add a
    add a
    add l
    add a
    add a
    add c
    ld l, a
    ld h, 0
    add hl, de
    ld a, [hl]
    pop hl
    jr .put
.black
    push hl                     ; entry 180 of the table: the black tile
    ld hl, 180
    add hl, de
    ld a, [hl]
    pop hl
.put
    ld [hl+], a
    inc c
    ld a, c
    cp 32
    jr nz, .col
    inc b
    ld a, b
    cp 32
    jr nz, .row
    ret

; tile number for each of the 180 picture tiles, then the black tile
MapA:
FOR I, 180
    db I + 1
ENDR
    db BLACK_A
MapB:                           ; BUF_B + 16 * I in $8800 addressing
FOR I, 180
    db LOW(((BUF_B + 16 * I) - $8000) / 16)
ENDR
    db BLACK_B

; ---- buttons, clock and time bar: called between the VBlank samples ----
CtlButtons:
    ldh a, [hPressed]
    ld b, a
    bit PAD_B, b
    jp nz, Start
    ldh a, [hOsdTimer]
    or a
    jr z, .timer
    dec a
    ldh [hOsdTimer], a
.timer
    ld a, b
    and 1 << PAD_START | 1 << PAD_A
    jr z, .noPause
    ldh a, [hPaused]
    xor 1
    ldh [hPaused], a
    ld a, NR50_CENTER
    ldh [rNR50], a
.noPause
    bit PAD_SELECT, b
    jr z, .noSelect
    ldh a, [hOsd]
    xor 1
    ldh [hOsd], a
.noSelect
    ldh a, [hKey]
    ld c, a
    bit PAD_RIGHT, b
    jr nz, CtlNext
    bit PAD_UP, b
    jr nz, CtlUp
    bit PAD_DOWN, b
    jr nz, CtlDown
    bit PAD_LEFT, b
    jr nz, CtlLeft
    ret

CtlClock:                       ; playing: one refresh more on the clock
    ldh a, [hPaused]
    or a
    ret nz
    ldh a, [hFracLo]
    add LOW(REFRESH_FRAC)
    ldh [hFracLo], a
    ldh a, [hFracHi]
    adc HIGH(REFRESH_FRAC)
    ldh [hFracHi], a
    jr nc, .seg
    ldh a, [hSec]
    add 1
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
    ldh a, [hSegLo]
    add 1
    ldh [hSegLo], a
    ld d, a
    ldh a, [hSegHi]
    adc 0
    ldh [hSegHi], a
    ld e, a
    ld a, [KeyInterval]
    cp d
    ret nz
    ld a, [KeyInterval + 1]
    cp e
    ret nz
    xor a
    ldh [hSegLo], a
    ldh [hSegHi], a
    ldh a, [hKey]
    inc a
    ldh [hKey], a
    ret

CtlLeft:
    ldh a, [hSegHi]             ; more than 2 s in: back to this point's start
    or a
    jr nz, CtlSeek
    ldh a, [hSegLo]
    cp 120
    jr nc, CtlSeek
    dec c
    jr CtlSeek
CtlNext:
    inc c
    jr CtlSeek
CtlUp:
    ld a, c
    add 6
    ld c, a
    jr CtlSeek
CtlDown:
    ld a, c
    sub 6
    ld c, a
    jr nc, CtlSeek
    ld c, 0
CtlSeek:
    bit 7, c
    jr z, CtlNotNeg
    ld c, 0
CtlNotNeg:
    ld a, [NumKeys]
    dec a
    cp c
    jr nc, Seek
    ld c, a
    ; fall through
; Jump to restart point c. Doesn't return.
Seek:
    ld a, c
    ldh [hKey], a
    ld l, a
    ld h, 0
    add hl, hl
    add hl, hl
    add hl, hl
    add hl, hl
    ld de, KeyTable
    add hl, de
    ld a, [hl+]
    ldh [hBankLo], a
    ld b, a
    ld a, [hl+]
    ldh [hBankHi], a
    ld [$3000], a
    ld a, b
    ld [$2000], a
    ld a, [hl+]
    ld e, a
    ld a, [hl+]
    ld d, a
    ld a, [hl+]                 ; show the buffer that is not being drawn
    ldh [rLCDC], a
    inc hl
    inc hl
    inc hl
    inc hl
    ld a, [hl+]
    ldh [hMin], a
    ld a, [hl+]
    ldh [hSec], a
    ld a, [hl+]
    ldh [hFracLo], a
    ld a, [hl+]
    ldh [hFracHi], a
    xor a
    ldh [hSegLo], a
    ldh [hSegHi], a
    ldh [hPaused], a
    inc a
    ldh [hNoSwap], a
    ld a, 90                    ; show the time for 1.5 s
    ldh [hOsdTimer], a
    ld a, NR50_CENTER
    ldh [rNR50], a
    call UpdateOsd
    ld h, d
    ld l, e
    ld sp, $E000
    WAIT_LY 1                   ; next refresh
    WAIT_LY 144
    jp Refresh

; Write the time bar into both maps when what it shows changes.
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
    ret z
    ldh a, [hOsdSec]
    ld c, a
    ldh a, [hSec]
    cp c
    ret z
.draw
    IF DEF(FULL)
    ld a, b
    ldh [hOsdShown], a
    ldh a, [hSec]
    ldh [hOsdSec], a
    ld a, 2 * OSD_SPRITES       ; hidden: only the sprite positions change
    bit 7, b
    jr z, .step
    push de
    call BuildGlyphs
    pop de
    xor a                       ; shown: redraw the tiles, two refreshes each
.step
    ldh [hOsdStep], a
    ret
    ENDC
    push de
    ld a, b
    ldh [hOsdShown], a
    ldh a, [hSec]
    ldh [hOsdSec], a
    ld hl, wOsd
    bit 7, b
    jr nz, .text
    xor a
    ld c, 15
.blank
    ld [hl+], a
    dec c
    jr nz, .blank
    jr .write
.text
    ld a, OSD_BASE + OSD_PLAY
    bit 6, b
    jr z, .play
    ld a, OSD_BASE + OSD_PAUSE
.play
    ld [hl+], a
    xor a
    ld [hl+], a
    ldh a, [hMin]
    ld d, a
    ldh a, [hSec]
    ld e, a
    call PutTime
    xor a
    ld [hl+], a
    ld a, OSD_BASE + OSD_SLASH
    ld [hl+], a
    xor a
    ld [hl+], a
    ld a, [TotalMin]
    ld d, a
    ld a, [TotalSec]
    ld e, a
    call PutTime
.write                          ; 0 = black: tile 0 in map A, BLACK_B in map B
    ld hl, wOsd
    ld de, $9800 + OSD_ROW * 32 + OSD_COL
    ld c, 15
.put
    ld a, [hl+]
    ld [de], a
    or a
    jr nz, .notBlack
    ld a, BLACK_B
.notBlack
    set 2, d
    ld [de], a
    res 2, d
    inc e
    dec c
    jr nz, .put
    pop de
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
    ld a, $20
    ldh [rP1], a
    ldh a, [rP1]
    ldh a, [rP1]
    cpl
    and $0F
    swap a
    ld c, a
    ld a, $10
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
    ld a, 30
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

OsdFont:
    OSD_FONT

IF DEF(FULL)
; One step of a time-bar change per refresh: a sprite tile, then the OAM.
OsdStep:                        ; steps 0..11: half a tile each; 12: OAM
    ldh a, [hOsdStep]
    cp 2 * OSD_SPRITES
    jr c, .tile
    ret nz                      ; idle
    ld a, OSD_IDLE
    ldh [hOsdStep], a
    ldh a, [hOsdShown]
    rlca
    and 1
    ld hl, $FE00
    jp OsdOam
.tile
    ld b, a
    inc a
    ldh [hOsdStep], a
    srl b                       ; tile; carry = second half
    ld a, b
    jp nc, MergeRows
    swap a
    ld l, a
    ld h, $80                   ; $8000 + 16 * tile
    jp PlaneRows

FullMap:                        ; tile at TILE_VRAM + 16 * I
FOR I, 360
    IF I < 180
        db LOW((TILE_VRAM + 16 * I - $8000) / 16)
    ELSE
        db LOW((TILE_VRAM + 16 * I - $8800) / 16 + 128)
    ENDC
ENDR

    INCLUDE "src/osd_sprite.inc"
ENDC

SECTION "Index", ROM0[$3800]
    INCBIN "index.bin"
