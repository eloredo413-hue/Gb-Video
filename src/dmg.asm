; Video player for the original Game Boy (also runs on Color and Advance).
;
; No interrupts: one loop follows the screen scanline by scanline.
; * Every scanline it writes one sound sample to NR50 (channel 3 outputs a
;   constant level, so the master volume is the waveform): 9198 Hz.
; * In the HBlank of each visible scanline it copies 8 bytes into VRAM:
;   half a tile per line, up to 72 tiles per screen refresh.
; * The picture is 160x72 (180 tiles), so two copies fit in VRAM. Buffer A:
;   tiles 1..180 at $8010 ($8000 addressing, BG map $9800). Buffer B: from
;   $8B50 ($8800 addressing, BG map $9C00). New tiles go to the hidden one;
;   flipping LCDC bits 3 and 4 in VBlank shows it.
; Data: one record per refresh, see tools/encode_dmg.py.

INCLUDE "config.inc"

DEF rSTAT  EQU $FF41
DEF rLCDC  EQU $FF40
DEF rSCY   EQU $FF42
DEF rSCX   EQU $FF43
DEF rLY    EQU $FF44
DEF rBGP   EQU $FF47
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

DEF LCDC_A EQU %10010001       ; on, BG map $9800, tiles at $8000, BG on
DEF TOP_ROW EQU 4              ; picture in map rows 4..12; SCY = -4 centres it
DEF BLACK_A EQU 0              ; all-zero tiles (colour 0 = black)
DEF BLACK_B EQU 105            ; $9690

SECTION "HRAM vars", HRAM
hK:      db                    ; tiles left in this record
hPairs:  db
hBankLo: db
hBankHi: db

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
.waitVBlank
    ldh a, [rLY]
    cp 144
    jr c, .waitVBlank
    xor a
    ldh [rLCDC], a
    ldh [rSCX], a
    ld a, -4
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
    ld hl, $9800
    ld de, MapA
    call DrawMap
    ld hl, $9C00
    ld de, MapB
    call DrawMap

    ld a, 1
    ldh [hBankLo], a
    ld [$2000], a
    xor a
    ldh [hBankHi], a
    ld [$3000], a
    ld hl, $4000

    ld a, LCDC_A
    ldh [rLCDC], a
    WAIT_LY 144

; ---- one screen refresh per loop, starting at scanline 144 ----
Refresh:
    ld a, [hl+]                 ; flags
    bit 0, a
    jr z, .noSwap
    ld b, a
    ldh a, [rLCDC]
    xor %11000                  ; map $9800 + $8000 tiles <-> map $9C00 + $8800 tiles
    ldh [rLCDC], a
    ld a, b
.noSwap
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
    SAMPLE                      ; scanline 144
    FOR LINE, 145, 153
    WAIT_LY LINE
    DELAY 52
    SAMPLE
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
    WAIT_HBLANK
    SAMPLE
    COPY8
    ldh a, [hK]
    dec a
    ldh [hK], a
    jr z, .pairDone
    ld a, [hl+]
    ld e, a
    ld a, [hl+]
    ld d, a
    jr .pairDone
.soundOnly
    WAIT_HBLANK
    SAMPLE
    WAIT_HBLANK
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
    jp Refresh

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
MapB:                           ; $8B50 + 16 * I in $8800 addressing
FOR I, 180
    db LOW((($8B50 + 16 * I) - $8000) / 16)
ENDR
    db BLACK_B
