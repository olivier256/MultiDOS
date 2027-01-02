; =============================================================================
;  MULTIDOS.COM - consoles multiples pour MS-DOS (piste 1 : mode reel, sans V86)
;
;  v0.3 : bascule entre 4 consoles avec Ctrl+Alt+F1..F4.
;         Une seule console s'execute a la fois ; les autres sont gelees.
;         Chaque console dispose de TOUTE la memoire conventionnelle libre :
;         a chaque bascule, cette zone est echangee avec la memoire XMS.
;         Resident d'environ 6 Ko, chargeable en memoire superieure (LH).
;         MULTIDOS /Q desinstalle.
;
;  Principe : un seul noyau DOS, dont l'etat "par instance" est echange
;  a chaque bascule :
;    - SDA (Swappable Data Area, INT 21h/5D06h) : PSP courant, DTA, InDOS,
;      piles internes de DOS... (plus le tampon de saisie de INT 21h/0Ah)
;    - CDS (Current Directory Structure) : repertoire courant de chaque lecteur
;    - table des vecteurs d'interruption (0000:0000, 1 Ko)
;    - zone BIOS video (0040:0049) et memoire ecran texte
;    - la "zone des consoles" : la memoire conventionnelle libre au moment de
;      l'installation (en haut de la memoire), chaine des MCB comprise.
;
;  Assemblage (Microsoft Macro Assembler 6.00) : ml /c multidos.asm
;                                  link /tiny multidos.obj,multidos.com;
; =============================================================================

        .model  tiny
        .code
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
S_SEG           equ     6               ; PSP racine + pile (consoles 2-4)
S_SIZE          equ     8

; Organisation du handle XMS :
;   - un bloc d'etat par console, plus l'instantane "DOS propre" (numero
;     NSESS) : +0 ecran, +off_sda, +off_cds, +off_ivt, +off_bda
;   - puis une copie de la zone des consoles par console (reg_base + k*taille)

; sens d'un transfert
X_SAVE          equ     0               ; memoire vive -> sauvegarde
X_LOAD          equ     1               ; sauvegarde -> memoire vive

start:          jmp     install

sig             db      'MULTIDOS'      ; signature (detection double installation)
ver_str         db      '0.3'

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
our_psp         dw      0
env_seg         dw      0

off_sda         dw      0
off_cds         dw      0
off_ivt         dw      0
off_bda         dw      0
blk_size        dw      0               ; taille d'un bloc d'etat (octets)

reg_seg         dw      0               ; zone des consoles : premier MCB
reg_paras       dw      0               ; taille en paragraphes
reg_bytes       dd      0               ; taille en octets
reg_base        dd      0               ; position des copies dans le handle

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
cmdtail         db      18, " /K C:\MULTI.BAT ", '2', 0Dh  ; execute C:\MULTI.BAT au demarrage (COMMAND /K), numero de console en %1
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
istack          dw      512 dup (0)     ; pile interne (des IRQ peuvent s'y
istack_top:     ; empiler pendant les copies XMS)

