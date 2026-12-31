; MDTEST.COM - tests de MultiDOS, avec journal dans C:\MDTEST.LOG
;
; A lancer dans chaque console (et, pour comparer, sans MultiDOS). Chaque
; resultat s'affiche et s'ajoute a la fin de C:\MDTEST.LOG (le fichier est
; rouvert a chaque ligne : plusieurs consoles peuvent y ecrire en meme temps).
;
;   MDTEST        tous les tests
;   MDTEST /V     vitesse seulement (a lancer dans plusieurs consoles a la fois)
;
; Tests :
;   1. Moniteur : console courante, premier plan, consoles actives, mode V86
;   2. Memoire : plus grand bloc libre, ligne A20 (XMS fonction 07h)
;   3. Vitesse : tours de boucle par tick d'horloge, pendant 2 secondes
;   4. Clavier : une ligne a recopier, lue par DOS (fonction 0Ah, comme
;      COMMAND.COM sans DOSKEY), comparee caractere par caractere
;   5. Ctrl+C : temps de reaction pendant des affichages, et etat de BREAK
;
; Assemblage (Microsoft Macro Assembler 6.00) :
;   ml /c mdtest.asm
;   link /tiny mdtest.obj,mdtest.com;

        .model  tiny
        .386
        .code
        org     100h

start:  cld
        mov     si, 81h                 ; option /V ?
sk_sp:  lodsb
        cmp     al, ' '
        je      sk_sp
        cmp     al, '/'
        jne     no_opt
        lodsb
        or      al, 20h
        cmp     al, 'v'
        jne     no_opt
        mov     byte ptr [speed_only], 1
no_opt:
        ; --- en-tete ---------------------------------------------------
        call    lclear
        mov     si, offset s_head
        call    lstr
        call    ldate
        call    lflush
        call    test_mon
        cmp     byte ptr [speed_only], 0
        jne     only_speed
        call    test_mem
        call    test_speed
        call    test_kbd
        call    test_ctrlc
        jmp     the_end
only_speed:
        call    test_speed
the_end:
        call    lclear
        mov     si, offset s_end
        call    lstr
        call    lflush
        mov     ax, 4C00h
        int     21h

; ---------------------------------------------------------------------------
; 1. Moniteur
test_mon:
        call    lclear
        mov     si, offset s_mon
        call    lstr
        mov     ax, 4D44h               ; appel au moniteur MultiDOS : ping
        xor     bx, bx
        int     15h
        cmp     ax, 4F4Bh
        jne     tm_none
        push    dx
        push    cx
        mov     si, offset s_cons
        call    lstr
        pop     cx
        pop     dx
        push    dx
        movzx   ax, dl
        inc     ax
        call    ldec
        mov     si, offset s_fg
        call    lstr
        pop     dx
        movzx   ax, dh
        inc     ax
        call    ldec
        mov     si, offset s_act
        call    lstr
        mov     bx, 1                   ; masque des consoles
        mov     dl, '1'
tm_loop:
        test    cx, bx
        jz      tm_next
        mov     al, dl
        call    lchr
        mov     al, ' '
        call    lchr
tm_next:
        inc     dl
        shl     bx, 1
        cmp     dl, '5'
        jb      tm_loop
        jmp     tm_mode
tm_none:
        mov     si, offset s_nomon
        call    lstr
tm_mode:
        smsw    ax
        test    al, 1
        mov     si, offset s_real
        jz      tm_m2
        mov     si, offset s_v86
tm_m2:  call    lstr
        call    lflush
        ret

; ---------------------------------------------------------------------------
; 2. Memoire et A20
test_mem:
        call    lclear
        mov     si, offset s_mem
        call    lstr
        ; notre programme garde toute la memoire : on la rend d'abord
        mov     bx, offset prog_end
        add     bx, 15
        shr     bx, 4
        mov     ah, 4Ah
        int     21h
        mov     bx, 0FFFFh
        mov     ah, 48h
        int     21h
        mov     ax, bx                  ; paragraphes -> Ko
        shr     ax, 6
        call    ldec
        mov     si, offset s_ko
        call    lstr
        ; A20 par XMS
        mov     ax, 4300h
        int     2Fh
        cmp     al, 80h
        jne     tme_noxms
        mov     ax, 4310h
        int     2Fh
        mov     word ptr [xms], bx
        mov     word ptr [xms+2], es
        push    cs
        pop     es
        mov     ah, 07h
        call    dword ptr [xms]
        mov     si, offset s_a20off
        or      ax, ax
        jz      tme_a
        mov     si, offset s_a20on
