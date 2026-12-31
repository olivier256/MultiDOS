; ISV86.COM - indique si DOS tourne en mode reel ou sous un moniteur V86
; (SMSW n'est pas privilegiee : elle donne le bit PE de CR0 meme en V86)
        .model  tiny
        .286
        .code
        org     100h
start:  smsw    ax
        mov     dx, offset m_real
        test    al, 1
        jz      show
        mov     dx, offset m_v86
show:   mov     ah, 9
        int     21h
        mov     ax, 4C00h
        int     21h
m_real  db      'Mode reel : pas de moniteur V86.', 13, 10, '$'
m_v86   db      'Mode V86 : DOS tourne sous un moniteur (MultiDOS, EMM386...).', 13, 10, '$'
        end     start