; PSP racine + pile des consoles 2 a 4 (alignes sur un paragraphe a
; l'installation)
root_area       db      (NSESS-1)*PSPBLK*16+16 dup (0)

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
                jne     scr_seg_ok
                mov     ax, 0B000h
scr_seg_ok:     ret

; Transfert entre la memoire vive et le bloc d'etat d'une console, en XMS.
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
                jcxz    xfer_none
                mov     bl, dh                  ; BL = sens
                xor     ah, ah
                mul     word ptr [blk_size]
                add     ax, si
                adc     dx, 0                   ; DX:AX = position dans le handle
                cmp     bl, X_SAVE
                jne     xfer_load
                inc     cx                      ; XMS : longueur paire ; lire un
                and     cx, 0FFFEh              ; octet de trop est sans danger
                mov     word ptr [mv_len], cx
                mov     word ptr [mv_len+2], 0
                mov     word ptr [mv_src_h], 0
                mov     word ptr [mv_src_off], di
                mov     word ptr [mv_src_off+2], es
                mov     bx, [xms_handle]
                mov     [mv_dst_h], bx
                mov     word ptr [mv_dst_off], ax
                mov     word ptr [mv_dst_off+2], dx
                call    xms_move
xfer_none:      jmp     xfer_ret
xfer_load:      mov     bx, cx                  ; longueur demandee
                and     cx, 0FFFEh              ; partie paire, copiee directement
                jcxz    xfer_tail
                mov     word ptr [mv_len], cx
                mov     word ptr [mv_len+2], 0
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
xfer_tail:      test    bl, 1                   ; longueur impaire : dernier octet
                jz      xfer_ret
                add     ax, cx
                adc     dx, 0
                mov     word ptr [mv_len], 2
                mov     word ptr [mv_len+2], 0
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
xfer_ret:       pop     es
                pop     di
                pop     si
                pop     dx
                pop     cx
                pop     bx
                pop     ax
                ret

; Echange de la zone des consoles : AL = console, DH = sens (DS = CS)
reg_xfer:       push    ax
                push    bx
                push    cx
                push    dx
                mov     cl, dh
                xor     ah, ah
                mul     word ptr [reg_paras]    ; DX:AX = k * paragraphes
                mov     ch, 4
reg_xfer_x16:   shl     ax, 1                   ; * 16 -> octets
                rcl     dx, 1
                dec     ch
                jnz     reg_xfer_x16
                add     ax, word ptr [reg_base]
                adc     dx, word ptr [reg_base+2]
                mov     bx, word ptr [reg_bytes]
                mov     word ptr [mv_len], bx
                mov     bx, word ptr [reg_bytes+2]
                mov     word ptr [mv_len+2], bx
                mov     bx, [xms_handle]
                cmp     cl, X_SAVE
                jne     reg_xfer_load
                mov     word ptr [mv_src_h], 0
                mov     word ptr [mv_src_off], 0
                mov     cx, [reg_seg]
                mov     word ptr [mv_src_off+2], cx
                mov     [mv_dst_h], bx
                mov     word ptr [mv_dst_off], ax
                mov     word ptr [mv_dst_off+2], dx
                jmp     short reg_xfer_go
reg_xfer_load:  mov     [mv_src_h], bx
                mov     word ptr [mv_src_off], ax
                mov     word ptr [mv_src_off+2], dx
                mov     word ptr [mv_dst_h], 0
                mov     word ptr [mv_dst_off], 0
                mov     cx, [reg_seg]
                mov     word ptr [mv_dst_off+2], cx
reg_xfer_go:    call    xms_move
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
                jb      int9_chain
                cmp     al, 3Bh+NSESS-1
                ja      int9_chain
                push    ds
                push    ax
                xor     ax, ax
                mov     ds, ax
                mov     al, ds:[417h]              ; etat des touches de controle
                and     al, 0Ch                 ; Ctrl (04h) + Alt (08h)
                cmp     al, 0Ch
                pop     ax
                pop     ds
                jne     int9_chain
                sub     al, 3Bh
                cmp     al, cs:[cur]
                je      int9_eat
                mov     cs:[pending], al
int9_eat:       in      al, 61h                 ; acquitte le clavier (XT)
                mov     ah, al
                or      al, 80h
                out     61h, al
                mov     al, ah
                out     61h, al
                mov     al, 20h                 ; fin d'interruption
                out     20h, al
                pop     ax
                iret
int9_chain:     pop     ax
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
                je      int8_ret
                cmp     byte ptr cs:[in_switch], 0
                jne     int8_ret
                push    ax
                push    ds
                push    si
                lds     si, cs:[sda_ptr]
                cmp     word ptr [si], 0            ; ErrorMode et InDOS a zero
                jne     int8_no
                cmp     byte ptr cs:[busy], 0
                jne     int8_no
                mov     al, 0Bh                 ; lit l'ISR du PIC maitre
                out     20h, al
                in      al, 20h
                mov     ah, al
                mov     al, 0Ah                 ; remet le PIC en lecture IRR
                out     20h, al
                test    ah, ah                  ; autre IRQ en cours ?
                jnz     int8_no
                pop     si
                pop     ds
                pop     ax
                call    switch_now
                iret
int8_no:        pop     si
                pop     ds
                pop     ax
int8_ret:       iret

; Attente DOS (INT 28h) : DOS attend une touche, InDOS vaut 1 ; on peut
; basculer en echangeant toute la SDA (piles internes comprises)
int28:          pushf
                call    dword ptr cs:[old28]
                cmp     byte ptr cs:[pending], 0FFh
                je      int28_ret
                cmp     byte ptr cs:[in_switch], 0
                jne     int28_ret
                push    ax
                push    ds
                push    si
                lds     si, cs:[sda_ptr]
                cmp     byte ptr [si], 0            ; ErrorMode
                jne     int28_no
                cmp     byte ptr [si+1], 1          ; InDOS <= 1
                ja      int28_no
                cmp     byte ptr cs:[busy], 0
                jne     int28_no
                pop     si
                pop     ds
                pop     ax
                call    switch_now
                iret
int28_no:       pop     si
                pop     ds
                pop     ax
int28_ret:      iret

; Pour les nouvelles consoles, tant que COMMAND.COM n'a pas installe les siens
new23:          iret
new24:          mov     al, 3                   ; echec
                iret

; ------------------------------------------------------ la bascule ---------
; Appelee (near) depuis int8/int28, interruptions masquees.
; Sauve tous les registres sur la pile de la console courante, echange le
; contexte, puis repart sur la pile de la console cible.
;
; Pendant les copies XMS, le gestionnaire XMS peut reautoriser les
; interruptions : on installe donc d'abord la table de vecteurs "propre"
; (sans aucun gestionnaire situe dans la zone des consoles) avant de toucher
; a cette zone, et on ne remet celle de la cible qu'a la fin.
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
                je      switch_now_same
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
                jne     switch_now_save
                mov     byte ptr [bx+S_STATE], ST_FREE
                call    ivt_clean               ; sa zone est simplement oubliee
                jmp     short switch_now_saved
switch_now_save: call    save_ctx
switch_now_saved: mov     al, [target]
                call    sess_ptr
                cmp     byte ptr [bx+S_STATE], ST_FREE
                jne     switch_now_restore
                call    init_ctx
                jmp     short switch_now_go
switch_now_restore: call    restore_ctx
switch_now_go:  mov     al, [target]
                mov     [cur], al
                call    sess_ptr
                mov     ss, [bx+S_SS]
                mov     sp, [bx+S_SP]
switch_now_same: mov     byte ptr [in_switch], 0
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
                je      save_ctx_min
                mov     byte ptr [bx+S_FULL], 1
                les     di, [sda_fptr]
                mov     cx, [sda_flen]
                mov     si, [off_sda]
                jmp     short save_ctx_sda
save_ctx_min:   mov     cx, [sda_min]
                mov     si, [off_sda]
                add     si, [sda_pre]
save_ctx_sda:   call    xfer
                call    ctx_common
                push    ax
                call    scr_seg
                mov     es, ax
                pop     ax
                xor     di, di
                xor     si, si
                mov     cx, SCRSZ
                call    xfer
                call    ivt_clean
                call    reg_xfer                ; DH = X_SAVE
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

; Installe la table de vecteurs de l'instantane propre
ivt_clean:      push    ax
                push    dx
                mov     al, NSESS
                mov     dh, X_LOAD
                xor     di, di
                mov     es, di
                mov     cx, IVTSZ
                mov     si, [off_ivt]
                call    xfer
                pop     dx
                pop     ax
                ret

; Restauration de la console AL (BX = son entree, DS = CS)
restore_ctx:    mov     dh, X_LOAD
                call    reg_xfer                ; d'abord sa memoire
                cmp     byte ptr [bx+S_FULL], 0
                je      restore_ctx_min
                les     di, [sda_fptr]
                mov     cx, [sda_flen]
                mov     si, [off_sda]
                jmp     short restore_ctx_sda
restore_ctx_min: les     di, [sda_ptr]
                mov     cx, [sda_min]
                mov     si, [off_sda]
                add     si, [sda_pre]
restore_ctx_sda: call    xfer
                call    ctx_common              ; dont ses vecteurs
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

; Nouvelle console AL : zone memoire vide, etat DOS propre, ecran vide,
; pile de demarrage (BX = son entree, DS = CS)
init_ctx:       push    ax
                ; un seul bloc libre dans toute la zone ; son type ('M' ou 'Z')
                ; est celui du dernier bloc de la chaine actuelle, qui reflete
                ; le chainage ou non de la memoire superieure
                call    last_type
                mov     es, [reg_seg]
                xor     di, di
                stosb
                xor     ax, ax
                stosw                           ; proprietaire : libre
                mov     ax, [reg_paras]
                dec     ax
                stosw                           ; taille
                xor     ax, ax
                mov     cx, 11
                rep     stosb
                ; etat DOS propre
                mov     al, NSESS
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
                call    ivt_clean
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

; AL = type du dernier MCB de la zone des consoles, d'apres la chaine en place
last_type:      push    bx
                push    cx
                push    es
                mov     bx, [reg_seg]
                mov     cx, [reg_paras]
                add     cx, bx                  ; CX = fin de la zone
last_type_l:    mov     es, bx
                mov     al, es:[0]
                cmp     al, 'Z'
                je      last_type_ret
                cmp     al, 'M'
                jne     last_type_def                   ; chaine abimee
                add     bx, es:[3]
                inc     bx
                cmp     bx, cx
                jb      last_type_l
                jmp     short last_type_ret             ; dernier bloc de la zone : 'M'
last_type_def:  mov     al, 'Z'
last_type_ret:  pop     es
                pop     cx
                pop     bx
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
                ; retour a la ligne apres le numero de console
                mov     dl, 13
                mov     ah, 2
                int     21h
                mov     dl, 10
                mov     ah, 2
                int     21h
                ; PSP racine de la console (copie du PSP de MULTIDOS)
                pop     ax
                push    ax
                call    sess_ptr
                mov     dx, [bx+S_SEG]
                mov     si, dx
                add     si, PSPBLK              ; taille annoncee du bloc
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
                ; numero de la console dans la queue : MULTI.BAT le lit en %1
                pop     ax
                push    ax
                add     al, '1'
                mov     [cmdtail+18], al
                mov     ax, 4B00h
                int     21h
                mov     ax, cs
                mov     ds, ax
                mov     es, ax
                mov     dx, offset msg_end
                jnc     session_start_msg
                mov     dx, offset msg_noexec
session_start_msg: mov     ah, 9
                int     21h
                ; rend les handles herites
                mov     bx, 4
session_start_close: mov     ah, 3Eh
                int     21h
                dec     bx
                jns     session_start_close
                ; console morte : retour a la console 1
                pop     ax
                cli
                call    sess_ptr
                mov     byte ptr [bx+S_STATE], ST_DEAD
                mov     byte ptr [pending], 0
                sti
session_start_hang: hlt
                jmp     session_start_hang

resident_end:

; =============================================================================
;  Installation et desinstallation (partie liberee apres l'installation)
; =============================================================================

install:        cld
                mov     dx, offset msg_hello
                call    print
                mov     ah, 30h
                int     21h
                mov     [dosmajor], al
                cmp     al, 3
                jae     install_v_ok
                mov     dx, offset msg_ver
                jmp     fail
install_v_ok:   call    parse_args
                cmp     byte ptr [opt_q], 0
                je      install_inst
                jmp     unload
install_inst:
                ; deja installe ?
                call    find_res
                jne     install_not_inst
                mov     dx, offset msg_already
                jmp     fail
install_not_inst:
                ; SDA
                push    ds
                mov     ax, 5D06h
                int     21h
                mov     ax, ds
                pop     ds
                jnc     install_sda_ok
                mov     dx, offset msg_sda
                jmp     fail
install_sda_ok: mov     word ptr [sda_ptr], si
                mov     word ptr [sda_ptr+2], ax
                cmp     cx, dx                  ; full = max, min = min
                jae     install_sda_ord
                xchg    cx, dx
install_sda_ord: mov     [sda_full], cx
                mov     [sda_min], dx
                cmp     cx, 4000h
                jbe     install_sda_sz
                mov     dx, offset msg_sda
                jmp     fail
install_sda_sz:
                ; MS-DOS 4-6 (et FreeDOS, qui l'imite) range le tampon de saisie
                ; de INT 21h/0Ah juste avant la SDA (DS:01FBh, SDA en DS:0320h),
                ; hors de la zone annoncee par 5D06h : on l'echange aussi
                cmp     word ptr [sda_ptr], 0320h
                jne     install_pre_ok
                mov     word ptr [sda_pre], 0320h-01FBh
install_pre_ok: mov     ax, word ptr [sda_ptr]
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
                jae     install_cds4
                mov     cx, 51h
install_cds4:   mul     cx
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
                jz      install_no_dk
                mov     dx, offset msg_doskey
                jmp     fail
install_no_dk:
                ; XMS obligatoire
                mov     ax, 4300h
                int     2Fh
                cmp     al, 80h
                je      install_xms_ok
                mov     dx, offset msg_noxms
                jmp     fail
install_xms_ok: mov     ax, 4310h
                int     2Fh
                mov     word ptr [xms_entry], bx
                mov     word ptr [xms_entry+2], es

                ; disposition d'un bloc d'etat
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

                ; partie residente et PSP racines des consoles 2 a 4
                mov     ax, offset resident_end+15
                mov     cl, 4
                shr     ax, cl
                mov     [res_paras], ax
                mov     ax, offset root_area+15
                shr     ax, cl
                mov     bx, cs
                add     ax, bx                  ; AX = premier bloc aligne
                mov     bx, offset sess + S_SIZE + S_SEG
                mov     cx, NSESS-1
install_root:   mov     [bx], ax
                add     ax, PSPBLK
                add     bx, S_SIZE
                loop    install_root

                ; zone des consoles : le dernier bloc de la memoire conventionnelle
                call    find_region
                jnc     install_reg_ok
                mov     dx, offset msg_region
                jmp     fail
install_reg_ok: mov     ax, [reg_paras]
                xor     dx, dx
                mov     cx, 4
install_rb:     shl     ax, 1
                rcl     dx, 1
                loop    install_rb
                mov     word ptr [reg_bytes], ax
                mov     word ptr [reg_bytes+2], dx

                ; taille du handle XMS
                mov     ax, [blk_size]
                mov     cx, NSESS+1
                mul     cx                      ; DX:AX = blocs d'etat
                mov     word ptr [reg_base], ax
                mov     word ptr [reg_base+2], dx
                add     ax, 1023
                adc     dx, 0
                mov     cx, 10
install_kb1:    shr     dx, 1
                rcr     ax, 1
                loop    install_kb1
                mov     [xms_kb], ax
                mov     ax, [reg_paras]
                mov     cx, NSESS
                mul     cx                      ; DX:AX = paragraphes des zones
                add     ax, 63
                adc     dx, 0
                mov     cx, 6
install_kb2:    shr     dx, 1
                rcr     ax, 1
                loop    install_kb2
                add     [xms_kb], ax
                mov     dx, [xms_kb]
                mov     ah, 09h
                call    dword ptr [xms_entry]
                cmp     ax, 1
                je      install_alloc_ok
                mov     dx, offset msg_xmsfull
                jmp     fail
install_alloc_ok: mov     [xms_handle], dx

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
install_hk:     mov     al, [si]
                cmp     al, 0FFh
                je      install_hk_done
                mov     di, [si+1]
                mov     dx, [si+3]
                call    hook
                add     si, 5
                jmp     install_hk
install_hk_done:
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
                mov     ax, [reg_paras]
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
                mov     ax, [xms_kb]
                call    print_dec
                mov     dx, offset msg_ok4
                call    print

                mov     dx, [res_paras]
                mov     ax, 3100h
                int     21h

fail:           call    print
                mov     ax, 4C01h
                int     21h

; Zone des consoles = le dernier bloc de la memoire conventionnelle (celui qui
; va jusqu'au sommet). Le sommet vient du BIOS (INT 12h) : souvent 640 Ko, mais
; 639 ou 638 Ko quand le BIOS garde une zone de donnees etendue (EBDA).
;  - MULTIDOS charge en bas : c'est notre propre bloc ; la zone commence juste
;    apres la partie residente.
;  - MULTIDOS charge en haut (LH) : ce bloc doit etre libre.
; CF = 1 si impossible.
find_region:    int     12h                     ; AX = Ko de memoire conventionnelle
                mov     cl, 6
                shl     ax, cl                  ; -> segment du sommet
                dec     ax                      ; le MCB de liaison vers la memoire
                mov     [conv_top], ax          ; superieure est juste en dessous
                mov     ax, [first_mcb]
find_region_l:  mov     es, ax
                mov     bl, es:[0]
                cmp     bl, 'M'
                je      find_region_ok
                cmp     bl, 'Z'
                jne     find_region_bad
find_region_ok: mov     dx, ax
                add     dx, es:[3]
                inc     dx                      ; DX = bloc suivant
                cmp     dx, [conv_top]
                jae     find_region_last
                cmp     bl, 'Z'
                je      find_region_bad
                mov     ax, dx
                jmp     find_region_l
find_region_last: ; ES = dernier bloc bas, de AX a DX
                mov     bx, es:[1]
                mov     cx, cs
                cmp     bx, cx
                jne     find_region_notus
                mov     ax, cx                  ; notre bloc : la zone commence
                add     ax, [res_paras]         ; apres la partie residente
                jmp     short find_region_set
find_region_notus: test    bx, bx
                jnz     find_region_bad                   ; occupe par un autre programme
find_region_set: mov     [reg_seg], ax
                sub     dx, ax
                mov     [reg_paras], dx
                cmp     dx, 1000h               ; au moins 64 Ko
                jb      find_region_bad
                clc
                ret
find_region_bad: stc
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
                je      unload_found
                mov     dx, offset msg_notinst
                jmp     fail
unload_found:   mov     [res_seg], es
                cmp     byte ptr es:[cur], 0
                je      unload_c1
                mov     dx, offset msg_notc1
                jmp     fail
unload_c1:      ; nos vecteurs doivent etre les derniers installes
                mov     si, offset vec_tab
unload_vc:      mov     al, [si]
                cmp     al, 0FFh
                je      unload_vc_ok
                mov     ah, 35h
                int     21h
                mov     ax, es
                cmp     ax, [res_seg]
                jne     unload_hooked
                cmp     bx, [si+3]
                jne     unload_hooked
                add     si, 5
                jmp     unload_vc
unload_hooked:  mov     dx, offset msg_hooked
                jmp     fail
unload_vc_ok:   mov     es, [res_seg]
                cli
                mov     byte ptr es:[in_switch], 1      ; plus de bascule
                mov     byte ptr es:[pending], 0FFh
                ; anciens vecteurs
                mov     si, offset vec_tab
unload_rv:      mov     al, [si]
                cmp     al, 0FFh
                je      unload_rv_done
                mov     bx, [si+1]              ; adresse de oldN (meme
                mov     es, [res_seg]           ; position dans la copie residente)
                push    ds
                lds     dx, es:[bx]
                mov     ah, 25h
                int     21h
                pop     ds
                add     si, 5
                jmp     unload_rv
unload_rv_done: ; XMS : les consoles 2 a 4 disparaissent avec leur sauvegarde
                mov     es, [res_seg]
                mov     ax, word ptr es:[xms_entry]
                mov     word ptr [far_ptr], ax
                mov     ax, word ptr es:[xms_entry+2]
                mov     word ptr [far_ptr+2], ax
                mov     dx, es:[xms_handle]
                mov     ah, 0Ah
                call    dword ptr [far_ptr]
                ; environnement et programme residant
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
print_dec_d1:   xor     dx, dx
                div     bx
                push    dx
                inc     cx
                test    ax, ax
                jnz     print_dec_d1
print_dec_d2:   pop     dx
                add     dl, '0'
                mov     ah, 2
                int     21h
                loop    print_dec_d2
                ret

; Cherche COMSPEC= dans notre environnement
find_comspec:   push    ds
                mov     ds, [env_seg]
                xor     si, si
find_comspec_var: cmp     byte ptr [si], 0
                je      find_comspec_none
                mov     di, offset str_comspec
                mov     cx, 8
                push    si
find_comspec_cmp: mov     al, [si]
                cmp     al, cs:[di]
                jne     find_comspec_skip
                inc     si
                inc     di
                loop    find_comspec_cmp
                pop     ax                      ; trouve
                mov     di, offset comspec
                mov     cx, 79
find_comspec_copy: lodsb
                mov     cs:[di], al
                inc     di
                test    al, al
                jz      find_comspec_done
                loop    find_comspec_copy
                mov     byte ptr cs:[di], 0
                jmp     find_comspec_done
find_comspec_skip: pop     si
find_comspec_adv: lodsb
                test    al, al
                jnz     find_comspec_adv
                jmp     find_comspec_var
find_comspec_none: pop     ds
                push    ds
                push    cs
                pop     es
                mov     si, offset str_defcom
                mov     di, offset comspec
                mov     cx, str_defcom_len
                rep     movsb
find_comspec_done: pop     ds
                ret

; Argument : /Q (desinstaller)
parse_args:     mov     si, 81h
parse_args_sp:  mov     bl, [si]
                inc     si
                cmp     bl, ' '
                je      parse_args_sp
                cmp     bl, 9
                je      parse_args_sp
                cmp     bl, '/'
                jne     parse_args_ret
                mov     bl, [si]
                and     bl, 0DFh                ; majuscule
                cmp     bl, 'Q'
                jne     parse_args_ret
                mov     byte ptr [opt_q], 1
parse_args_ret: ret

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
first_mcb       dw      0
conv_top        dw      0
res_paras       dw      0
xms_kb          dw      0
res_seg         dw      0
far_ptr         dd      0
str_comspec     db      'COMSPEC='
str_defcom      db      'C:\COMMAND.COM',0
str_defcom_len  equ     $-str_defcom

msg_hello       db      'MultiDOS 0.3 - consoles multiples (Ctrl+Alt+F1..F4)',13,10,'$'
msg_ver         db      'DOS 3.0 ou plus requis.',13,10,'$'
msg_already     db      'MultiDOS est d',82h,'j',85h,' install',82h,'.',13,10,'$'
msg_sda         db      'Zone SDA de DOS introuvable ou trop grande.',13,10,'$'
msg_doskey      db      'DOSKEY est d',82h,'j',85h,' charg',82h,' : il serait partag',82h,' par toutes les consoles',13,10
                db      'et m',82h,'langerait leurs saisies. Lancez MULTIDOS avant DOSKEY',13,10
                db      '(dans AUTOEXEC.BAT), puis DOSKEY dans chaque console.',13,10,'$'
msg_noxms       db      'MultiDOS a besoin de m',82h,'moire XMS (HIMEM.SYS).',13,10,'$'
msg_xmsfull     db      'Pas assez de m',82h,'moire XMS libre.',13,10,'$'
msg_region      db      'Pas de m',82h,'moire conventionnelle libre en haut de la m',82h,'moire',13,10
                db      '(un programme y est d',82h,'j',85h,' charg',82h,').',13,10,'$'
msg_ok1         db      'Install',82h,'. M',82h,'moire de chaque console : $'
msg_ok2         db      ' Ko. R',82h,'sident : $'
msg_ok3         db      ' Ko. XMS : $'
msg_ok4         db      ' Ko.',13,10,'$'
msg_notinst     db      'MultiDOS 0.3 n''est pas install',82h,'.',13,10,'$'
msg_notc1       db      'Lancez MULTIDOS /Q depuis la console 1 (Ctrl+Alt+F1).',13,10,'$'
msg_hooked      db      'Impossible : un programme charg',82h,' apr',8Ah,'s MultiDOS a d',82h,'tourn',82h,13,10
                db      'les m',88h,'mes interruptions. D',82h,'chargez-le d',27h,'abord.',13,10,'$'
msg_unloaded    db      'MultiDOS d',82h,'sinstall',82h,'. Les consoles 2 ',85h,' 4 sont ferm',82h,'es.',13,10,'$'

prog_end:
        end     start