tme_a:  call    lstr
        jmp     tme_done
tme_noxms:
        mov     si, offset s_noxms
        call    lstr
tme_done:
        call    lflush
        ret

; ---------------------------------------------------------------------------
; 3. Vitesse : tours de boucle par tick, pendant 36 ticks (2 s)
test_speed:
        call    lclear
        mov     si, offset s_speed
        call    lstr
        call    lflush_screen
        push    es
        mov     ax, 40h
        mov     es, ax
        mov     ax, es:[6Ch]            ; attendre le debut d'un tick
ts_w:   cmp     ax, es:[6Ch]
        je      ts_w
        mov     dx, es:[6Ch]
        add     dx, 36
        xor     ebx, ebx
ts_l:   inc     ebx
        cmp     dx, es:[6Ch]
        jne     ts_l
        pop     es
        mov     eax, ebx
        xor     edx, edx
        mov     ecx, 36
        div     ecx
        call    lclear
        mov     si, offset s_speed
        call    lstr
        call    ldec32
        mov     si, offset s_pertick
        call    lstr
        call    lflush
        ret

; ---------------------------------------------------------------------------
; 4. Clavier : ligne lue par DOS (fonction 0Ah)
test_kbd:
        call    lclear
        mov     si, offset s_kbd1
        call    lstr
        call    lflush_screen
        call    lclear
        mov     si, offset s_kbd2
        call    lstr
        mov     si, offset expect
        call    lstr
        call    lflush_screen
        mov     dx, offset s_prompt
        mov     ah, 09h
        int     21h
        mov     byte ptr [kbuf], 80
        mov     dx, offset kbuf
        mov     ah, 0Ah
        int     21h
        mov     dx, offset s_crlf
        mov     ah, 09h
        int     21h
        ; compare
        mov     si, offset expect
        mov     di, offset kbuf+2
        movzx   cx, byte ptr [kbuf+1]
        xor     bx, bx                  ; erreurs
        mov     [elen], 0
tk_len: cmp     byte ptr [si], 0
        je      tk_cmp0
        inc     si
        inc     word ptr [elen]
        jmp     tk_len
tk_cmp0:
        mov     si, offset expect
        call    lclear
        mov     si, offset s_kbd3
        call    lstr
        mov     si, offset kbuf+2       ; ce qui a ete tape
        movzx   cx, byte ptr [kbuf+1]
        jcxz    tk_t0
tk_t:   lodsb
        call    lchr
        loop    tk_t
tk_t0:  call    lflush
        ; differences caractere par caractere
        mov     si, offset expect
        mov     di, offset kbuf+2
        movzx   cx, byte ptr [kbuf+1]
        xor     dx, dx                  ; position
        mov     word ptr [kerr], 0
tk_c:   mov     al, [si]
        or      al, al
        jz      tk_tail
        cmp     dx, cx
        jae     tk_short
        cmp     al, [di]
        je      tk_same
        push    si
        push    cx
        push    dx
        push    ax
        call    lclear
        mov     si, offset s_diff1
        call    lstr
        pop     ax
        pop     dx
        push    dx
        push    ax
        mov     ax, dx
        inc     ax
        call    ldec
        mov     si, offset s_diff2
        call    lstr
        pop     ax
        push    ax
        call    lhex2
        mov     si, offset s_diff3
        call    lstr
        mov     al, [di]
        call    lhex2
        call    lflush
        pop     ax
        pop     dx
        pop     cx
        pop     si
        inc     word ptr [kerr]
tk_same:
        inc     si
        inc     di
        inc     dx
        jmp     tk_c
tk_short:
        inc     word ptr [kerr]
tk_tail:
        mov     ax, [elen]
        cmp     ax, cx
        je      tk_res
        inc     word ptr [kerr]         ; longueur differente
tk_res: call    lclear
        mov     si, offset s_kok
        cmp     word ptr [kerr], 0
        jz      tk_r2
        mov     si, offset s_kko
tk_r2:  call    lstr
        mov     si, offset s_len1
        call    lstr
        movzx   ax, byte ptr [kbuf+1]
        call    ldec
        mov     si, offset s_len2
        call    lstr
        mov     ax, [elen]
        call    ldec
        mov     si, offset s_bda
        call    lstr
        push    es
        mov     ax, 40h
        mov     es, ax
        mov     al, es:[17h]
        call    lhex2
        mov     al, ' '
        call    lchr
        mov     al, es:[18h]
        call    lhex2
        mov     al, ' '
        call    lchr
        mov     al, es:[96h]
        call    lhex2
        pop     es
        call    lflush
        ret

