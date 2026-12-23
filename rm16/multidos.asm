; =============================================================================
;  MULTIDOS.COM - consoles multiples pour MS-DOS (piste 1 : mode reel, sans V86)
;
;  v0.2 : bascule entre 4 consoles avec Ctrl+Alt+F1..F4.
;         Une seule console s'execute a la fois ; les autres sont gelees.
;         Chaque console a son COMMAND.COM, son ecran, son repertoire courant,
;         ses vecteurs d'interruption et sa propre zone de memoire.
;         Sauvegardes en XMS si possible (resident d'environ 3 Ko, chargeable
;         en memoire superieure avec LH). MULTIDOS /Q desinstalle.
;
;  Principe : un seul noyau DOS, dont l'etat "par instance" est echange
;  a chaque bascule :
;    - SDA (Swappable Data Area, INT 21h/5D06h) : PSP courant, DTA, InDOS,
;      piles internes de DOS...
;    - CDS (Current Directory Structure) : repertoire courant de chaque lecteur
;    - table des vecteurs d'interruption (0000:0000, 1 Ko)
;    - zone BIOS video (0040:0049) et memoire ecran texte
;    - memoire : chaque console a sa partition ; les blocs libres des autres
;      partitions sont "gares" (marques comme appartenant a MULTIDOS) pour que
;      DOS ne les donne pas.
;
;  Assemblage (Turbo Assembler) : tasm /m multidos.asm
;                                tlink /t multidos.obj
; =============================================================================

        .model  tiny
        .code
        locals  @@
        org     100h

NSESS           equ     4               ; nombre de consoles
SCRSZ           equ     4000            ; 80x25x2
BDASZ           equ     32              ; 0040:0049 .. 0040:0068
STKSZ           equ     512             ; pile de demarrage d'une console
IVTSZ           equ     1024
PSPBLK          equ     30h             ; PSP racine + pile (paragraphes)
OFF_STK         equ     100h            ; pile dans ce bloc, apres le PSP

; etats d'une console
ST_FREE         equ     0
ST_RUN          equ     1
ST_DEAD         equ     2

; champs de la table des consoles
S_STATE         equ     0               ; octet
S_FULL          equ     1               ; octet : SDA complete sauvegardee ?
S_SS            equ     2
S_SP            equ     4
S_RBEG          equ     6               ; debut de partition (segment MCB)
S_REND          equ     8               ; fin de partition (exclue)
S_SEG           equ     10              ; bloc PSP racine + pile (consoles 2-4)
S_SIZE          equ     12

