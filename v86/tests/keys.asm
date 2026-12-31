; KEYS.COM - affiche les codes du clavier tels que DOS les recoit
;
; Pour chaque octet lu sur le port 60h par le gestionnaire du clavier
; (KEYB puis BIOS), KEYS affiche son code en hexadecimal ; pour chaque
; caractere que le BIOS met dans le tampon, il affiche ensuite le caractere
; et son code (INT 16h). Les relachements sont marques d'un '-'.
; Echap (deux fois de suite) pour quitter.
;
; Sert a comparer ce que voit DOS avec et sans MultiDOS (choix NORMAL et
; MULTIDOS du menu), par exemple pour une touche qui pose probleme.
;
; Assemblage (Microsoft Macro Assembler 6.00) :
;   ml /c keys.asm
;   link /tiny keys.obj,keys.com;

        .model  tiny
        .286
        .code
        org     100h

start:  mov     dx, offset msg_hello
        mov     ah, 09h
        int     21h
        ; detourne INT 9
        mov     ax, 3509h
        int     21h
        mov     word ptr [old9], bx
        mov     word ptr [old9+2], es
        mov     dx, offset new9
        mov     ax, 2509h
        int     21h

main:   ; octets captes par INT 9
        mov     bx, [rd]
        cmp     bx, [wr]
        je      m_chars
        mov     al, [ring+bx]
        inc     bx
        and     bx, 63
        mov     [rd], bx
        call    pscan
        jmp     main
m_chars:
        mov     ah, 11h                 ; caractere disponible ?
        int     16h
        jz      main
        mov     ah, 10h
        int     16h
        push    ax
        mov     dx, offset msg_arrow
        mov     ah, 09h
        int     21h
        pop     ax
        push    ax
        cmp     al, 20h                 ; caractere affichable ?
        jb      m_noch
        mov     dl, '['
        mov     ah, 02h
        int     21h
        pop     ax
        push    ax
        mov     dl, al
        mov     ah, 02h
        int     21h
        mov     dl, ']'
        mov     ah, 02h
        int     21h
        mov     dl, ' '
        mov     ah, 02h
        int     21h
m_noch: pop     ax
        push    ax
        mov     al, ah                  ; code de touche
        call    phex
        pop     ax
        push    ax
        call    phex                    ; caractere
        ; etat des touches de controle (0040:0017, 0040:0018)
        mov     dx, offset msg_flags
        mov     ah, 09h
        int     21h
        push    ds
        mov     ax, 40h
        mov     ds, ax
        mov     al, ds:[17h]
        mov     ah, ds:[18h]
        pop     ds
        push    ax
        call    phex
        pop     ax
        mov     al, ah
        call    phex
        mov     dx, offset msg_crlf
        mov     ah, 09h
        int     21h
        pop     ax
        cmp     al, 1Bh                 ; Echap deux fois : fin
        jne     m_noesc
        cmp     byte ptr [esc1], 0
        jne     quit
        mov     byte ptr [esc1], 1
        jmp     main
m_noesc:
        mov     byte ptr [esc1], 0
        jmp     main

quit:   push    ds
        lds     dx, [old9]
        mov     ax, 2509h
        int     21h
        pop     ds
        mov     ax, 4C00h
        int     21h

; affiche AL (code du port 60h) : "xx " ou "-xx " pour un relachement
pscan:  push    ax
        test    al, 80h
        jz      ps_mk
        cmp     al, 0E0h                ; E0 et E1 sont des prefixes
        jae     ps_mk
        mov     dl, '-'
        mov     ah, 02h
        int     21h
ps_mk:  pop     ax
        call    phex
        mov     dl, ' '
        mov     ah, 02h
        int     21h
        ret

; affiche AL en hexadecimal (2 chiffres)
phex:   push    ax
        shr     al, 4
        call    pnib
        pop     ax
        and     al, 0Fh
pnib:   add     al, '0'
        cmp     al, '9'
        jbe     pn_ok
        add     al, 7
pn_ok:  mov     dl, al
        mov     ah, 02h
        int     21h
        ret

; INT 9 : note l'octet du port 60h, puis passe la main
new9:   push    ax
        push    bx
        in      al, 60h
        mov     bx, cs:[wr]
        mov     cs:[ring+bx], al
        inc     bx
        and     bx, 63
        cmp     bx, cs:[rd]
        je      n9_full
        mov     cs:[wr], bx
n9_full:
        pop     bx
        pop     ax
        jmp     dword ptr cs:[old9]

old9    dd      0
rd      dw      0
wr      dw      0
esc1    db      0
ring    db      64 dup (0)

msg_hello db    'KEYS : codes du clavier (port 60h), caractere [c] code:car, '
          db    'etat 0040:0017 0040:0018.', 13, 10
          db    'Echap deux fois pour quitter.', 13, 10, '$'
msg_arrow db    ' -> $'
msg_flags db    '  etat $'
msg_crlf  db    13, 10, '$'

        end     start