; ---------------------------------------------------------------------------
; 5. Ctrl+C pendant des affichages
test_ctrlc:
        call    lclear
        mov     si, offset s_brk
        call    lstr
        mov     ax, 3300h
        int     21h
        mov     si, offset s_off
        or      dl, dl
        jz      tc_b
        mov     si, offset s_on
tc_b:   call    lstr
        call    lflush
        call    lclear
        mov     si, offset s_cc1
        call    lstr
        call    lflush_screen
        ; notre INT 23h : note l'heure et continue
        mov     ax, 2523h
        mov     dx, offset new23
        int     21h
        mov     byte ptr [got_cc], 0
        push    es
        mov     ax, 40h
        mov     es, ax
        mov     ax, es:[6Ch]
        mov     [t_start], ax
        add     ax, 364                 ; 20 s
        mov     [t_limit], ax
tc_l:   mov     dl, '.'                 ; un point par demi-seconde...
        mov     ah, 02h
        int     21h
        mov     ax, es:[6Ch]
        add     ax, 9
        mov     [t_next], ax
tc_d:   mov     ah, 30h                 ; ... et, entre-temps, des appels a
        int     21h                     ; DOS sans affichage
        cmp     byte ptr [got_cc], 0
        jne     tc_got
        mov     ax, es:[6Ch]
        cmp     ax, [t_next]
        jne     tc_d
        cmp     byte ptr [got_cc], 0
        jne     tc_got
        mov     ax, es:[6Ch]
        cmp     ax, [t_limit]
        jne     tc_l
        pop     es
        call    lclear
        mov     si, offset s_cc_no
        call    lstr
        call    lflush
        ret
tc_got: pop     es
        call    lclear
        mov     si, offset s_cc_ok
        call    lstr
        mov     ax, [t_cc]
        sub     ax, [t_start]
        mov     cx, 10                  ; ticks -> dixiemes de seconde
        mul     cx
        mov     cx, 18
        div     cx
        xor     dx, dx
        mov     cx, 10
        div     cx
        push    dx
        call    ldec
        mov     al, ','
        call    lchr
        pop     ax
        call    ldec
        mov     si, offset s_sec
        call    lstr
        call    lflush
        ret

new23:  push    ax
        push    es
        mov     ax, 40h
        mov     es, ax
        mov     ax, es:[6Ch]
        mov     cs:[t_cc], ax
        mov     byte ptr cs:[got_cc], 1
        pop     es
        pop     ax
        iret

; ---------------------------------------------------------------------------
; Ligne de journal : construite dans lbuf, puis affichee et ajoutee au fichier

lclear: mov     word ptr [lpos], offset lbuf
        ret

lchr:   push    di
        mov     di, [lpos]
        cmp     di, offset lbuf + 200
        jae     lc_r
        mov     [di], al
        inc     word ptr [lpos]
lc_r:   pop     di
        ret

lstr:   push    ax
ls_l:   lodsb
        or      al, al
        jz      ls_r
        call    lchr
        jmp     ls_l
ls_r:   pop     ax
        ret

; AX en decimal
ldec:   push    eax
        movzx   eax, ax
        call    ldec32
        pop     eax
        ret

; EAX en decimal
ldec32: push    eax
        push    ebx
        push    ecx
        push    edx
        mov     ebx, 10
        xor     ecx, ecx
ld_d:   xor     edx, edx
        div     ebx
        push    dx
        inc     cx
        or      eax, eax
        jnz     ld_d
ld_p:   pop     ax
        add     al, '0'
        call    lchr
        loop    ld_p
        pop     edx
        pop     ecx
        pop     ebx
        pop     eax
        ret

; AL en hexadecimal
lhex2:  push    ax
        shr     al, 4
        call    lnib
        pop     ax
        push    ax
        and     al, 0Fh
        call    lnib
        pop     ax
        ret
lnib:   add     al, '0'
        cmp     al, '9'
        jbe     ln_ok
        add     al, 7
ln_ok:  jmp     lchr

; date et heure
ldate:  mov     ah, 2Ah
        int     21h
        push    cx
        push    dx
        movzx   ax, dl
        call    ldec2
        mov     al, '/'
        call    lchr
        pop     dx
        movzx   ax, dh
        call    ldec2
        mov     al, '/'
        call    lchr
        pop     ax
        call    ldec
        mov     al, ' '
        call    lchr
        mov     ah, 2Ch
        int     21h
        push    cx
        movzx   ax, ch
        call    ldec2
        mov     al, ':'
        call    lchr
        pop     cx
        movzx   ax, cl
        call    ldec2
        mov     al, ':'
        call    lchr
        movzx   ax, dh
        call    ldec2
        ret