; Chaque console (plus l'instantane "DOS propre", numero NSESS) a un bloc de
; sauvegarde, en XMS ou a defaut en memoire conventionnelle :
;   +0 ecran, +off_sda, +off_cds, +off_ivt, +off_bda (calcules a l'installation)

; sens d'un transfert
X_SAVE          equ     0               ; memoire vive -> sauvegarde
X_LOAD          equ     1               ; sauvegarde -> memoire vive

start:          jmp     install

sig             db      'MULTIDOS'      ; signature (detection double installation)
ver_str         db      '0.2'

; ------------------------------------------------------------- donnees -----
old8            dd      0
old9            dd      0
old10           dd      0
old13           dd      0
old28           dd      0

sda_ptr         dd      0
sda_full        dw      0               ; taille a echanger quand InDOS <> 0
sda_min         dw      0               ; taille toujours echangee
sda_pre         dw      0               ; octets supplementaires avant la SDA
sda_fptr        dd      0               ; debut de la zone complete (SDA - pre)
sda_flen        dw      0               ; taille de la zone complete
cds_ptr         dd      0
cds_len         dw      0
first_mcb       dw      0
our_psp         dw      0
env_seg         dw      0

off_sda         dw      0
off_cds         dw      0
off_ivt         dw      0
off_bda         dw      0
blk_size        dw      0               ; taille d'un bloc de sauvegarde (octets)
blk_paras       dw      0               ; idem en paragraphes (mode conventionnel)
blk_base        dw      0               ; segment du premier bloc (mode conventionnel)

use_xms         db      0
xms_entry       dd      0
xms_handle      dw      0
; structure de deplacement XMS (fonction 0Bh)
mv_len          dd      0
mv_src_h        dw      0
mv_src_off      dd      0
mv_dst_h        dw      0
mv_dst_off      dd      0
mv_tail         dw      0               ; pour le dernier octet d'une longueur impaire

cur             db      0               ; console active
pending         db      0FFh            ; bascule demandee (0FFh = aucune)
target          db      0
in_switch       db      0
busy            db      0               ; BIOS video/disque en cours

comspec         db      80 dup (0)
cmdtail         db      0, 0Dh
fcb_dummy       db      16 dup (0)
parmblk         dw      0               ; environnement : celui du parent
                dw      cmdtail, 0
                dw      fcb_dummy, 0
                dw      fcb_dummy, 0

sess            db      NSESS*S_SIZE dup (0)

msg_banner      db      13,10,'MultiDOS - console $'
msg_end         db      13,10,'MultiDOS : session termin',82h,'e.',13,10,'$'
msg_noexec      db      13,10,'MultiDOS : impossible de lancer COMMAND.COM.',13,10,'$'

                even
istack          dw      256 dup (0)
istack_top:

; ----------------------------------------------------- utilitaires ---------

; AL = numero de console -> BX = adresse de l'entree (CS:)
sess_ptr:       push    ax
                mov     ah, S_SIZE
                mul     ah
                add     ax, offset sess
                mov     bx, ax
                pop     ax
                ret

; AX = segment de l'ecran texte selon le mode BIOS (lit 0040:0049)
scr_seg:        push    ds
                xor     ax, ax
                mov     ds, ax
                mov     al, ds:[449h]
                pop     ds
                cmp     al, 7
                mov     ax, 0B800h
                jne     @@ok
                mov     ax, 0B000h
@@ok:           ret

; Transfert entre la memoire vive et le bloc de sauvegarde d'une console.
;   AL = console (NSESS = instantane propre), SI = position dans le bloc,
;   CX = longueur, ES:DI = adresse en memoire vive, DH = X_SAVE ou X_LOAD.
;   DS = CS. Tous les registres sont preserves.
xfer:           push    ax
                push    bx
                push    cx
                push    dx
                push    si
                push    di
                push    es
                jcxz    @@none
                mov     bl, dh                  ; BL = sens
                cmp     byte ptr [use_xms], 0
                je      @@conv
                jmp     @@xms
@@none:         jmp     @@ret
@@conv:
                ; --- memoire conventionnelle
                xor     ah, ah
                mul     word ptr [blk_paras]
                add     ax, [blk_base]          ; AX = segment du bloc
                cmp     bl, X_SAVE
                je      @@csave
                jmp     @@cload
@@csave:        push    ds
                mov     bx, es
                mov     ds, bx
                mov     es, ax
                xchg    si, di                  ; DS:SI = vive, ES:DI = bloc
                rep     movsb
                pop     ds
                jmp     @@ret
@@cload:        push    ds
                mov     ds, ax                  ; DS:SI = bloc, ES:DI = vive
                rep     movsb
                pop     ds
                jmp     @@ret
                ; --- XMS (longueurs paires uniquement)
@@xms:          xor     ah, ah
                mul     word ptr [blk_size]
                add     ax, si
                adc     dx, 0                   ; DX:AX = position dans le handle
                cmp     bl, X_SAVE
                jne     @@xload
                inc     cx                      ; lire un octet de trop est sans danger
                and     cx, 0FFFEh
                mov     word ptr [mv_len], cx
                mov     word ptr [mv_src_h], 0
                mov     word ptr [mv_src_off], di
                mov     word ptr [mv_src_off+2], es
                mov     bx, [xms_handle]
                mov     [mv_dst_h], bx
                mov     word ptr [mv_dst_off], ax
                mov     word ptr [mv_dst_off+2], dx
                call    xms_move
                jmp     @@ret
@@xload:        mov     bx, cx                  ; longueur demandee
                and     cx, 0FFFEh              ; partie paire, copiee directement
                jcxz    @@tail
                mov     word ptr [mv_len], cx
                push    bx
                mov     bx, [xms_handle]
                mov     [mv_src_h], bx
                pop     bx
                mov     word ptr [mv_src_off], ax
                mov     word ptr [mv_src_off+2], dx
                mov     word ptr [mv_dst_h], 0
                mov     word ptr [mv_dst_off], di
                mov     word ptr [mv_dst_off+2], es
                call    xms_move
@@tail:         test    bl, 1                   ; longueur impaire : dernier octet
                jz      @@ret
                add     ax, cx
                adc     dx, 0
                mov     word ptr [mv_len], 2
                mov     bx, [xms_handle]
                mov     [mv_src_h], bx
                mov     word ptr [mv_src_off], ax
                mov     word ptr [mv_src_off+2], dx
                mov     word ptr [mv_dst_h], 0
                mov     word ptr [mv_dst_off], offset mv_tail
                mov     word ptr [mv_dst_off+2], cs
                call    xms_move
                mov     al, byte ptr [mv_tail]
                add     di, cx
                mov     es:[di], al
@@ret:          pop     es
                pop     di
                pop     si
                pop     dx
                pop     cx
                pop     bx
                pop     ax
                ret

; Deplacement XMS decrit par mv_len... (DS = CS)
xms_move:       push    ax
                push    bx
                push    dx
                push    si
                mov     si, offset mv_len
                mov     ah, 0Bh
                call    dword ptr [xms_entry]
                pop     si
                pop     dx
                pop     bx
                pop     ax
                ret

; ------------------------------------------------- gestionnaires INT -------

; Clavier : detecte Ctrl+Alt+F1..F4 avant le BIOS
int9:           push    ax
                in      al, 60h
                cmp     al, 3Bh                 ; F1 (enfoncement)
                jb      @@chain
                cmp     al, 3Bh+NSESS-1
                ja      @@chain
                push    ds
                push    ax
                xor     ax, ax
                mov     ds, ax
                mov     al, ds:[417h]              ; etat des touches de controle
                and     al, 0Ch                 ; Ctrl (04h) + Alt (08h)
                cmp     al, 0Ch
                pop     ax
                pop     ds
                jne     @@chain
                sub     al, 3Bh
                cmp     al, cs:[cur]
                je      @@eat
                mov     cs:[pending], al
@@eat:           in      al, 61h                 ; acquitte le clavier (XT)
                mov     ah, al
                or      al, 80h
                out     61h, al
                mov     al, ah
                out     61h, al
                mov     al, 20h                 ; fin d'interruption
                out     20h, al
                pop     ax
                iret
@@chain:         pop     ax
                jmp     dword ptr cs:[old9]

; BIOS video et disque : on compte les appels en cours pour ne pas basculer
; au milieu d'un appel BIOS
int10:          inc     byte ptr cs:[busy]
                pushf
                call    dword ptr cs:[old10]
                pushf
                dec     byte ptr cs:[busy]
                popf
                retf    2

int13:          inc     byte ptr cs:[busy]
                pushf
                call    dword ptr cs:[old13]
                pushf
                dec     byte ptr cs:[busy]
                popf
                retf    2

; Horloge : bascule si DOS n'est pas occupe
int8:           pushf
                call    dword ptr cs:[old8]           ; BIOS (compteur + EOI)
                cmp     byte ptr cs:[pending], 0FFh
                je      @@ret
                cmp     byte ptr cs:[in_switch], 0
                jne     @@ret
                push    ax
                push    ds
                push    si
                lds     si, cs:[sda_ptr]
                cmp     word ptr [si], 0            ; ErrorMode et InDOS a zero
                jne     @@no
                cmp     byte ptr cs:[busy], 0
                jne     @@no
                mov     al, 0Bh                 ; lit l'ISR du PIC maitre
                out     20h, al
                in      al, 20h
                mov     ah, al
                mov     al, 0Ah                 ; remet le PIC en lecture IRR
                out     20h, al
                test    ah, ah                  ; autre IRQ en cours ?
                jnz     @@no
                pop     si
                pop     ds
                pop     ax
                call    switch_now
                iret
@@no:            pop     si
                pop     ds
                pop     ax
@@ret:           iret

; Attente DOS (INT 28h) : DOS attend une touche, InDOS vaut 1 ; on peut
; basculer en echangeant toute la SDA (piles internes comprises)
int28:          pushf
                call    dword ptr cs:[old28]
                cmp     byte ptr cs:[pending], 0FFh
                je      @@ret
                cmp     byte ptr cs:[in_switch], 0
                jne     @@ret
                push    ax
                push    ds
                push    si
                lds     si, cs:[sda_ptr]
                cmp     byte ptr [si], 0            ; ErrorMode
                jne     @@no
                cmp     byte ptr [si+1], 1          ; InDOS <= 1
                ja      @@no
                cmp     byte ptr cs:[busy], 0
                jne     @@no
                pop     si
                pop     ds
                pop     ax
                call    switch_now
                iret
@@no:            pop     si
                pop     ds
                pop     ax
@@ret:           iret

; Pour les nouvelles consoles, tant que COMMAND.COM n'a pas installe les siens
new23:          iret
new24:          mov     al, 3                   ; echec
                iret

; ------------------------------------------------------ la bascule ---------
; Appelee (near) depuis int8/int28, interruptions masquees.
; Sauve tous les registres sur la pile de la console courante, echange le
; contexte, puis repart sur la pile de la console cible.
switch_now:     push    ax
                push    bx
                push    cx
                push    dx
                push    si
                push    di
                push    bp
                push    ds
                push    es
                mov     ax, cs
                mov     ds, ax
                mov     byte ptr [in_switch], 1
                mov     al, [pending]
                mov     byte ptr [pending], 0FFh
                cmp     al, [cur]
                je      @@same
                mov     [target], al

                mov     al, [cur]
                call    sess_ptr
                mov     [bx+S_SS], ss
                mov     [bx+S_SP], sp
                mov     cx, cs                  ; pile interne
                mov     ss, cx
                mov     sp, offset istack_top
                cld

                cmp     byte ptr [bx+S_STATE], ST_DEAD
                jne     @@save
                mov     byte ptr [bx+S_STATE], ST_FREE
                call    mem_reclaim             ; on recupere toute sa memoire
                jmp     short @@saved
@@save:         call    save_ctx
@@saved:        mov     al, [target]
                call    mem_activate
                mov     al, [target]
                call    sess_ptr
                cmp     byte ptr [bx+S_STATE], ST_FREE
                jne     @@restore
                call    init_ctx
                jmp     short @@go
@@restore:      call    restore_ctx
@@go:           mov     al, [target]
                mov     [cur], al
                call    sess_ptr
                mov     ss, [bx+S_SS]
                mov     sp, [bx+S_SP]
@@same:         mov     byte ptr [in_switch], 0
                pop     es
                pop     ds
                pop     bp
                pop     di
                pop     si
                pop     dx
                pop     cx
                pop     bx
                pop     ax
                ret

; Sauvegarde de la console AL (BX = son entree, DS = CS)
save_ctx:       mov     dh, X_SAVE
                les     di, [sda_ptr]
                mov     byte ptr [bx+S_FULL], 0
                cmp     byte ptr es:[di+1], 0   ; InDOS
                je      @@min
                mov     byte ptr [bx+S_FULL], 1
                les     di, [sda_fptr]
                mov     cx, [sda_flen]
                mov     si, [off_sda]
                jmp     short @@sda
@@min:          mov     cx, [sda_min]
                mov     si, [off_sda]
                add     si, [sda_pre]
@@sda:          call    xfer
                call    ctx_common
                push    ax
                call    scr_seg
                mov     es, ax
                pop     ax
                xor     di, di
                xor     si, si
                mov     cx, SCRSZ
                call    xfer
                ret

; CDS, vecteurs et zone BIOS video, dans le sens DH (AL = console)
ctx_common:     les     di, [cds_ptr]
                mov     cx, [cds_len]
                mov     si, [off_cds]
                call    xfer
                xor     di, di
                mov     es, di
                mov     cx, IVTSZ
                mov     si, [off_ivt]
                call    xfer
                mov     di, 449h
                mov     cx, BDASZ
                mov     si, [off_bda]
                call    xfer
                ret

; Restauration de la console AL (BX = son entree, DS = CS)
restore_ctx:    mov     dh, X_LOAD
                cmp     byte ptr [bx+S_FULL], 0
                je      @@min
                les     di, [sda_fptr]
                mov     cx, [sda_flen]
                mov     si, [off_sda]
                jmp     short @@sda
@@min:          les     di, [sda_ptr]
                mov     cx, [sda_min]
                mov     si, [off_sda]
                add     si, [sda_pre]
@@sda:          call    xfer
                call    ctx_common
                push    ax
                call    scr_seg                 ; d'apres le mode video restaure
                mov     es, ax
                pop     ax
                xor     di, di
                xor     si, si
                mov     cx, SCRSZ
                call    xfer
                call    hw_cursor
                call    kbd_flush
                ret

; Nouvelle console AL : etat DOS propre, ecran vide, pile de demarrage
; (BX = son entree, DS = CS)
init_ctx:       push    ax
                mov     al, NSESS               ; instantane propre
                mov     dh, X_LOAD
                les     di, [sda_ptr]
                mov     cx, [sda_min]
                mov     si, [off_sda]
                add     si, [sda_pre]
                call    xfer
                les     di, [cds_ptr]
                mov     cx, [cds_len]
                mov     si, [off_cds]
                call    xfer
                xor     di, di
                mov     es, di
                mov     cx, IVTSZ
                mov     si, [off_ivt]
                call    xfer
                ; ecran vide
                call    scr_seg
                mov     es, ax
                xor     di, di
                mov     ax, 0720h
                mov     cx, SCRSZ/2
                rep     stosw
                push    bx
                mov     ah, 2                   ; curseur en haut a gauche
                xor     bh, bh
                xor     dx, dx
                int     10h
                pop     bx
                call    kbd_flush
                pop     ax
                ; pile : de quoi faire "pop es..ax ; ret" vers session_start
                mov     es, [bx+S_SEG]
                mov     di, OFF_STK+STKSZ
                std
                dec     di
                dec     di
                push    ax
                mov     ax, offset session_start ; adresse de retour
                stosw
                pop     ax                      ; AX = numero de console
                xor     ah, ah
                stosw
                xor     ax, ax
                stosw                           ; bx
                stosw                           ; cx
                stosw                           ; dx
                stosw                           ; si
                stosw                           ; di
                stosw                           ; bp
                mov     ax, cs
                stosw                           ; ds
                stosw                           ; es
                cld
                inc     di
                inc     di
                mov     [bx+S_SP], di
                mov     [bx+S_SS], es
                mov     byte ptr [bx+S_STATE], ST_RUN
                ret

; Curseur materiel d'apres la zone BIOS restauree
hw_cursor:      push    ds
                xor     ax, ax
                mov     ds, ax
                mov     cx, ds:[460h]
                mov     dx, ds:[450h]
                pop     ds
                push    dx
                mov     ah, 1
                int     10h
                pop     dx
                mov     ah, 2
                xor     bh, bh
                int     10h
                ret

kbd_flush:      push    ds
                mov     ax, 40h
                mov     ds, ax
                mov     ax, ds:[1Ah]
                mov     ds:[1Ch], ax
                pop     ds
                ret

; Gare / libere les blocs memoire pour que seule la partition de la
; console AL soit visible de DOS
mem_activate:   mov     dl, al
                mov     ax, [first_mcb]
@@loop:         mov     es, ax
                mov     cl, es:[0]
                cmp     cl, 'M'
                je      @@ok
                cmp     cl, 'Z'
                jne     @@done                  ; chaine abimee : on s'arrete
@@ok:           mov     bx, es:[1]              ; proprietaire
                test    bx, bx
                jnz     @@owned
                call    in_region
                jc      @@next
                mov     bx, [our_psp]           ; on gare ce bloc libre
                mov     es:[1], bx
                jmp     short @@next
@@owned:        cmp     bx, [our_psp]
                jne     @@next
                call    is_ours
                je      @@next
                call    in_region
                jnc     @@next
                mov     word ptr es:[1], 0      ; bloc gare de la cible : libere
@@next:         cmp     byte ptr es:[0], 'Z'
                je      @@done
                mov     ax, es
                add     ax, es:[3]
                inc     ax
                jmp     @@loop
@@done:         ret

; ES = MCB d'un bloc appartenant a MULTIDOS. ZF = 1 si c'est un bloc a nous
; (programme, environnement, PSP racine d'une console) et non un bloc gare
is_ours:        push    ax
                push    bx
                push    cx
                mov     cx, es
                inc     cx
                cmp     cx, [our_psp]
                je      @@ret
                cmp     cx, [env_seg]
                je      @@ret
                mov     bx, offset sess + S_SIZE + S_SEG
                mov     al, NSESS-1
@@l:            cmp     cx, [bx]
                je      @@ret
                add     bx, S_SIZE
                dec     al
                jnz     @@l
                cmp     al, 1                   ; ZF = 0
@@ret:          pop     cx
                pop     bx
                pop     ax
                ret

; Console AL (2 a 4) fermee : libere tous les blocs de sa partition, y compris
; ceux des TSR qui y avaient ete charges
mem_reclaim:    push    ax
                mov     dl, al
                mov     ax, [first_mcb]
@@loop:         mov     es, ax
                mov     cl, es:[0]
                cmp     cl, 'M'
                je      @@ok
                cmp     cl, 'Z'
                jne     @@done
@@ok:           mov     bx, es:[1]
                test    bx, bx
                jz      @@next
                cmp     bx, [our_psp]           ; gare, ou a nous
                je      @@next
                call    in_region
                jnc     @@next
                mov     word ptr es:[1], 0
@@next:         cmp     byte ptr es:[0], 'Z'
                je      @@done
                mov     ax, es
                add     ax, es:[3]
                inc     ax
                jmp     @@loop
@@done:         pop     ax
                ret

; ES = segment du MCB, DL = console. CF = 1 si le bloc est dans sa partition
in_region:      push    ax
                push    bx
                push    cx
                mov     ax, es
                test    dl, dl
                jz      @@zero
                mov     al, dl
                call    sess_ptr
                mov     ax, es
                cmp     ax, [bx+S_RBEG]
                jb      @@out
                cmp     ax, [bx+S_REND]
                jae     @@out
@@in:           stc
                jmp     short @@ret
@@zero:         ; console 1 : tout ce qui n'est dans aucune autre partition
                mov     cl, 1
@@zl:           mov     al, cl
                call    sess_ptr
                mov     ax, es
                cmp     ax, [bx+S_RBEG]
                jb      @@zn
                cmp     ax, [bx+S_REND]
                jb      @@out
@@zn:           inc     cl
                cmp     cl, NSESS
                jb      @@zl
                jmp     @@in
@@out:          clc
@@ret:          pop     cx
                pop     bx
                pop     ax
                ret

; Appele (far) par MULTIDOS /Q, interruptions masquees : ferme les consoles
; 2 a 4 et rend toute la memoire qu'elles et MULTIDOS occupaient, sauf le
; programme residant et son environnement (liberes ensuite par MULTIDOS /Q)
unload_core:    push    ds
                push    es
                push    cs
                pop     ds
                mov     al, 1
@@rc:           call    mem_reclaim
                inc     al
                cmp     al, NSESS
                jb      @@rc
                mov     ax, [first_mcb]
@@loop:         mov     es, ax
                mov     cl, es:[0]
                cmp     cl, 'M'
                je      @@ok
                cmp     cl, 'Z'
                jne     @@done
@@ok:           mov     bx, es:[1]
                cmp     bx, [our_psp]
                jne     @@next
                mov     bx, es
                inc     bx
                cmp     bx, [our_psp]
                je      @@next
                cmp     bx, [env_seg]
                je      @@next
                mov     word ptr es:[1], 0
@@next:         cmp     byte ptr es:[0], 'Z'
                je      @@done
                mov     ax, es
                add     ax, es:[3]
                inc     ax
                jmp     @@loop
@@done:         pop     es
                pop     ds
                retf

; ------------------------------------------- demarrage d'une console -------
; On arrive ici par le "ret" de switch_now, sur la pile de la console,
; interruptions masquees, AX = numero de console.
session_start:  sti
                push    ax
                mov     dx, offset msg_banner
                mov     ah, 9
                int     21h
                pop     ax
                push    ax
                mov     dl, al
                add     dl, '1'
                mov     ah, 2
                int     21h
                ; PSP racine de la console (copie du PSP de MULTIDOS)
                pop     ax
                push    ax
                call    sess_ptr
                mov     dx, [bx+S_SEG]
                mov     si, dx
                add     si, PSPBLK
                mov     ah, 55h
                int     21h
                mov     bx, dx
                mov     ah, 50h
                int     21h
                ; lance COMMAND.COM
                push    cs
                pop     es
                mov     dx, offset comspec
                mov     bx, offset parmblk
                mov     ax, 4B00h
                int     21h
                mov     ax, cs
                mov     ds, ax
                mov     es, ax
                mov     dx, offset msg_end
                jnc     @@msg
                mov     dx, offset msg_noexec
@@msg:           mov     ah, 9
                int     21h
                ; rend les handles herites
                mov     bx, 4
@@close:         mov     ah, 3Eh
                int     21h
                dec     bx
                jns     @@close
                ; console morte : retour a la console 1
                pop     ax
                cli
                call    sess_ptr
                mov     byte ptr [bx+S_STATE], ST_DEAD
                mov     byte ptr [pending], 0
                sti
@@hang:          hlt
                jmp     @@hang

resident_end:

; =============================================================================
;  Installation et desinstallation (partie liberee apres l'installation
;  quand les sauvegardes sont en XMS)
; =============================================================================

install:        cld
                mov     dx, offset msg_hello
                call    print
                mov     ah, 30h
                int     21h
                mov     [dosmajor], al
                cmp     al, 3
                jae     @@v_ok
                mov     dx, offset msg_ver
                jmp     fail
@@v_ok:         call    parse_args
                cmp     byte ptr [opt_q], 0
                je      @@inst
                jmp     unload
@@inst:
                ; deja installe ?
                call    find_res
                jne     @@not_inst
                mov     dx, offset msg_already
                jmp     fail
@@not_inst:
                ; SDA
                push    ds
                mov     ax, 5D06h
                int     21h
                mov     ax, ds
                pop     ds
                jnc     @@sda_ok
                mov     dx, offset msg_sda
                jmp     fail
@@sda_ok:       mov     word ptr [sda_ptr], si
                mov     word ptr [sda_ptr+2], ax
                cmp     cx, dx                  ; full = max, min = min
                jae     @@sda_ord
                xchg    cx, dx
@@sda_ord:      mov     [sda_full], cx
                mov     [sda_min], dx
                cmp     cx, 4000h
                jbe     @@sda_sz
                mov     dx, offset msg_sda
                jmp     fail
@@sda_sz:
                ; MS-DOS 4-6 (et FreeDOS, qui l'imite) range le tampon de saisie
                ; de INT 21h/0Ah juste avant la SDA (DS:01FBh, SDA en DS:0320h),
                ; hors de la zone annoncee par 5D06h : on l'echange aussi
                cmp     word ptr [sda_ptr], 0320h
                jne     @@pre_ok
                mov     word ptr [sda_pre], 0320h-01FBh
@@pre_ok:       mov     ax, word ptr [sda_ptr]
                sub     ax, [sda_pre]
                mov     word ptr [sda_fptr], ax
                mov     ax, word ptr [sda_ptr+2]
                mov     word ptr [sda_fptr+2], ax
                mov     ax, [sda_full]
                add     ax, [sda_pre]
                mov     [sda_flen], ax
                ; liste des listes : premier MCB, CDS
                mov     ah, 52h
                int     21h
                mov     ax, es:[bx-2]
                mov     [first_mcb], ax
                mov     ax, es:[bx+16h]
                mov     word ptr [cds_ptr], ax
                mov     ax, es:[bx+18h]
                mov     word ptr [cds_ptr+2], ax
                mov     al, es:[bx+21h]         ; LASTDRIVE
                xor     ah, ah
                mov     cx, 58h
                cmp     byte ptr [dosmajor], 4
                jae     @@cds4
                mov     cx, 51h
@@cds4:         mul     cx
                mov     [cds_len], ax
                mov     [our_psp], cs
                mov     ax, ds:[2Ch]
                mov     [env_seg], ax
                call    find_comspec
                ; DOSKEY deja charge : il serait partage par toutes les consoles et
                ; melangerait leurs saisies. On refuse de s'installer.
                mov     ax, 4800h
                int     2Fh
                test    al, al
                jz      @@no_dk
                mov     dx, offset msg_doskey
                jmp     fail
@@no_dk:
                ; disposition d'un bloc de sauvegarde
                mov     ax, SCRSZ
                mov     [off_sda], ax
                add     ax, [sda_flen]
                mov     [off_cds], ax
                add     ax, [cds_len]
                mov     [off_ivt], ax
                add     ax, IVTSZ
                mov     [off_bda], ax
                add     ax, BDASZ+1
                and     ax, 0FFFEh              ; taille paire (XMS)
                mov     [blk_size], ax
                add     ax, 15
                mov     cl, 4
                shr     ax, cl
                mov     [blk_paras], ax

                ; sauvegardes en XMS si possible
                mov     ax, 4300h
                int     2Fh
                cmp     al, 80h
                jne     @@conv
                mov     ax, 4310h
                int     2Fh
                mov     word ptr [xms_entry], bx
                mov     word ptr [xms_entry+2], es
                mov     ax, [blk_size]
                mov     cx, NSESS+1
                mul     cx                      ; DX:AX = octets
                add     ax, 1023
                adc     dx, 0
                mov     cx, 10
@@kb:           shr     dx, 1
                rcr     ax, 1
                loop    @@kb
                mov     [xms_kb], ax
                mov     dx, ax
                mov     ah, 09h
                call    dword ptr [xms_entry]
                cmp     ax, 1
                jne     @@conv
                mov     [xms_handle], dx
                mov     byte ptr [use_xms], 1
                mov     ax, offset resident_end+15
                mov     cl, 4
                shr     ax, cl
                mov     [res_paras], ax
                mov     ax, offset prog_end+15  ; on garde tout jusqu'a la fin
                shr     ax, cl
                mov     [keep_paras], ax
                jmp     short @@shrink
@@conv:         ; sinon a la suite du programme
                mov     ax, offset prog_end+15
                mov     cl, 4
                shr     ax, cl
                mov     bx, cs
                add     ax, bx
                mov     [blk_base], ax
                mov     ax, [blk_paras]
                mov     cx, NSESS+1
                mul     cx
                add     ax, [blk_base]
                mov     bx, cs
                sub     ax, bx
                mov     [res_paras], ax
                mov     [keep_paras], ax

@@shrink:       push    cs
                pop     es
                mov     ah, 4Ah
                mov     bx, [keep_paras]
                int     21h
                jnc     @@shr_ok
                mov     dx, offset msg_mem
                jmp     fail_xms
@@shr_ok:
                ; strategie d'allocation actuelle (LH la modifie)
                mov     ax, 5800h
                int     21h
                mov     [old_strat], ax
                mov     ax, 5802h
                int     21h
                mov     [old_link], al
                ; les partitions vont en memoire conventionnelle
                mov     ax, 5803h
                xor     bx, bx                  ; memoire superieure detachee
                int     21h
                mov     ax, 5801h
                xor     bx, bx                  ; premier bloc libre, en bas
                int     21h

                ; taille des partitions
                mov     ah, 48h
                mov     bx, 0FFFFh
                int     21h                     ; BX = plus grand bloc libre
                mov     [free_max], bx
                mov     ax, [part_arg]
                test    ax, ax
                jnz     @@have_p
                mov     ax, bx
                xor     dx, dx
                mov     cx, NSESS
                div     cx
                sub     ax, 1                   ; place pour le MCB
@@have_p:       mov     [part_paras], ax
                ; il doit rester au moins 64 Ko pour la console 1
                inc     ax
                mov     cx, NSESS-1
                mul     cx
                jc      @@toobig
                add     ax, 1000h
                jc      @@toobig
                cmp     ax, [free_max]
                jbe     @@p_ok
@@toobig:       mov     dx, offset msg_part
                jmp     fail_strat
@@p_ok:
                ; allocation des partitions 2..NSESS
                mov     dl, 1
@@alloc:        push    dx
                mov     ah, 48h
                mov     bx, [part_paras]
                int     21h
                pop     dx
                jnc     @@a_ok
                mov     dx, offset msg_mem
                jmp     fail_strat
@@a_ok:         push    ax
                mov     al, dl
                call    sess_ptr
                pop     ax
                dec     ax
                mov     [bx+S_RBEG], ax
                inc     ax
                add     ax, [part_paras]
                mov     [bx+S_REND], ax
                inc     dl
                cmp     dl, NSESS
                jb      @@alloc

                ; PSP racine + pile de chaque console : en memoire superieure
                ; si possible
                mov     ax, 5803h
                mov     bx, 1
                int     21h
                mov     ax, 5801h
                mov     bx, 80h                 ; d'abord en haut, sinon en bas
                int     21h
                mov     dl, 1
@@palloc:       push    dx
                mov     ah, 48h
                mov     bx, PSPBLK
                int     21h
                pop     dx
                jnc     @@pa_ok
                mov     dx, offset msg_mem
                jmp     fail_strat
@@pa_ok:        push    ax
                mov     al, dl
                call    sess_ptr
                pop     ax
                mov     [bx+S_SEG], ax
                inc     dl
                cmp     dl, NSESS
                jb      @@palloc
                call    restore_strat

                ; segments dans le bloc de parametres d'EXEC
                mov     [parmblk+4], cs
                mov     [parmblk+8], cs
                mov     [parmblk+12], cs

                ; instantane "DOS propre" : SDA (zone complete), CDS
                mov     al, NSESS
                mov     dh, X_SAVE
                les     di, [sda_fptr]
                mov     cx, [sda_flen]
                mov     si, [off_sda]
                call    xfer
                les     di, [cds_ptr]
                mov     cx, [cds_len]
                mov     si, [off_cds]
                call    xfer

                ; detournement des interruptions
                mov     si, offset vec_tab
@@hk:           mov     al, [si]
                cmp     al, 0FFh
                je      @@hk_done
                mov     di, [si+1]
                mov     dx, [si+3]
                call    hook
                add     si, 5
                jmp     @@hk
@@hk_done:
                ; instantane des vecteurs, avec nos INT 23h/24h : on les installe
                ; un instant, on copie la table, puis on remet les anciens
                xor     ax, ax
                mov     es, ax
                cli
                push    word ptr es:[23h*4]
                push    word ptr es:[23h*4+2]
                push    word ptr es:[24h*4]
                push    word ptr es:[24h*4+2]
                mov     word ptr es:[23h*4], offset new23
                mov     es:[23h*4+2], cs
                mov     word ptr es:[24h*4], offset new24
                mov     es:[24h*4+2], cs
                mov     al, NSESS
                mov     dh, X_SAVE
                xor     di, di
                mov     cx, IVTSZ
                mov     si, [off_ivt]
                call    xfer
                pop     word ptr es:[24h*4+2]
                pop     word ptr es:[24h*4]
                pop     word ptr es:[23h*4+2]
                pop     word ptr es:[23h*4]
                sti

                mov     byte ptr [sess+S_STATE], ST_RUN ; console 1 = celle-ci

                ; message
                mov     dx, offset msg_ok1
                call    print
                mov     ax, [part_paras]
                mov     cl, 6
                shr     ax, cl
                call    print_dec
                mov     dx, offset msg_ok2
                call    print
                mov     ax, [res_paras]
                add     ax, 63
                mov     cl, 6
                shr     ax, cl
                call    print_dec
                mov     dx, offset msg_ok3
                call    print
                cmp     byte ptr [use_xms], 0
                je      @@m_conv
                mov     dx, offset msg_xms1
                call    print
                mov     ax, [xms_kb]
                call    print_dec
                mov     dx, offset msg_xms2
                call    print
                jmp     short @@m_end
@@m_conv:       mov     dx, offset msg_conv
                call    print
@@m_end:
                mov     dx, [res_paras]
                mov     ax, 3100h
                int     21h

fail_strat:     push    dx
                call    restore_strat
                pop     dx
fail_xms:       cmp     byte ptr [use_xms], 0
                je      fail
                push    dx
                mov     dx, [xms_handle]
                mov     ah, 0Ah
                call    dword ptr [xms_entry]
                pop     dx
fail:           call    print
                mov     ax, 4C01h
                int     21h

restore_strat:  mov     ax, 5801h
                mov     bx, [old_strat]
                int     21h
                mov     ax, 5803h
                mov     bl, [old_link]
                xor     bh, bh
                int     21h
                ret

; ZF = 1 si une copie de MULTIDOS de cette version est residente ; ES = son
; segment (d'apres le vecteur INT 09h)
find_res:       mov     ax, 3509h
                int     21h
                mov     di, offset sig
                mov     si, offset sig
                mov     cx, 11                  ; 'MULTIDOS' + version
                repe    cmpsb
                ret

; ----------------------------------------------------------- MULTIDOS /Q ---
unload:         call    find_res
                je      @@found
                mov     dx, offset msg_notinst
                jmp     fail
@@found:        mov     [res_seg], es
                cmp     byte ptr es:[cur], 0
                je      @@c1
                mov     dx, offset msg_notc1
                jmp     fail
@@c1:           ; nos vecteurs doivent etre les derniers installes
                mov     si, offset vec_tab
@@vc:           mov     al, [si]
                cmp     al, 0FFh
                je      @@vc_ok
                mov     ah, 35h
                int     21h
                mov     ax, es
                cmp     ax, [res_seg]
                jne     @@hooked
                cmp     bx, [si+3]
                jne     @@hooked
                add     si, 5
                jmp     @@vc
@@hooked:       mov     dx, offset msg_hooked
                jmp     fail
@@vc_ok:        ; blocs PSP racine des consoles 2 a 4 (souvent en memoire superieure)
                mov     bx, offset sess + S_SIZE + S_SEG
                mov     cx, NSESS-1
@@fp:           mov     es, [res_seg]
                mov     ax, es:[bx]
                mov     es, ax
                mov     ah, 49h
                int     21h
                add     bx, S_SIZE
                loop    @@fp
                mov     es, [res_seg]
                cli
                mov     byte ptr es:[in_switch], 1      ; plus de bascule
                mov     byte ptr es:[pending], 0FFh
                mov     word ptr [far_ptr], offset unload_core
                mov     word ptr [far_ptr+2], es
                call    dword ptr [far_ptr]
                ; anciens vecteurs
                mov     si, offset vec_tab
@@rv:           mov     al, [si]
                cmp     al, 0FFh
                je      @@rv_done
                mov     bx, [si+1]              ; adresse de oldN (meme
                mov     es, [res_seg]           ; position dans la copie residente)
                push    ds
                lds     dx, es:[bx]
                mov     ah, 25h
                int     21h
                pop     ds
                add     si, 5
                jmp     @@rv
@@rv_done:      ; XMS
                mov     es, [res_seg]
                cmp     byte ptr es:[use_xms], 0
                je      @@noxms
                mov     ax, word ptr es:[xms_entry]
                mov     word ptr [far_ptr], ax
                mov     ax, word ptr es:[xms_entry+2]
                mov     word ptr [far_ptr+2], ax
                mov     dx, es:[xms_handle]
                mov     ah, 0Ah
                call    dword ptr [far_ptr]
@@noxms:        ; environnement et programme residant
                mov     es, [res_seg]
                mov     ax, es:[env_seg]
                mov     es, ax
                mov     ah, 49h
                int     21h
                mov     es, [res_seg]
                mov     ah, 49h
                int     21h
                sti
                mov     dx, offset msg_unloaded
                call    print
                mov     ax, 4C00h
                int     21h

hook:           push    ax
                mov     ah, 35h
                int     21h
                mov     [di], bx
                mov     [di+2], es
                pop     ax
                mov     ah, 25h
                int     21h
                ret

print:          mov     ah, 9
                int     21h
                ret

print_dec:      xor     cx, cx
                mov     bx, 10
@@d1:            xor     dx, dx
                div     bx
                push    dx
                inc     cx
                test    ax, ax
                jnz     @@d1
@@d2:            pop     dx
                add     dl, '0'
                mov     ah, 2
                int     21h
                loop    @@d2
                ret

; Cherche COMSPEC= dans notre environnement
find_comspec:   push    ds
                mov     ds, [env_seg]
                xor     si, si
@@var:           cmp     byte ptr [si], 0
                je      @@none
                mov     di, offset str_comspec
                mov     cx, 8
                push    si
@@cmp:           mov     al, [si]
                cmp     al, cs:[di]
                jne     @@skip
                inc     si
                inc     di
                loop    @@cmp
                pop     ax                      ; trouve
                mov     di, offset comspec
                mov     cx, 79
@@copy:          lodsb
                mov     cs:[di], al
                inc     di
                test    al, al
                jz      @@done
                loop    @@copy
                mov     byte ptr cs:[di], 0
                jmp     @@done
@@skip:          pop     si
@@adv:           lodsb
                test    al, al
                jnz     @@adv
                jmp     @@var
@@none:          pop     ds
                push    ds
                push    cs
                pop     es
                mov     si, offset str_defcom
                mov     di, offset comspec
                mov     cx, str_defcom_len
                rep     movsb
@@done:          pop     ds
                ret

; Arguments : /Q (desinstaller) et taille de partition en Ko
parse_args:     mov     si, 81h
                xor     ax, ax
@@sp:           mov     bl, [si]
                inc     si
                cmp     bl, ' '
                je      @@sp
                cmp     bl, 9
                je      @@sp
                cmp     bl, '/'
                jne     @@dig
                mov     bl, [si]
                and     bl, 0DFh                ; majuscule
                cmp     bl, 'Q'
                jne     @@ret
                mov     byte ptr [opt_q], 1
                ret
@@dig:          cmp     bl, '0'
                jb      @@end
                cmp     bl, '9'
                ja      @@end
                mov     cx, 10
                mul     cx
                sub     bl, '0'
                xor     bh, bh
                add     ax, bx
                mov     bl, [si]
                inc     si
                jmp     @@dig
@@end:          test    ax, ax
                jz      @@ret
                cmp     ax, 576
                ja      @@ret
                mov     cl, 6                   ; Ko -> paragraphes
                shl     ax, cl
                mov     [part_arg], ax
@@ret:          ret

; vecteur, adresse de l'ancien vecteur, nouveau gestionnaire
vec_tab         db      08h
                dw      old8, int8
                db      09h
                dw      old9, int9
                db      10h
                dw      old10, int10
                db      13h
                dw      old13, int13
                db      28h
                dw      old28, int28
                db      0FFh

dosmajor        db      0
opt_q           db      0
res_paras       dw      0
keep_paras      dw      0
free_max        dw      0
part_paras      dw      0
part_arg        dw      0
xms_kb          dw      0
old_strat       dw      0
old_link        db      0
res_seg         dw      0
far_ptr         dd      0
str_comspec     db      'COMSPEC='
str_defcom      db      'C:\COMMAND.COM',0
str_defcom_len  equ     $-str_defcom

msg_hello       db      'MultiDOS 0.2 - consoles multiples (Ctrl+Alt+F1..F4)',13,10,'$'
msg_ver         db      'DOS 3.0 ou plus requis.',13,10,'$'
msg_already     db      'MultiDOS est d',82h,'j',85h,' install',82h,'.',13,10,'$'
msg_sda         db      'Zone SDA de DOS introuvable ou trop grande.',13,10,'$'
msg_mem         db      'M',82h,'moire insuffisante.',13,10,'$'
msg_part        db      'Partitions trop grandes pour la m',82h,'moire libre.',13,10,'$'
msg_doskey      db      'DOSKEY est d',82h,'j',85h,' charg',82h,' : il serait partag',82h,' par toutes les consoles',13,10
                db      'et m',82h,'langerait leurs saisies. Lancez MULTIDOS avant DOSKEY',13,10
                db      '(dans AUTOEXEC.BAT), puis DOSKEY dans chaque console.',13,10,'$'
msg_ok1         db      'Install',82h,'. Consoles 2 ',85h,' 4 : $'
msg_ok2         db      ' Ko chacune. R',82h,'sident : $'
msg_ok3         db      ' Ko.',13,10,'$'
msg_xms1        db      'Sauvegardes des consoles en XMS ($'
msg_xms2        db      ' Ko).',13,10,'$'
msg_conv        db      'Pas de XMS : sauvegardes en m',82h,'moire conventionnelle.',13,10,'$'
msg_notinst     db      'MultiDOS 0.2 n''est pas install',82h,'.',13,10,'$'
msg_notc1       db      'Lancez MULTIDOS /Q depuis la console 1 (Ctrl+Alt+F1).',13,10,'$'
msg_hooked      db      'Impossible : un programme charg',82h,' apr',8Ah,'s MultiDOS a d',82h,'tourn',82h,13,10
                db      'les m',88h,'mes interruptions. D',82h,'chargez-le d',27h,'abord.',13,10,'$'
msg_unloaded    db      'MultiDOS d',82h,'sinstall',82h,'. Les consoles 2 ',85h,' 4 sont ferm',82h,'es.',13,10,'$'

prog_end:
        end     start
