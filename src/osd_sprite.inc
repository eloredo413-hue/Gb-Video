; Time bar drawn with sprites, for the full-screen players (the picture uses
; every background tile there). "▶01:23/04:09" in a 3x5 font, two characters
; per 8x8 sprite, white (colour 3) with a black outline (colour 1).
; The including file defines wGlyphs (12 bytes, within one 256-byte page),
; wRows (10 bytes), hTmp, hMin, hSec, TotalMin, TotalSec and the OSD_*
; glyph numbers (src/osd.inc).

MACRO SMALL_GLYPH                   ; 5 rows of 3 bits
    db 0, (\1) << 5, (\2) << 5, (\3) << 5, (\4) << 5, (\5) << 5, 0, 0
ENDM

DEF OSD_SPRITES EQU 6
DEF OSD_IDLE EQU 2 * OSD_SPRITES + 1
DEF OSD_Y EQU 132 + 16            ; OAM coordinates: screen line 132,
DEF OSD_X EQU 4 + 8               ; screen column 4

; wGlyphs <- play/pause, minutes, ':', seconds, '/', total; b bit 6 = paused
BuildGlyphs:
    ld hl, wGlyphs
    ld a, OSD_PLAY
    bit 6, b
    jr z, .play
    ld a, OSD_PAUSE
.play
    ld [hl+], a
    ldh a, [hMin]
    call .pair
    ld a, OSD_COLON
    ld [hl+], a
    ldh a, [hSec]
    call .pair
    ld a, OSD_SLASH
    ld [hl+], a
    ld a, [TotalMin]
    call .pair
    ld a, OSD_COLON
    ld [hl+], a
    ld a, [TotalSec]
.pair                               ; BCD -> two glyphs
    ld c, a
    swap a
    and $0F
    ld [hl+], a
    ld a, c
    and $0F
    ld [hl+], a
    ret

; Sprite tile a (0..5) from glyphs 2a, 2a+1, written as 16 bytes at hl.
; In two halves for callers with little time: MergeRows a, then PlaneRows hl.
ComposeTile:
    push hl
    call MergeRows
    pop hl
    jp PlaneRows

; wRows <- the 10 pixel rows of sprite tile a (blank first and last)
MergeRows:
    add a
    add LOW(wGlyphs)
    ld l, a
    ld h, HIGH(wGlyphs)
    ld a, [hl+]
    ld c, a                         ; left glyph
    ld l, [hl]                      ; right glyph
    ld h, 0
    add hl, hl
    add hl, hl
    add hl, hl
    ld de, SmallFont
    add hl, de
    push hl                         ; right glyph's rows
    ld l, c
    ld h, 0
    add hl, hl
    add hl, hl
    add hl, hl
    add hl, de
    ld d, h
    ld e, l                         ; left glyph's rows
    pop hl
    xor a
    ld [wRows], a
    ld [wRows + 9], a
    ld bc, wRows + 1
    REPT 8                          ; row = left | right >> 4
    ld a, [hl+]
    swap a
    push hl
    ld h, a
    ld a, [de]
    or h
    pop hl
    inc de
    ld [bc], a
    inc bc
    ENDR
    ret

; 16 tile bytes at hl from wRows
PlaneRows:
    ld de, wRows
    ld a, 8
    ldh [hTmp], a
.row                                ; low plane: the glyph grown by a pixel; high plane: the glyph
    ld a, [de]
    inc de
    ld b, a
    ld a, [de]
    ld c, a
    inc de
    or b
    ld b, a
    ld a, [de]
    dec de
    or b
    ld b, a
    add a
    or b
    srl b
    or b
    ld [hl+], a
    ld a, c
    ld [hl+], a
    ldh a, [hTmp]
    dec a
    ldh [hTmp], a
    jr nz, .row
    ret

; 4 OAM entries per sprite at hl: shown (a = 1) or moved off screen (a = 0)
OsdOam:
    ld c, a
    ld b, 0
.spr
    xor a
    bit 0, c
    jr z, .y
    ld a, OSD_Y
.y
    ld [hl+], a
    ld a, b
    add a
    add a
    add a
    add OSD_X
    ld [hl+], a
    ld a, b
    ld [hl+], a                     ; tile b
    xor a
    ld [hl+], a                     ; palette 0, VRAM bank 0, above the picture
    inc b
    ld a, b
    cp OSD_SPRITES
    jr nz, .spr
    ret

SmallFont:                          ; 3x5, in bits 7..5 of rows 1..5
FOR G, 14
    IF G == 0
        DEF PAT EQUS "7,5,5,5,7"
    ELIF G == 1
        DEF PAT EQUS "2,6,2,2,7"
    ELIF G == 2
        DEF PAT EQUS "7,1,7,4,7"
    ELIF G == 3
        DEF PAT EQUS "7,1,3,1,7"
    ELIF G == 4
        DEF PAT EQUS "5,5,7,1,1"
    ELIF G == 5
        DEF PAT EQUS "7,4,7,1,7"
    ELIF G == 6
        DEF PAT EQUS "7,4,7,5,7"
    ELIF G == 7
        DEF PAT EQUS "7,1,2,2,2"
    ELIF G == 8
        DEF PAT EQUS "7,5,7,5,7"
    ELIF G == 9
        DEF PAT EQUS "7,5,7,1,7"
    ELIF G == 10
        DEF PAT EQUS "0,2,0,2,0"
    ELIF G == 11
        DEF PAT EQUS "1,1,2,4,4"
    ELIF G == 12
        DEF PAT EQUS "5,5,5,5,5"
    ELSE
        DEF PAT EQUS "4,6,7,6,4"
    ENDC
    SMALL_GLYPH {PAT}
    PURGE PAT
ENDR