ldec2:  cmp     ax, 10
        jae     ldec
        push    ax
        mov     al, '0'
        call    lchr
        pop     ax
        jmp     ldec

; affiche la ligne (sans l'ecrire dans le journal)
lflush_screen:
        mov     si, offset lbuf
lfs_l:  cmp     si, [lpos]
        jae     lfs_e
        mov     dl, [si]
        mov     ah, 02h
        int     21h
        inc     si
        jmp     lfs_l
lfs_e:  mov     dx, offset s_crlf
        mov     ah, 09h
        int     21h
        ret

; affiche la ligne et l'ajoute a C:\MDTEST.LOG
lflush: call    lflush_screen
        mov     al, 13
        call    lchr
        mov     al, 10
        call    lchr
        mov     dx, offset logname
        mov     ax, 3D01h               ; ouvrir en ecriture
        int     21h
        jnc     lf_open
        mov     dx, offset logname
        xor     cx, cx
        mov     ah, 3Ch                 ; sinon le creer
        int     21h
        jc      lf_err
lf_open:
        mov     bx, ax
        xor     cx, cx
        xor     dx, dx
        mov     ax, 4202h               ; fin du fichier
        int     21h
        mov     dx, offset lbuf
        mov     cx, [lpos]
        sub     cx, dx
        mov     ah, 40h
        int     21h
        mov     ah, 3Eh
        int     21h
        ret
lf_err: cmp     byte ptr [log_warned], 0
        jne     lf_r
        mov     byte ptr [log_warned], 1
        mov     dx, offset s_logerr
        mov     ah, 09h
        int     21h
lf_r:   ret

; ---------------------------------------------------------------------------
logname     db  'C:\MDTEST.LOG', 0
s_head      db  '=== MDTEST 1.1 - ', 0
s_end       db  '=== fin', 0
s_mon       db  '1. moniteur : ', 0
s_cons      db  'console ', 0
s_fg        db  ', premier plan ', 0
s_act       db  ', consoles actives ', 0
s_nomon     db  'pas de moniteur MultiDOS', 0
s_real      db  ' ; processeur en mode reel', 0
s_v86       db  ' ; processeur en mode V86', 0
s_mem       db  '2. memoire : plus grand bloc libre ', 0
s_ko        db  ' Ko', 0
s_a20on     db  ' ; A20 ouverte', 0
s_a20off    db  ' ; A20 fermee', 0
s_noxms     db  ' ; pas de XMS', 0
s_speed     db  '3. vitesse : ', 0
s_pertick   db  ' tours de boucle par tick (moyenne sur 2 s)', 0
s_kbd1      db  '4. clavier : recopiez exactement la ligne ci-dessous, puis Entree', 0
s_kbd2      db  '   ', 0
s_prompt    db  '   $'
s_kbd3      db  '4. clavier : tape   : ', 0
s_diff1     db  '4. clavier : difference en position ', 0
s_diff2     db  ' : attendu ', 0
s_diff3     db  ', recu ', 0
s_kok       db  '4. clavier : OK', 0
s_kko       db  '4. clavier : ERREURS', 0
s_len1      db  ' (', 0
s_len2      db  ' caracteres sur ', 0
s_bda       db  ') ; etat 0040:0017 0018 0096 = ', 0
s_brk       db  '5. Ctrl+C : BREAK=', 0
s_on        db  'ON', 0
s_off       db  'OFF', 0
s_cc1       db  '5. Ctrl+C : appuyez sur Ctrl+C (20 s au plus ; un point par demi-seconde)', 0
s_cc_ok     db  '5. Ctrl+C : recu apres ', 0
s_sec       db  ' s', 0
s_cc_no     db  '5. Ctrl+C : rien recu en 20 s', 0
s_crlf      db  13, 10, '$'
s_logerr    db  '(impossible d''ecrire C:\MDTEST.LOG)', 13, 10, '$'
; ligne a recopier (page de codes 850) : lettres, signes de la touche Option
; droite, chiffres, accents
expect      db  'azerty AZERTY \ | [ ] { } @ # < > 0123456789 '
            db  82h, ' ', 8Ah, ' ', 85h, ' ', 87h, ' ', 97h, 0

speed_only  db  0
log_warned  db  0
got_cc      db  0
t_start     dw  0
t_limit     dw  0
t_cc        dw  0
t_next      dw  0
elen        dw  0
kerr        dw  0
lpos        dw  0
xms         dd  0
kbuf        db  82 dup (0)
lbuf        db  210 dup (0)
prog_end:
        end     start
