; =============================================================================
;  MDV86.EXE - MultiDOS, piste 2 : moniteur 386 en mode V86
;
;  Jalon V2 : plusieurs consoles qui tournent EN MEME TEMPS.
;
;   - La console 1 est le DOS deja demarre. MDV86 /N en cree d'autres (4 au
;     plus), chacune avec son COMMAND.COM.
;   - Le DOS et tout ce qui est charge avant MDV86 sont partages. La memoire
;     libre au-dessus de MDV86 est PRIVEE pour chaque console : chacune a sa
;     propre table de pages pour son premier Mo.
;   - L'ecran de la console au premier plan est la vraie memoire video ; les
;     autres ecrivent dans un tampon de 32 Ko. Le curseur (ports 3D4h/3D5h)
;     est virtualise de la meme facon.
;   - A chaque top d'horloge, le moniteur passe a la console suivante, mais
;     seulement a un moment sur pour DOS : DOS libre, ou DOS au repos (INT
;     28h) ; BIOS video et disque libres ; aucune IRQ en cours de traitement.
;     Il echange alors l'etat de DOS propre a chaque console (SDA, CDS), la
;     table des vecteurs et la partie clavier/video de la zone BIOS, comme la
;     piste rm16.
;   - Le clavier va a la console au premier plan.
;
;  Commandes (en attendant les raccourcis clavier du jalon V3) :
;      MDV86          installe le moniteur
;      MDV86 /N       cree une nouvelle console et la met au premier plan
;      MDV86 /F n     met la console n (1 a 4) au premier plan
;      MDV86 /S       etat des consoles
;
;  Assemblage (Microsoft Macro Assembler 6.00) :
;      ml /c mdv86.asm
;      link /nologo mdv86.obj,mdv86.exe,nul,,nul;
; =============================================================================

        .386p

NVM             equ     4               ; nombre de consoles

SEL_CODE        equ     08h             ; code du moniteur (base = bloc XMS)
SEL_DATA        equ     10h             ; donnees du moniteur (meme base)
SEL_FLAT        equ     18h             ; toute la memoire (base 0)
SEL_TSS         equ     20h

PIC_M           equ     50h             ; nouveaux vecteurs des IRQ 0-7
PIC_S           equ     58h             ; et 8-15

LINALIAS           equ     0FFC00000h      ; 0..4 Mo physiques, vus par le moniteur

F_CF            equ     0001h
F_ZF            equ     0040h
F_TF            equ     0100h
F_IF            equ     0200h
F_OF            equ     0800h
F_VM            equ     20000h
F_ARITH         equ     0DD5h           ; CF PF AF ZF SF TF DF OF
F_EXT32         equ     240000h         ; AC, ID (PUSHFD/POPFD)

; Pile du moniteur apres "pushad / push ds / push es" (voir isr_common)
FR_ES           equ     0
FR_DS           equ     4
FR_EDI          equ     8
FR_ESI          equ     12
FR_EBP          equ     16
FR_EBX          equ     24
FR_EDX          equ     28
FR_ECX          equ     32
FR_EAX          equ     36
FR_VEC          equ     40
FR_ERR          equ     44
FR_EIP          equ     48
FR_CS           equ     52
FR_EFL          equ     56
FR_ESP          equ     60              ; seulement si l'interruption vient du
FR_SS           equ     64              ; mode V86
FR_VES          equ     68
FR_VDS          equ     72
FR_VFS          equ     76
FR_VGS          equ     80
FR_NREG         equ     19              ; doubles mots de FR_EDI a FR_VGS

; Une console (table vms, dans les donnees du moniteur)
V_STATE         equ     0               ; 0 libre, 1 active
V_IF            equ     1               ; IF virtuel
V_HI            equ     2               ; bits IOPL/NT vus par la console
V_FULL          equ     3               ; SDA complete sauvegardee ?
V_A20           equ     4               ; A20 virtuelle
V_CIDX          equ     5               ; index CRTC (port 3D4h)
V_XG            equ     6               ; A20 : activation globale XMS
V_XL            equ     7               ; A20 : compteur d'activations locales
V_CRTC          equ     8               ; registres CRTC 0-1Fh
V_REGS          equ     40              ; registres sauvegardes (FR_NREG dd)
V_PD            equ     116             ; repertoire de pages (adresse physique)
V_PT0           equ     120             ; table des 4 premiers Mo
V_VID           equ     124             ; tampon video (32 Ko)
V_STA           equ     128             ; etat DOS/BIOS sauvegarde
V_REG           equ     132             ; zone privee (consoles 2 a 4)
V_LFN           equ     136             ; derniere fonction INT 21h (AH)
V_LFN2          equ     137             ; ... et celle d'avant
KQ_SIZE         equ     32              ; file du clavier (puissance de 2)
V_SIZE          equ     256             ; (> 127 : voir imul plus bas)

; Dans le bloc d'etat (V_STA)
ST_SDA          equ     0               ; SDA (zone complete : sda_flen)
ST_CDS          equ     1000h
ST_IVT          equ     1A00h
ST_BDA          equ     1E00h           ; 0040:0000 .. 0040:00FF
ST_SIZE         equ     2000h

VMSTRIDE        equ     4096 + 4096 + 32768 + ST_SIZE   ; PD, PT0, video, etat

; =============================================================================
;  Chargeur (16 bits, mode reel). Sa premiere partie reste residente : le code
;  de demarrage des nouvelles consoles, leurs PSP racines et leurs piles, et
;  les compteurs d'occupation du BIOS.
; =============================================================================

LOADER  segment use16 para public 'CODE'
        assume  cs:LOADER, ds:LOADER, ss:STK, es:MON

; ------------------------------------------------------ partie residente -----
busy            db      0               ; BIOS video/disque en cours
                db      0
old10           dd      0
old13           dd      0
comspec         db      80 dup (0)
cmdtail         db      0, 0Dh
fcb_dummy       db      16 dup (0)
parmblk         dw      0
                dw      cmdtail, 0
                dw      fcb_dummy, 0
                dw      fcb_dummy, 0
s_banner        db      13, 10, 'MultiDOS V86 - console $'
s_end           db      13, 10, 'MultiDOS : console ferm', 82h, 'e.', 13, 10, '$'
s_noexec        db      13, 10, 'MultiDOS : impossible de lancer COMMAND.COM.', 13, 10, '$'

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
; Point d'entree XMS detourne (le premier octet de HIMEM est un saut court
; prevu pour cela) : les fonctions 03h-07h (ligne A20) sont traitees par le
; moniteur, console par console ; les autres vont a HIMEM.
xms_hook:       cmp     ah, 3
                jb      xh_chain
                cmp     ah, 7
                ja      xh_chain
                push    cx
                push    bx
                mov     cl, ah
                mov     ax, 4D44h
                mov     bx, 4
                int     15h
                pop     bx
                pop     cx
                xor     bl, bl
                retf
xh_chain:       jmp     dword ptr cs:[xms_cont]
xms_cont        dd      0

new23:          iret
new24:          mov     al, 3
                iret

; Demarrage d'une console : CS = DS = ES = SS = LOADER, AX = numero (1-3)
stub_start:     sti
                push    ax
                mov     dx, offset s_banner
                mov     ah, 9
                int     21h
                pop     ax
                push    ax
                mov     dl, al
                add     dl, '1'
                mov     ah, 2
                int     21h
                ; PSP racine de la console (copie du PSP de MDV86)
                pop     ax
                push    ax
                dec     ax
                mov     cx, ROOTPARAS
                mul     cx
                add     ax, [root_seg]
                mov     dx, ax
                mov     si, ax
                add     si, ROOTPARAS
                mov     ah, 55h
                int     21h
                mov     bx, dx
                mov     ah, 50h
                int     21h
                ; COMMAND.COM
                push    cs
                pop     es
                mov     dx, offset comspec
                mov     bx, offset parmblk
                mov     ax, 4B00h
                int     21h
                mov     ax, cs
                mov     ds, ax
                mov     dx, offset s_end
                jnc     stub_msg
                mov     dx, offset s_noexec
stub_msg:       mov     ah, 9
                int     21h
                mov     bx, 4                   ; rend les handles herites
stub_close:     mov     ah, 3Eh
                int     21h
                dec     bx
                jns     stub_close
                mov     ax, 4D44h               ; fin de la console
                mov     bx, 3
                int     15h
stub_hang:      jmp     stub_hang

root_seg        dw      0               ; segment du premier PSP racine

ROOTPARAS       equ     30h             ; PSP racine + pile : 768 octets
                even
root_area       db      ((NVM-1)*ROOTPARAS*16 + 16) dup (0)

back_v86:       ; ici, on est en mode V86, sous le moniteur
                mov     ax, LOADER
                mov     ds, ax
                sti
                mov     dx, offset msg_ok
                mov     ah, 9
                int     21h
                mov     dx, [res_paras]
                mov     ax, 3100h
                int     21h

msg_ok          db      'Moniteur V86 actif. Nouvelle console : MDV86 /N', 13, 10, '$'
res_paras       dw      0
resident_end:

; ---------------------------------------------- partie non residente --------
xms_entry       dd      0
xms_handle      dw      0
xms_kb          dw      0
phys            dd      0
base            dd      0
mon_size        dd      0
lay             dd      0               ; position courante dans le bloc
ram_kb          dd      0
npt             dd      0
our_psp         dw      0
reg_seg         dw      0               ; zone privee : premier MCB
reg_end         dw      0               ; fin (exclue), alignee sur 4 Ko
conv_top        dw      0               ; sommet de la memoire conventionnelle
top_type        db      'Z'
dosmajor        db      0
gdtr            dw      0
                dd      0
mv_len          dd      0
mv_sh           dw      0
mv_so           dd      0
mv_dh           dw      0
mv_do           dd      0
pic_m1          db      0
pic_m2          db      0
argc            db      0
argn            db      0

msg_hello       db      'MultiDOS V86 0.7 (jalon V2 : consoles simultan', 82h, 'es)', 13, 10, '$'
msg_cpu         db      'Il faut un processeur 386 ou plus.', 13, 10, '$'
msg_v86         db      'Le processeur est d', 82h, 'j', 85h, ' en mode prot', 82h, 'g', 82h, ' ou V86 : EMM386 ou un autre', 13, 10
                db      'gestionnaire de m', 82h, 'moire est charg', 82h, '. D', 82h, 'marrez sans lui (menu MULTIDOS).', 13, 10, '$'
msg_noxms       db      'Il faut HIMEM.SYS (m', 82h, 'moire XMS).', 13, 10, '$'
msg_xmsfull     db      'Pas assez de m', 82h, 'moire XMS libre.', 13, 10, '$'
msg_a20         db      'Impossible d''ouvrir la ligne A20.', 13, 10, '$'
msg_sda         db      'Zone SDA de DOS introuvable ou trop grande.', 13, 10, '$'
msg_last        db      'MDV86 doit ', 88h, 'tre le dernier programme r', 82h, 'sident en m', 82h, 'moire', 13, 10
                db      'conventionnelle (chargez-le en dernier dans AUTOEXEC.BAT).', 13, 10, '$'
msg_doskey      db      'DOSKEY est d', 82h, 'j', 85h, ' charg', 82h, ' : il serait partag', 82h, ' par toutes les consoles.', 13, 10
                db      'Lancez MDV86 avant DOSKEY.', 13, 10, '$'
msg_already     db      'Le moniteur est d', 82h, 'j', 85h, ' actif.', 13, 10, '$'
msg_notinst     db      'Le moniteur n''est pas actif (lancez MDV86 sans option).', 13, 10, '$'
msg_usage       db      'MDV86        installe le moniteur', 13, 10
                db      'MDV86 /N     nouvelle console', 13, 10
                db      'MDV86 /F n   console n au premier plan', 13, 10
                db      'MDV86 /S     ', 82h, 'tat des consoles', 13, 10, '$'
msg_full        db      'Pas de console libre (4 au plus).', 13, 10, '$'
msg_nocons      db      'Cette console n''existe pas.', 13, 10, '$'
msg_st1         db      'Consoles actives :$'
msg_st2         db      13, 10, 'Console courante : $'
msg_st3         db      ', au premier plan : $'
msg_crlf        db      13, 10, '$'

start:          mov     ax, LOADER
                mov     ds, ax
                mov     [our_psp], es
                call    parse_args
                cmp     byte ptr [argc], 0
                je      ld_install
                jmp     client

ld_install:     mov     dx, offset msg_hello
                call    print
                ; 386 ou plus : les bits 12-14 de FLAGS doivent pouvoir changer
                pushf
                pop     ax
                mov     cx, ax
                or      ax, 7000h
                push    ax
                popf
                pushf
                pop     ax
                push    cx
                popf
                test    ax, 7000h
                jnz     ld_386
                mov     dx, offset msg_cpu
                jmp     ld_fail
ld_386:         smsw    ax                      ; deja en mode protege ?
                test    al, 1
                jz      ld_real
                call    ping
                jne     ld_v86
                mov     dx, offset msg_already
                jmp     ld_fail
ld_v86:         mov     dx, offset msg_v86
                jmp     ld_fail
ld_real:        mov     ax, 4300h               ; XMS
                int     2Fh
                cmp     al, 80h
                je      ld_xms
                mov     dx, offset msg_noxms
                jmp     ld_fail
ld_xms:         mov     ax, 4310h
                int     2Fh
                mov     word ptr [xms_entry], bx
                mov     word ptr [xms_entry+2], es
                mov     ax, es
                mov     bx, MON
                mov     es, bx
                mov     es:[p_xms_seg], ax
                mov     ax, 4800h               ; DOSKEY deja la ?
                int     2Fh
                test    al, al
                jz      ld_nodk
                mov     dx, offset msg_doskey
                jmp     ld_fail
ld_nodk:        mov     ah, 30h
                int     21h
                mov     [dosmajor], al

                mov     ax, MON
                mov     es, ax

                ; --- SDA, CDS (comme la piste rm16)
                push    ds
                mov     ax, 5D06h
                int     21h
                mov     ax, ds
                pop     ds
                jnc     ld_sda
                mov     dx, offset msg_sda
                jmp     ld_fail
ld_sda:         cmp     cx, dx                  ; plein = max, minimum = min
                jae     ld_sda1
                xchg    cx, dx
ld_sda1:        cmp     cx, 0E00h
                jbe     ld_sda2
                mov     dx, offset msg_sda
                jmp     ld_fail
ld_sda2:        movzx   eax, ax
                shl     eax, 4
                movzx   esi, si
                add     eax, esi
                mov     es:[p_sda], eax         ; adresse lineaire de la SDA
                mov     es:[p_sda_min], edx
                and     es:[p_sda_min], 0FFFFh
                xor     ebx, ebx                ; MS-DOS 4-6 : tampon de 0Ah en
                cmp     si, 0320h               ; DS:01FBh, juste avant
                jne     ld_sda3
                mov     ebx, 0320h - 01FBh
ld_sda3:        mov     es:[p_sda_pre], ebx
                sub     eax, ebx
                mov     es:[p_sda_full], eax
                movzx   ecx, cx
                add     ecx, ebx
                mov     es:[p_sda_flen], ecx

                push    es
                mov     ah, 52h
                int     21h
                mov     dx, es:[bx-2]           ; premier MCB (inutilise)
                movzx   eax, word ptr es:[bx+18h]
                shl     eax, 4
                movzx   ecx, word ptr es:[bx+16h]
                add     eax, ecx
                mov     cl, es:[bx+21h]         ; LASTDRIVE
                pop     es
                mov     es:[p_cds], eax
                movzx   eax, cl
                mov     ecx, 58h
                cmp     byte ptr [dosmajor], 4
                jae     ld_cds4
                mov     ecx, 51h
ld_cds4:        mul     ecx
                mov     es:[p_cds_len], eax
                cmp     eax, 0A00h
                jbe     ld_cdsok
                mov     dx, offset msg_sda
                jmp     ld_fail
ld_cdsok:       call    find_comspec
                mov     ax, LOADER
                mov     [parmblk+4], ax
                mov     [parmblk+8], ax
                mov     [parmblk+12], ax
                ; adresse du compteur d'occupation
                movzx   eax, ax
                shl     eax, 4
                add     eax, offset busy
                mov     es:[p_busy], eax

                ; --- memoire : partie residente arrondie a 4 Ko, zone privee
                ;     jusqu'au sommet arrondi a 4 Ko
                mov     ax, offset resident_end + 15
                shr     ax, 4
                add     ax, LOADER
                add     ax, 0FFh
                and     ax, 0FF00h              ; segment aligne sur 4 Ko
                mov     [reg_seg], ax
                sub     ax, [our_psp]
                mov     [res_paras], ax
                int     12h                     ; Ko de memoire conventionnelle
                mov     cl, 6
                shl     ax, cl
                mov     [conv_top], ax
                and     ax, 0FF00h
                mov     [reg_end], ax
                ; notre bloc doit aller jusqu'au sommet
                mov     ax, [our_psp]
                dec     ax
                push    es
                mov     es, ax
                mov     bl, es:[0]
                mov     cx, es:[3]
                pop     es
                mov     [top_type], bl
                add     ax, cx
                inc     ax                      ; fin de notre bloc
                cmp     ax, [conv_top]
                jae     ld_lastok
                mov     dx, offset msg_last
                jmp     ld_fail
ld_lastok:      mov     ax, [reg_end]
                sub     ax, [reg_seg]
                cmp     ax, 1000h               ; au moins 64 Ko
                jae     ld_regok
                mov     dx, offset msg_last
                jmp     ld_fail
ld_regok:       movzx   eax, word ptr [reg_seg]
                shl     eax, 4
                mov     es:[p_reg_lin], eax
                movzx   eax, word ptr [reg_end]
                shl     eax, 4
                sub     eax, es:[p_reg_lin]
                mov     es:[p_reg_len], eax
                ; MCB du debut de la zone, tel qu'une nouvelle console le recevra
                mov     al, 'M'
                mov     cx, [reg_end]
                cmp     cx, [conv_top]
                jb      ld_mcbt
                mov     al, [top_type]
ld_mcbt:        mov     es:[p_mcb], al
                mov     word ptr es:[p_mcb+1], 0
                mov     ax, [reg_end]
                sub     ax, [reg_seg]
                dec     ax
                mov     word ptr es:[p_mcb+3], ax
                ; PSP racines des consoles 2 a 4
                mov     ax, offset root_area + 15
                shr     ax, 4
                add     ax, LOADER
                mov     [root_seg], ax
                movzx   eax, word ptr [reg_seg] ; (pas besoin du dernier MCB)

                ; --- taille de la memoire (INT 15h/E801h, sinon 16 Mo)
                mov     ax, 0E801h
                int     15h
                jc      ld_ram16
                test    ax, ax
                jnz     ld_e801
                mov     ax, cx
                mov     bx, dx
ld_e801:        movzx   eax, ax
                movzx   ebx, bx
                shl     ebx, 6
                add     eax, ebx
                add     eax, 1024
                jmp     short ld_ram
ld_ram16:       mov     eax, 16384
ld_ram:         add     eax, 4095
                and     eax, not 4095
                cmp     eax, 1048576
                jbe     ld_ramok
                mov     eax, 1048576
ld_ramok:       mov     [ram_kb], eax
                shr     eax, 12
                mov     [npt], eax
                mov     es:[p_npt], eax

                ; --- disposition du bloc XMS (positions depuis la base alignee)
                mov     eax, offset MON:mon_end
                mov     [mon_size], eax
                add     eax, 4095
                and     eax, not 4095
                mov     es:[p_off_pt], eax      ; tables partagees (4 Mo et +)
                mov     ebx, [npt]
                shl     ebx, 12
                add     eax, ebx
                mov     es:[p_off_alias], eax   ; table "alias" du moniteur
                add     eax, 4096
                mov     es:[p_off_vm], eax      ; consoles : PD, PT0, video, etat
                add     eax, NVM * VMSTRIDE
                mov     es:[p_off_reg], eax     ; zones privees des consoles 2-4
                mov     ebx, es:[p_reg_len]
                add     ebx, 4095
                and     ebx, not 4095
                mov     es:[p_reg_stride], ebx
                imul    ebx, ebx, NVM-1
                add     eax, ebx
                add     eax, 4096 + 1023        ; marge d'alignement
                shr     eax, 10
                cmp     eax, 0FFFFh
                jbe     ld_kbok
                mov     dx, offset msg_xmsfull
                jmp     ld_fail
ld_kbok:        mov     [xms_kb], ax
                mov     dx, ax
                mov     ah, 09h
                call    dword ptr [xms_entry]
                cmp     ax, 1
                je      ld_alloc
                mov     dx, offset msg_xmsfull
                jmp     ld_fail
ld_alloc:       mov     [xms_handle], dx
                mov     ah, 0Ch                 ; verrouiller : DX:BX = adresse
                call    dword ptr [xms_entry]
                cmp     ax, 1
                je      ld_lock
                mov     dx, offset msg_xmsfull
                jmp     ld_free
ld_lock:        mov     word ptr [phys], bx
                mov     word ptr [phys+2], dx
                mov     eax, [phys]
                add     eax, 4095
                and     eax, not 4095
                mov     [base], eax
                mov     es:[p_base], eax

                ; --- detournement des INT 10h et 13h (compteur d'occupation)
                push    es
                mov     ax, 3510h
                int     21h
                mov     word ptr [old10], bx
                mov     word ptr [old10+2], es
                mov     ax, 3513h
                int     21h
                mov     word ptr [old13], bx
                mov     word ptr [old13+2], es
                pop     es
                mov     dx, offset int10
                mov     ax, 2510h
                int     21h
                mov     dx, offset int13
                mov     ax, 2513h
                int     21h

                ; --- instantane "DOS propre" pour les nouvelles consoles
                ;     (SDA complete, CDS, vecteurs avec nos INT 23h/24h)
                push    ds
                mov     esi, es:[p_sda_full]
                mov     ecx, es:[p_sda_flen]
                mov     di, offset MON:snap_sda
                call    lin_copy
                mov     esi, es:[p_cds]
                mov     ecx, es:[p_cds_len]
                mov     di, offset MON:snap_cds
                call    lin_copy
                xor     esi, esi
                mov     ecx, 1024
                mov     di, offset MON:snap_ivt
                cli
                call    lin_copy
                sti
                pop     ds
                mov     word ptr es:[snap_ivt+23h*4], offset new23
                mov     word ptr es:[snap_ivt+23h*4+2], LOADER
                mov     word ptr es:[snap_ivt+24h*4], offset new24
                mov     word ptr es:[snap_ivt+24h*4+2], LOADER
                ; etat de l'A20 vu par DOS
                mov     ah, 07h
                call    dword ptr [xms_entry]
                mov     es:[p_a20], al
                ; registres CRTC actuels (curseur...)
                mov     dx, 3D4h
                xor     bx, bx
ld_crtc:        mov     al, bl
                out     dx, al
                inc     dx
                in      al, dx
                dec     dx
                mov     es:[p_crtc+bx], al
                inc     bx
                cmp     bx, 32
                jb      ld_crtc
                mov     al, 0Eh                 ; on laisse l'index sur 0Eh
                out     dx, al

                ; --- GDT
                mov     eax, [base]
                mov     bx, offset MON:gdt_code
                call    set_base
                mov     bx, offset MON:gdt_data
                call    set_base
                mov     eax, [base]
                add     eax, offset MON:tss
                mov     bx, offset MON:gdt_tss
                call    set_base
                mov     [gdtr], gdt_end - gdt - 1
                mov     eax, [base]
                add     eax, offset MON:gdt
                mov     dword ptr [gdtr+2], eax

                ; --- A20 physiquement ouverte (le moniteur vit au-dessus de 1 Mo)
                call    a20_test
                jnz     ld_a20ok
                in      al, 92h
                or      al, 2
                and     al, not 1
                out     92h, al
                call    a20_test
                jnz     ld_a20ok
                call    kbc_wait
                mov     al, 0D1h
                out     64h, al
                call    kbc_wait
                mov     al, 0DFh
                out     60h, al
                call    kbc_wait
                call    a20_test
                jnz     ld_a20ok
                mov     dx, offset msg_a20
                jmp     ld_unlock
ld_a20ok:
                ; --- chaine des MCB : notre bloc s'arrete au debut de la zone
                ;     privee ; la zone est un seul bloc libre ; s'il reste un
                ;     bout de page sous le sommet (EBDA a 639 Ko...), il devient
                ;     un petit bloc occupe, partage par toutes les consoles
                mov     dl, es:[p_mcb]          ; type du premier MCB de la zone
                push    es
                mov     ax, [our_psp]
                dec     ax
                mov     es, ax
                mov     byte ptr es:[0], 'M'
                mov     ax, [res_paras]
                mov     es:[3], ax
                mov     ax, [reg_seg]
                mov     es, ax
                mov     es:[0], dl
                mov     word ptr es:[1], 0
                mov     ax, [reg_end]
                sub     ax, [reg_seg]
                dec     ax
                mov     es:[3], ax
                mov     ax, [reg_end]
                cmp     ax, [conv_top]
                jae     ld_notail
                mov     es, ax
                mov     al, [top_type]
                mov     es:[0], al
                mov     ax, [our_psp]
                mov     es:[1], ax
                mov     ax, [conv_top]
                sub     ax, [reg_end]
                dec     ax
                mov     es:[3], ax
ld_notail:      pop     es

                ; --- ou reprendre en V86 : juste apres le saut en mode protege
                mov     word ptr es:[p_vm_cs], LOADER
                mov     word ptr es:[p_vm_ip], offset back_v86
                mov     es:[p_vm_ss], ss
                mov     es:[p_vm_sp], sp
                mov     es:[p_vm_ds], ds
                mov     word ptr es:[p_stub_cs], LOADER
                mov     word ptr es:[p_stub_ip], offset stub_start
                mov     ax, [root_seg]
                mov     es:[p_root_seg], ax

                ; --- copie du moniteur dans le bloc XMS
                mov     eax, [mon_size]
                inc     eax
                and     eax, not 1
                mov     [mv_len], eax
                mov     [mv_sh], 0
                mov     word ptr [mv_so], 0
                mov     word ptr [mv_so+2], MON
                mov     ax, [xms_handle]
                mov     [mv_dh], ax
                mov     eax, [base]
                sub     eax, [phys]
                mov     [mv_do], eax
                mov     si, offset mv_len
                mov     ah, 0Bh
                call    dword ptr [xms_entry]

                ; XMS : on detourne la ligne A20 (dernier appel XMS du
                ; chargeur fait)
                ; (chaine des detournements XMS : on suit les sauts longs
                ; deja poses jusqu'au saut court de HIMEM)
                les     di, [xms_entry]
                mov     cx, 8
ld_xchain:      cmp     byte ptr es:[di], 0EAh
                jne     ld_xeb
                les     di, es:[di+1]
                loop    ld_xchain
                jmp     ld_nohook
ld_xeb:         cmp     byte ptr es:[di], 0EBh
                jne     ld_nohook
                mov     ax, di
                add     ax, 5
                mov     word ptr [xms_cont], ax
                mov     word ptr [xms_cont+2], es
                cli
                mov     byte ptr es:[di], 0EAh
                mov     word ptr es:[di+1], offset xms_hook
                mov     word ptr es:[di+3], LOADER
                sti
ld_nohook:
                cli
                ; PIC : IRQ 0-7 -> 50h, IRQ 8-15 -> 58h
                in      al, 21h
                mov     [pic_m1], al
                in      al, 0A1h
                mov     [pic_m2], al
                mov     al, 11h
                out     20h, al
                out     0A0h, al
                mov     al, PIC_M
                out     21h, al
                mov     al, PIC_S
                out     0A1h, al
                mov     al, 4
                out     21h, al
                mov     al, 2
                out     0A1h, al
                mov     al, 1
                out     21h, al
                out     0A1h, al
                mov     al, [pic_m1]
                out     21h, al
                mov     al, [pic_m2]
                out     0A1h, al

                db      66h
                lgdt    fword ptr [gdtr]
                mov     eax, cr0
                or      al, 1
                mov     cr0, eax
                db      66h, 0EAh               ; jmp far SEL_CODE:mon_entry
                dd      offset MON:mon_entry
                dw      SEL_CODE

ld_unlock:      push    dx
                mov     dx, [xms_handle]
                mov     ah, 0Dh
                call    dword ptr [xms_entry]
                pop     dx
ld_free:        push    dx
                mov     dx, [xms_handle]
                mov     ah, 0Ah
                call    dword ptr [xms_entry]
                pop     dx
ld_fail:        call    print
                mov     ax, 4C01h
                int     21h

; ------------------------------------------------------ mode client
client:         call    ping
                je      cl_ok
                mov     dx, offset msg_notinst
                jmp     ld_fail
cl_ok:          mov     al, [argc]
                cmp     al, 'N'
                je      cl_new
                cmp     al, 'F'
                je      cl_fg
                cmp     al, 'S'
                je      cl_stat
                mov     dx, offset msg_usage
                jmp     ld_fail
cl_new:         mov     ax, 4D44h
                mov     bx, 1
                int     15h
                jnc     cl_done
                mov     dx, offset msg_full
                jmp     ld_fail
cl_fg:          mov     cl, [argn]
                xor     ch, ch
                mov     ax, 4D44h
                mov     bx, 2
                int     15h
                jnc     cl_done
                mov     dx, offset msg_nocons
                jmp     ld_fail
cl_stat:        mov     ax, 4D44h
                xor     bx, bx
                int     15h
                push    dx
                push    cx
                mov     dx, offset msg_st1
                call    print
                pop     cx
                push    cx
                mov     bl, '1'
cl_st_l:        test    cl, 1
                jz      cl_st_n
                mov     dl, ' '
                mov     ah, 2
                int     21h
                mov     dl, bl
                int     21h
cl_st_n:        shr     cl, 1
                inc     bl
                cmp     bl, '1' + NVM
                jb      cl_st_l
                mov     dx, offset msg_st2
                call    print
                pop     cx
                pop     dx
                push    dx
                add     dl, '1'                 ; DL = courante
                mov     ah, 2
                int     21h
                mov     dx, offset msg_st3
                call    print
                pop     dx
                mov     dl, dh
                add     dl, '1'                 ; DH = premier plan
                mov     ah, 2
                int     21h
                mov     dx, offset msg_crlf
                call    print
cl_done:        mov     ax, 4C00h
                int     21h

; ZF = 1 si le moniteur repond (INT 15h AX=4D44h BX=0 -> AX='OK')
ping:           mov     ax, 4D44h
                xor     bx, bx
                int     15h
                cmp     ax, 4F4Bh
                ret

; /N, /S, /F n (ou /Fn)
parse_args:     push    es
                mov     es, [our_psp]
                mov     si, 81h
pa_sp:          mov     al, es:[si]
                inc     si
                cmp     al, ' '
                je      pa_sp
                cmp     al, 9
                je      pa_sp
                cmp     al, '/'
                jne     pa_ret
                mov     al, es:[si]
                inc     si
                and     al, 0DFh
                mov     [argc], al
pa_n:           mov     al, es:[si]
                inc     si
                cmp     al, ' '
                je      pa_n
                sub     al, '1'
                cmp     al, NVM
                jae     pa_ret
                mov     [argn], al
pa_ret:         pop     es
                ret

; Copie ECX octets de l'adresse lineaire ESI (< 1 Mo) vers MON:DI
lin_copy:       push    es
lc_l:           jecxz   lc_r
                mov     eax, esi
                shr     eax, 4
                mov     ds, ax
                mov     bx, si
                and     bx, 0Fh
                mov     al, ds:[bx]
                mov     bx, MON
                mov     es, bx
                mov     es:[di], al
                inc     esi
                inc     di
                dec     ecx
                jmp     lc_l
lc_r:           pop     es
                ret

; Cherche COMSPEC= dans notre environnement
find_comspec:   push    ds
                push    es
                mov     es, [our_psp]
                mov     ax, es:[2Ch]
                mov     es, ax
                xor     si, si
fc_var:         cmp     byte ptr es:[si], 0
                je      fc_none
                mov     di, offset str_comspec
                mov     cx, 8
                push    si
fc_cmp:         mov     al, es:[si]
                cmp     al, [di]
                jne     fc_skip
                inc     si
                inc     di
                loop    fc_cmp
                pop     ax
                mov     di, offset comspec
                mov     cx, 79
fc_copy:        mov     al, es:[si]
                inc     si
                mov     [di], al
                inc     di
                test    al, al
                jz      fc_done
                loop    fc_copy
                mov     byte ptr [di], 0
                jmp     fc_done
fc_skip:        pop     si
fc_adv:         mov     al, es:[si]
                inc     si
                test    al, al
                jnz     fc_adv
                jmp     fc_var
fc_none:        mov     si, offset str_defcom
                mov     di, offset comspec
fc_def:         mov     al, [si]
                mov     [di], al
                inc     si
                inc     di
                test    al, al
                jnz     fc_def
fc_done:        pop     es
                pop     ds
                ret
str_comspec     db      'COMSPEC='
str_defcom      db      'C:\COMMAND.COM', 0

print:          mov     ah, 9
                int     21h
                ret

; ES:BX = descripteur de MON, EAX = base
set_base:       mov     es:[bx+2], ax
                ror     eax, 16
                mov     es:[bx+4], al
                mov     es:[bx+7], ah
                ror     eax, 16
                ret

; ZF = 0 si l'A20 est ouverte (0000:0500 et FFFF:0510 differents)
a20_test:       push    ds
                push    es
                push    bx
                xor     ax, ax
                mov     ds, ax
                dec     ax
                mov     es, ax
                mov     bl, ds:[0500h]
                mov     bh, es:[0510h]
                mov     ah, bl
                not     ah
                mov     es:[0510h], ah
                cmp     ah, ds:[0500h]
                mov     es:[0510h], bh
                mov     ds:[0500h], bl
                pop     bx
                pop     es
                pop     ds
                ret

kbc_wait:       in      al, 64h
                test    al, 2
                jnz     kbc_wait
                ret

LOADER  ends

; =============================================================================
;  Moniteur (32 bits, mode protege)
; =============================================================================

MON     segment use32 para public 'MON'
        assume  cs:MON, ds:MON

mon_start:

; ---------------------------------------- parametres remplis par le chargeur
p_base          dd      0               ; adresse physique du bloc (alignee 4 Ko)
p_npt           dd      0               ; tables de pages (une par 4 Mo)
p_off_pt        dd      0               ; positions dans le bloc
p_off_alias     dd      0
p_off_vm        dd      0
p_off_reg       dd      0
p_reg_stride    dd      0
p_reg_lin       dd      0               ; zone privee : adresse lineaire
p_reg_len       dd      0               ; et taille (multiples de 4 Ko)
p_sda           dd      0               ; SDA (lineaire)
p_sda_min       dd      0
p_sda_pre       dd      0
p_sda_full      dd      0               ; debut de la zone complete
p_sda_flen      dd      0
p_cds           dd      0
p_cds_len       dd      0
p_busy          dd      0               ; compteur d'occupation BIOS (lineaire)
p_vm_cs         dw      0               ; ou reprendre en V86 (console 1)
p_vm_ip         dw      0
p_vm_ss         dw      0
p_vm_sp         dw      0
p_vm_ds         dw      0
p_stub_cs       dw      0               ; demarrage des autres consoles
p_stub_ip       dw      0
p_root_seg      dw      0
p_xms_seg       dw      0               ; code de HIMEM : pas de changement dedans
p_a20           db      0
p_mcb           db      16 dup (0)      ; premier MCB d'une zone neuve
p_crtc          db      32 dup (0)

                align   8
gdt             dq      0
gdt_code        dw      0FFFFh, 0       ; base patchee par le chargeur
                db      0, 9Ah, 0CFh, 0
gdt_data        dw      0FFFFh, 0
                db      0, 92h, 0CFh, 0
gdt_flat        dw      0FFFFh, 0
                db      0, 92h, 0CFh, 0
gdt_tss         dw      tss_end - tss - 1, 0
                db      0, 89h, 0, 0
gdt_end:

idtr            dw      256*8-1
                dd      0

; ------------------------------------------------------------ etat du moniteur
vm_if           db      0               ; console courante : IF virtuel
vm_hi            db      0               ; bits IOPL/NT vus par la console
a20_on          db      1               ; A20 virtuelle
kbc_state       db      0               ; 1 = commande D1 recue sur le port 64h
cur_op          db      0               ; octet d'operation en cours d'emulation
cur             db      0               ; console courante
fg              db      0               ; console au premier plan
n_active             db      1               ; consoles actives
sw_due          db      0               ; changement de console demande
at28            db      0               ; evenement = INT 28h (DOS au repos)
gone            db      0               ; la console courante vient de finir
pending         dw      0               ; IRQ en attente (bit n = IRQ n)
kmods           db      0               ; Ctrl (1) et Alt (2) enfoncees
kb_byte         db      0               ; octet du port 60h vu par la console
obf_shown       db      0               ; port 64h a annonce un octet de la file
kb_valid        db      0
kb_busy         db      0               ; gestionnaire du clavier en cours
kb_hsp          dw      0               ; ... qui reviendra sur SS:SP
kb_hss          dw      0
kb_con          db      0               ; ... dans cette console
kb_ticks        db      0               ; ... livre avec l'IRQ 1, pas encore lu
v_isr1          db      0               ; IRQ 1 virtuelle en cours de traitement
kq_head         db      0               ; file des octets du clavier
kq_tail         db      0
kq_buf          db      KQ_SIZE dup (0)
pt0_cur         dd      0               ; table des 4 premiers Mo, console courante
vms             db      (NVM * V_SIZE) dup (0)

msg_panic       db      'MultiDOS V86 : erreur fatale du moniteur. Vecteur ', 0
msg_err         db      ' code ', 0
msg_at          db      ' en ', 0
msg_bytes       db      ' octets ', 0
msg_efl         db      ' EFLAGS ', 0
msg_cons        db      ' console ', 0
hexdig          db      '0123456789ABCDEF'

                align   4
stub_tab:
                dd      offset isr_00
                dd      offset isr_01
                dd      offset isr_02
                dd      offset isr_03
                dd      offset isr_04
                dd      offset isr_05
                dd      offset isr_06
                dd      offset isr_07
                dd      offset isr_08
                dd      offset isr_09
                dd      offset isr_0A
                dd      offset isr_0B
                dd      offset isr_0C
                dd      offset isr_0D
                dd      offset isr_0E
                dd      offset isr_0F
                dd      offset isr_10
                dd      offset isr_11
                dd      offset isr_12
                dd      offset isr_13
                dd      offset isr_14
                dd      offset isr_15
                dd      offset isr_16
                dd      offset isr_17
                dd      offset isr_18
                dd      offset isr_19
                dd      offset isr_1A
                dd      offset isr_1B
                dd      offset isr_1C
                dd      offset isr_1D
                dd      offset isr_1E
                dd      offset isr_1F
                dd      offset isr_20
                dd      offset isr_21
                dd      offset isr_22
                dd      offset isr_23
                dd      offset isr_24
                dd      offset isr_25
                dd      offset isr_26
                dd      offset isr_27
                dd      offset isr_28
                dd      offset isr_29
                dd      offset isr_2A
                dd      offset isr_2B
                dd      offset isr_2C
                dd      offset isr_2D
                dd      offset isr_2E
                dd      offset isr_2F
                dd      offset isr_30
                dd      offset isr_31
                dd      offset isr_32
                dd      offset isr_33
                dd      offset isr_34
                dd      offset isr_35
                dd      offset isr_36
                dd      offset isr_37
                dd      offset isr_38
                dd      offset isr_39
                dd      offset isr_3A
                dd      offset isr_3B
                dd      offset isr_3C
                dd      offset isr_3D
                dd      offset isr_3E
                dd      offset isr_3F
                dd      offset isr_40
                dd      offset isr_41
                dd      offset isr_42
                dd      offset isr_43
                dd      offset isr_44
                dd      offset isr_45
                dd      offset isr_46
                dd      offset isr_47
                dd      offset isr_48
                dd      offset isr_49
                dd      offset isr_4A
                dd      offset isr_4B
                dd      offset isr_4C
                dd      offset isr_4D
                dd      offset isr_4E
                dd      offset isr_4F
                dd      offset isr_50
                dd      offset isr_51
                dd      offset isr_52
                dd      offset isr_53
                dd      offset isr_54
                dd      offset isr_55
                dd      offset isr_56
                dd      offset isr_57
                dd      offset isr_58
                dd      offset isr_59
                dd      offset isr_5A
                dd      offset isr_5B
                dd      offset isr_5C
                dd      offset isr_5D
                dd      offset isr_5E
                dd      offset isr_5F
                dd      offset isr_60
                dd      offset isr_61
                dd      offset isr_62
                dd      offset isr_63
                dd      offset isr_64
                dd      offset isr_65
                dd      offset isr_66
                dd      offset isr_67
                dd      offset isr_68
                dd      offset isr_69
                dd      offset isr_6A
                dd      offset isr_6B
                dd      offset isr_6C
                dd      offset isr_6D
                dd      offset isr_6E
                dd      offset isr_6F
                dd      offset isr_70
                dd      offset isr_71
                dd      offset isr_72
                dd      offset isr_73
                dd      offset isr_74
                dd      offset isr_75
                dd      offset isr_76
                dd      offset isr_77
                dd      offset isr_78
                dd      offset isr_79
                dd      offset isr_7A
                dd      offset isr_7B
                dd      offset isr_7C
                dd      offset isr_7D
                dd      offset isr_7E
                dd      offset isr_7F
                dd      offset isr_80
                dd      offset isr_81
                dd      offset isr_82
                dd      offset isr_83
                dd      offset isr_84
                dd      offset isr_85
                dd      offset isr_86
                dd      offset isr_87
                dd      offset isr_88
                dd      offset isr_89
                dd      offset isr_8A
                dd      offset isr_8B
                dd      offset isr_8C
                dd      offset isr_8D
                dd      offset isr_8E
                dd      offset isr_8F
                dd      offset isr_90
                dd      offset isr_91
                dd      offset isr_92
                dd      offset isr_93
                dd      offset isr_94
                dd      offset isr_95
                dd      offset isr_96
                dd      offset isr_97
                dd      offset isr_98
                dd      offset isr_99
                dd      offset isr_9A
                dd      offset isr_9B
                dd      offset isr_9C
                dd      offset isr_9D
                dd      offset isr_9E
                dd      offset isr_9F
                dd      offset isr_A0
                dd      offset isr_A1
                dd      offset isr_A2
                dd      offset isr_A3
                dd      offset isr_A4
                dd      offset isr_A5
                dd      offset isr_A6
                dd      offset isr_A7
                dd      offset isr_A8
                dd      offset isr_A9
                dd      offset isr_AA
                dd      offset isr_AB
                dd      offset isr_AC
                dd      offset isr_AD
                dd      offset isr_AE
                dd      offset isr_AF
                dd      offset isr_B0
                dd      offset isr_B1
                dd      offset isr_B2
                dd      offset isr_B3
                dd      offset isr_B4
                dd      offset isr_B5
                dd      offset isr_B6
                dd      offset isr_B7
                dd      offset isr_B8
                dd      offset isr_B9
                dd      offset isr_BA
                dd      offset isr_BB
                dd      offset isr_BC
                dd      offset isr_BD
                dd      offset isr_BE
                dd      offset isr_BF
                dd      offset isr_C0
                dd      offset isr_C1
                dd      offset isr_C2
                dd      offset isr_C3
                dd      offset isr_C4
                dd      offset isr_C5
                dd      offset isr_C6
                dd      offset isr_C7
                dd      offset isr_C8
                dd      offset isr_C9
                dd      offset isr_CA
                dd      offset isr_CB
                dd      offset isr_CC
                dd      offset isr_CD
                dd      offset isr_CE
                dd      offset isr_CF
                dd      offset isr_D0
                dd      offset isr_D1
                dd      offset isr_D2
                dd      offset isr_D3
                dd      offset isr_D4
                dd      offset isr_D5
                dd      offset isr_D6
                dd      offset isr_D7
                dd      offset isr_D8
                dd      offset isr_D9
                dd      offset isr_DA
                dd      offset isr_DB
                dd      offset isr_DC
                dd      offset isr_DD
                dd      offset isr_DE
                dd      offset isr_DF
                dd      offset isr_E0
                dd      offset isr_E1
                dd      offset isr_E2
                dd      offset isr_E3
                dd      offset isr_E4
                dd      offset isr_E5
                dd      offset isr_E6
                dd      offset isr_E7
                dd      offset isr_E8
                dd      offset isr_E9
                dd      offset isr_EA
                dd      offset isr_EB
                dd      offset isr_EC
                dd      offset isr_ED
                dd      offset isr_EE
                dd      offset isr_EF
                dd      offset isr_F0
                dd      offset isr_F1
                dd      offset isr_F2
                dd      offset isr_F3
                dd      offset isr_F4
                dd      offset isr_F5
                dd      offset isr_F6
                dd      offset isr_F7
                dd      offset isr_F8
                dd      offset isr_F9
                dd      offset isr_FA
                dd      offset isr_FB
                dd      offset isr_FC
                dd      offset isr_FD
                dd      offset isr_FE
                dd      offset isr_FF

                align   16
tss             dd      0
tss_esp0        dd      offset stack_top
tss_ss0         dd      SEL_DATA
                dd      22 dup (0)
                dw      0
tss_iomap       dw      tss_io - tss
tss_io          db      8192 dup (0)
                db      0FFh
tss_end:

                align   16
stack           db      8192 dup (0)
stack_top:

snap_sda        db      (0E00h + 200h) dup (0)  ; instantane "DOS propre"
snap_cds        db      0A00h dup (0)
snap_ivt        db      400h dup (0)

; ----------------------------------------------------------- point d'entree
mon_entry:      push    2
                popfd
                mov     ax, SEL_DATA
                mov     ds, ax
                mov     ss, ax
                mov     esp, offset stack_top
                mov     ax, SEL_FLAT
                mov     es, ax
                mov     fs, ax
                mov     gs, ax
                cld

                ; adresses physiques des consoles
                mov     ebx, offset vms
                mov     eax, [p_base]
                add     eax, [p_off_vm]
                mov     edx, [p_base]
                add     edx, [p_off_reg]
                mov     ecx, NVM
me_vm:          mov     [ebx+V_PD], eax
                lea     esi, [eax+4096]
                mov     [ebx+V_PT0], esi
                add     esi, 4096
                mov     [ebx+V_VID], esi
                add     esi, 32768
                mov     [ebx+V_STA], esi
                cmp     ecx, NVM
                je      me_vm1                  ; console 1 : pas de zone privee
                mov     [ebx+V_REG], edx
                add     edx, [p_reg_stride]
me_vm1:         add     eax, VMSTRIDE
                add     ebx, V_SIZE
                loop    me_vm

                ; tables partagees (4 Mo et plus) : identite
                mov     edi, [p_base]
                add     edi, [p_off_pt]
                add     edi, 4096               ; la table 0 est par console
                mov     ecx, [p_npt]
                dec     ecx
                shl     ecx, 10
                mov     eax, 400000h + 7
me_pt:          jecxz   me_pt_done
                stosd
                add     eax, 4096
                dec     ecx
                jmp     me_pt
me_pt_done:
                ; table alias : 0..4 Mo physiques en FFC00000h (moniteur seul)
                mov     edi, [p_base]
                add     edi, [p_off_alias]
                mov     ecx, 1024
                mov     eax, 3                  ; present, ecriture, superviseur
me_al:          stosd
                add     eax, 4096
                loop    me_al

                ; console 1 : PT0 identite, repertoire
                mov     edi, dword ptr [vms+V_PT0]
                mov     ecx, 1024
                mov     eax, 7
me_pt0:         stosd
                add     eax, 4096
                loop    me_pt0
                mov     ebx, offset vms
                call    build_pd

                mov     al, [p_a20]
                mov     [a20_on], al
                mov     [vms+V_A20], al
                mov     [vms+V_XG], al
                mov     byte ptr [vms+V_XL], 0
                mov     eax, dword ptr [vms+V_PT0]
                mov     [pt0_cur], eax
                cmp     byte ptr [a20_on], 0
                jne     me_a20
                call    map_hma
me_a20:
                ; etat de la console 1
                mov     byte ptr [vms+V_STATE], 1
                mov     esi, offset p_crtc
                mov     edi, offset vms+V_CRTC
                push    es
                push    ds
                pop     es
                mov     ecx, 32
                rep     movsb
                pop     es
                mov     byte ptr [vms+V_CIDX], 0Eh

                ; pagination
                mov     eax, dword ptr [vms+V_PD]
                mov     cr3, eax
                mov     eax, cr0
                or      eax, 80000000h
                mov     cr0, eax
                jmp     short me_pg
me_pg:
                ; table des interruptions
                mov     edi, offset idt
                mov     esi, offset stub_tab
                mov     ecx, 256
me_idt:         lodsd
                mov     [edi], ax
                mov     word ptr [edi+2], SEL_CODE
                mov     word ptr [edi+4], 8E00h
                shr     eax, 16
                mov     [edi+6], ax
                add     edi, 8
                loop    me_idt
                mov     eax, [p_base]
                add     eax, offset idt
                mov     dword ptr [idtr+2], eax
                lidt    fword ptr [idtr]

                ; ports interceptes
                mov     eax, 20h                ; fin d'interruption (IRQ 1)
                call    io_trap
                mov     eax, 60h
                call    io_trap
                mov     eax, 64h
                call    io_trap
                mov     eax, 92h
                call    io_trap
                mov     eax, 3D4h
                call    io_trap
                mov     eax, 3D5h
                call    io_trap
                mov     ax, SEL_TSS
                ltr     ax

                ; retour dans le chargeur, en mode V86
                mov     byte ptr [vm_if], 0
                movzx   eax, [p_vm_ds]
                push    eax
                push    eax
                push    eax
                push    eax
                movzx   eax, [p_vm_ss]
                push    eax
                movzx   eax, [p_vm_sp]
                push    eax
                push    (F_VM or F_IF or 2)
                movzx   eax, [p_vm_cs]
                push    eax
                movzx   eax, [p_vm_ip]
                push    eax
                iretd

; EAX = port a intercepter
io_trap:        bts     dword ptr [tss_io], eax
                ret

; EBX = console : repertoire = PT0 de la console + tables partagees + alias
build_pd:       push    edi
                push    ecx
                push    eax
                mov     edi, [ebx+V_PD]
                mov     eax, [ebx+V_PT0]
                or      eax, 7
                stosd
                mov     ecx, [p_npt]
                dec     ecx
                mov     eax, [p_base]
                add     eax, [p_off_pt]
                add     eax, 4096 + 7
bp_l:           jecxz   bp_z
                stosd
                add     eax, 4096
                dec     ecx
                jmp     bp_l
bp_z:           mov     ecx, 1023
                sub     ecx, [p_npt]
                xor     eax, eax
                rep     stosd
                mov     eax, [p_base]
                add     eax, [p_off_alias]
                or      eax, 3
                stosd                           ; entree 1023 : alias
                pop     eax
                pop     ecx
                pop     edi
                ret

; ------------------------------------------------------ toutes les interruptions
isr_00:         push    0
                push    000h
                jmp     isr_common
isr_01:         push    0
                push    001h
                jmp     isr_common
isr_02:         push    0
                push    002h
                jmp     isr_common
isr_03:         push    0
                push    003h
                jmp     isr_common
isr_04:         push    0
                push    004h
                jmp     isr_common
isr_05:         push    0
                push    005h
                jmp     isr_common
isr_06:         push    0
                push    006h
                jmp     isr_common
isr_07:         push    0
                push    007h
                jmp     isr_common
isr_08:         push    008h
                jmp     isr_common
isr_09:         push    0
                push    009h
                jmp     isr_common
isr_0A:         push    00Ah
                jmp     isr_common
isr_0B:         push    00Bh
                jmp     isr_common
isr_0C:         push    00Ch
                jmp     isr_common
isr_0D:         push    00Dh
                jmp     isr_common
isr_0E:         push    00Eh
                jmp     isr_common
isr_0F:         push    0
                push    00Fh
                jmp     isr_common
isr_10:         push    0
                push    010h
                jmp     isr_common
isr_11:         push    011h
                jmp     isr_common
isr_12:         push    0
                push    012h
                jmp     isr_common
isr_13:         push    0
                push    013h
                jmp     isr_common
isr_14:         push    0
                push    014h
                jmp     isr_common
isr_15:         push    0
                push    015h
                jmp     isr_common
isr_16:         push    0
                push    016h
                jmp     isr_common
isr_17:         push    0
                push    017h
                jmp     isr_common
isr_18:         push    0
                push    018h
                jmp     isr_common
isr_19:         push    0
                push    019h
                jmp     isr_common
isr_1A:         push    0
                push    01Ah
                jmp     isr_common
isr_1B:         push    0
                push    01Bh
                jmp     isr_common
isr_1C:         push    0
                push    01Ch
                jmp     isr_common
isr_1D:         push    0
                push    01Dh
                jmp     isr_common
isr_1E:         push    0
                push    01Eh
                jmp     isr_common
isr_1F:         push    0
                push    01Fh
                jmp     isr_common
isr_20:         push    0
                push    020h
                jmp     isr_common
isr_21:         push    0
                push    021h
                jmp     isr_common
isr_22:         push    0
                push    022h
                jmp     isr_common
isr_23:         push    0
                push    023h
                jmp     isr_common
isr_24:         push    0
                push    024h
                jmp     isr_common
isr_25:         push    0
                push    025h
                jmp     isr_common
isr_26:         push    0
                push    026h
                jmp     isr_common
isr_27:         push    0
                push    027h
                jmp     isr_common
isr_28:         push    0
                push    028h
                jmp     isr_common
isr_29:         push    0
                push    029h
                jmp     isr_common
isr_2A:         push    0
                push    02Ah
                jmp     isr_common
isr_2B:         push    0
                push    02Bh
                jmp     isr_common
isr_2C:         push    0
                push    02Ch
                jmp     isr_common
isr_2D:         push    0
                push    02Dh
                jmp     isr_common
isr_2E:         push    0
                push    02Eh
                jmp     isr_common
isr_2F:         push    0
                push    02Fh
                jmp     isr_common
isr_30:         push    0
                push    030h
                jmp     isr_common
isr_31:         push    0
                push    031h
                jmp     isr_common
isr_32:         push    0
                push    032h
                jmp     isr_common
isr_33:         push    0
                push    033h
                jmp     isr_common
isr_34:         push    0
                push    034h
                jmp     isr_common
isr_35:         push    0
                push    035h
                jmp     isr_common
isr_36:         push    0
                push    036h
                jmp     isr_common
isr_37:         push    0
                push    037h
                jmp     isr_common
isr_38:         push    0
                push    038h
                jmp     isr_common
isr_39:         push    0
                push    039h
                jmp     isr_common
isr_3A:         push    0
                push    03Ah
                jmp     isr_common
isr_3B:         push    0
                push    03Bh
                jmp     isr_common
isr_3C:         push    0
                push    03Ch
                jmp     isr_common
isr_3D:         push    0
                push    03Dh
                jmp     isr_common
isr_3E:         push    0
                push    03Eh
                jmp     isr_common
isr_3F:         push    0
                push    03Fh
                jmp     isr_common
isr_40:         push    0
                push    040h
                jmp     isr_common
isr_41:         push    0
                push    041h
                jmp     isr_common
isr_42:         push    0
                push    042h
                jmp     isr_common
isr_43:         push    0
                push    043h
                jmp     isr_common
isr_44:         push    0
                push    044h
                jmp     isr_common
isr_45:         push    0
                push    045h
                jmp     isr_common
isr_46:         push    0
                push    046h
                jmp     isr_common
isr_47:         push    0
                push    047h
                jmp     isr_common
isr_48:         push    0
                push    048h
                jmp     isr_common
isr_49:         push    0
                push    049h
                jmp     isr_common
isr_4A:         push    0
                push    04Ah
                jmp     isr_common
isr_4B:         push    0
                push    04Bh
                jmp     isr_common
isr_4C:         push    0
                push    04Ch
                jmp     isr_common
isr_4D:         push    0
                push    04Dh
                jmp     isr_common
isr_4E:         push    0
                push    04Eh
                jmp     isr_common
isr_4F:         push    0
                push    04Fh
                jmp     isr_common
isr_50:         push    0
                push    050h
                jmp     isr_common
isr_51:         push    0
                push    051h
                jmp     isr_common
isr_52:         push    0
                push    052h
                jmp     isr_common
isr_53:         push    0
                push    053h
                jmp     isr_common
isr_54:         push    0
                push    054h
                jmp     isr_common
isr_55:         push    0
                push    055h
                jmp     isr_common
isr_56:         push    0
                push    056h
                jmp     isr_common
isr_57:         push    0
                push    057h
                jmp     isr_common
isr_58:         push    0
                push    058h
                jmp     isr_common
isr_59:         push    0
                push    059h
                jmp     isr_common
isr_5A:         push    0
                push    05Ah
                jmp     isr_common
isr_5B:         push    0
                push    05Bh
                jmp     isr_common
isr_5C:         push    0
                push    05Ch
                jmp     isr_common
isr_5D:         push    0
                push    05Dh
                jmp     isr_common
isr_5E:         push    0
                push    05Eh
                jmp     isr_common
isr_5F:         push    0
                push    05Fh
                jmp     isr_common
isr_60:         push    0
                push    060h
                jmp     isr_common
isr_61:         push    0
                push    061h
                jmp     isr_common
isr_62:         push    0
                push    062h
                jmp     isr_common
isr_63:         push    0
                push    063h
                jmp     isr_common
isr_64:         push    0
                push    064h
                jmp     isr_common
isr_65:         push    0
                push    065h
                jmp     isr_common
isr_66:         push    0
                push    066h
                jmp     isr_common
isr_67:         push    0
                push    067h
                jmp     isr_common
isr_68:         push    0
                push    068h
                jmp     isr_common
isr_69:         push    0
                push    069h
                jmp     isr_common
isr_6A:         push    0
                push    06Ah
                jmp     isr_common
isr_6B:         push    0
                push    06Bh
                jmp     isr_common
isr_6C:         push    0
                push    06Ch
                jmp     isr_common
isr_6D:         push    0
                push    06Dh
                jmp     isr_common
isr_6E:         push    0
                push    06Eh
                jmp     isr_common
isr_6F:         push    0
                push    06Fh
                jmp     isr_common
isr_70:         push    0
                push    070h
                jmp     isr_common
isr_71:         push    0
                push    071h
                jmp     isr_common
isr_72:         push    0
                push    072h
                jmp     isr_common
isr_73:         push    0
                push    073h
                jmp     isr_common
isr_74:         push    0
                push    074h
                jmp     isr_common
isr_75:         push    0
                push    075h
                jmp     isr_common
isr_76:         push    0
                push    076h
                jmp     isr_common
isr_77:         push    0
                push    077h
                jmp     isr_common
isr_78:         push    0
                push    078h
                jmp     isr_common
isr_79:         push    0
                push    079h
                jmp     isr_common
isr_7A:         push    0
                push    07Ah
                jmp     isr_common
isr_7B:         push    0
                push    07Bh
                jmp     isr_common
isr_7C:         push    0
                push    07Ch
                jmp     isr_common
isr_7D:         push    0
                push    07Dh
                jmp     isr_common
isr_7E:         push    0
                push    07Eh
                jmp     isr_common
isr_7F:         push    0
                push    07Fh
                jmp     isr_common
isr_80:         push    0
                push    080h
                jmp     isr_common
isr_81:         push    0
                push    081h
                jmp     isr_common
isr_82:         push    0
                push    082h
                jmp     isr_common
isr_83:         push    0
                push    083h
                jmp     isr_common
isr_84:         push    0
                push    084h
                jmp     isr_common
isr_85:         push    0
                push    085h
                jmp     isr_common
isr_86:         push    0
                push    086h
                jmp     isr_common
isr_87:         push    0
                push    087h
                jmp     isr_common
isr_88:         push    0
                push    088h
                jmp     isr_common
isr_89:         push    0
                push    089h
                jmp     isr_common
isr_8A:         push    0
                push    08Ah
                jmp     isr_common
isr_8B:         push    0
                push    08Bh
                jmp     isr_common
isr_8C:         push    0
                push    08Ch
                jmp     isr_common
isr_8D:         push    0
                push    08Dh
                jmp     isr_common
isr_8E:         push    0
                push    08Eh
                jmp     isr_common
isr_8F:         push    0
                push    08Fh
                jmp     isr_common
isr_90:         push    0
                push    090h
                jmp     isr_common
isr_91:         push    0
                push    091h
                jmp     isr_common
isr_92:         push    0
                push    092h
                jmp     isr_common
isr_93:         push    0
                push    093h
                jmp     isr_common
isr_94:         push    0
                push    094h
                jmp     isr_common
isr_95:         push    0
                push    095h
                jmp     isr_common
isr_96:         push    0
                push    096h
                jmp     isr_common
isr_97:         push    0
                push    097h
                jmp     isr_common
isr_98:         push    0
                push    098h
                jmp     isr_common
isr_99:         push    0
                push    099h
                jmp     isr_common
isr_9A:         push    0
                push    09Ah
                jmp     isr_common
isr_9B:         push    0
                push    09Bh
                jmp     isr_common
isr_9C:         push    0
                push    09Ch
                jmp     isr_common
isr_9D:         push    0
                push    09Dh
                jmp     isr_common
isr_9E:         push    0
                push    09Eh
                jmp     isr_common
isr_9F:         push    0
                push    09Fh
                jmp     isr_common
isr_A0:         push    0
                push    0A0h
                jmp     isr_common
isr_A1:         push    0
                push    0A1h
                jmp     isr_common
isr_A2:         push    0
                push    0A2h
                jmp     isr_common
isr_A3:         push    0
                push    0A3h
                jmp     isr_common
isr_A4:         push    0
                push    0A4h
                jmp     isr_common
isr_A5:         push    0
                push    0A5h
                jmp     isr_common
isr_A6:         push    0
                push    0A6h
                jmp     isr_common
isr_A7:         push    0
                push    0A7h
                jmp     isr_common
isr_A8:         push    0
                push    0A8h
                jmp     isr_common
isr_A9:         push    0
                push    0A9h
                jmp     isr_common
isr_AA:         push    0
                push    0AAh
                jmp     isr_common
isr_AB:         push    0
                push    0ABh
                jmp     isr_common
isr_AC:         push    0
                push    0ACh
                jmp     isr_common
isr_AD:         push    0
                push    0ADh
                jmp     isr_common
isr_AE:         push    0
                push    0AEh
                jmp     isr_common
isr_AF:         push    0
                push    0AFh
                jmp     isr_common
isr_B0:         push    0
                push    0B0h
                jmp     isr_common
isr_B1:         push    0
                push    0B1h
                jmp     isr_common
isr_B2:         push    0
                push    0B2h
                jmp     isr_common
isr_B3:         push    0
                push    0B3h
                jmp     isr_common
isr_B4:         push    0
                push    0B4h
                jmp     isr_common
isr_B5:         push    0
                push    0B5h
                jmp     isr_common
isr_B6:         push    0
                push    0B6h
                jmp     isr_common
isr_B7:         push    0
                push    0B7h
                jmp     isr_common
isr_B8:         push    0
                push    0B8h
                jmp     isr_common
isr_B9:         push    0
                push    0B9h
                jmp     isr_common
isr_BA:         push    0
                push    0BAh
                jmp     isr_common
isr_BB:         push    0
                push    0BBh
                jmp     isr_common
isr_BC:         push    0
                push    0BCh
                jmp     isr_common
isr_BD:         push    0
                push    0BDh
                jmp     isr_common
isr_BE:         push    0
                push    0BEh
                jmp     isr_common
isr_BF:         push    0
                push    0BFh
                jmp     isr_common
isr_C0:         push    0
                push    0C0h
                jmp     isr_common
isr_C1:         push    0
                push    0C1h
                jmp     isr_common
isr_C2:         push    0
                push    0C2h
                jmp     isr_common
isr_C3:         push    0
                push    0C3h
                jmp     isr_common
isr_C4:         push    0
                push    0C4h
                jmp     isr_common
isr_C5:         push    0
                push    0C5h
                jmp     isr_common
isr_C6:         push    0
                push    0C6h
                jmp     isr_common
isr_C7:         push    0
                push    0C7h
                jmp     isr_common
isr_C8:         push    0
                push    0C8h
                jmp     isr_common
isr_C9:         push    0
                push    0C9h
                jmp     isr_common
isr_CA:         push    0
                push    0CAh
                jmp     isr_common
isr_CB:         push    0
                push    0CBh
                jmp     isr_common
isr_CC:         push    0
                push    0CCh
                jmp     isr_common
isr_CD:         push    0
                push    0CDh
                jmp     isr_common
isr_CE:         push    0
                push    0CEh
                jmp     isr_common
isr_CF:         push    0
                push    0CFh
                jmp     isr_common
isr_D0:         push    0
                push    0D0h
                jmp     isr_common
isr_D1:         push    0
                push    0D1h
                jmp     isr_common
isr_D2:         push    0
                push    0D2h
                jmp     isr_common
isr_D3:         push    0
                push    0D3h
                jmp     isr_common
isr_D4:         push    0
                push    0D4h
                jmp     isr_common
isr_D5:         push    0
                push    0D5h
                jmp     isr_common
isr_D6:         push    0
                push    0D6h
                jmp     isr_common
isr_D7:         push    0
                push    0D7h
                jmp     isr_common
isr_D8:         push    0
                push    0D8h
                jmp     isr_common
isr_D9:         push    0
                push    0D9h
                jmp     isr_common
isr_DA:         push    0
                push    0DAh
                jmp     isr_common
isr_DB:         push    0
                push    0DBh
                jmp     isr_common
isr_DC:         push    0
                push    0DCh
                jmp     isr_common
isr_DD:         push    0
                push    0DDh
                jmp     isr_common
isr_DE:         push    0
                push    0DEh
                jmp     isr_common
isr_DF:         push    0
                push    0DFh
                jmp     isr_common
isr_E0:         push    0
                push    0E0h
                jmp     isr_common
isr_E1:         push    0
                push    0E1h
                jmp     isr_common
isr_E2:         push    0
                push    0E2h
                jmp     isr_common
isr_E3:         push    0
                push    0E3h
                jmp     isr_common
isr_E4:         push    0
                push    0E4h
                jmp     isr_common
isr_E5:         push    0
                push    0E5h
                jmp     isr_common
isr_E6:         push    0
                push    0E6h
                jmp     isr_common
isr_E7:         push    0
                push    0E7h
                jmp     isr_common
isr_E8:         push    0
                push    0E8h
                jmp     isr_common
isr_E9:         push    0
                push    0E9h
                jmp     isr_common
isr_EA:         push    0
                push    0EAh
                jmp     isr_common
isr_EB:         push    0
                push    0EBh
                jmp     isr_common
isr_EC:         push    0
                push    0ECh
                jmp     isr_common
isr_ED:         push    0
                push    0EDh
                jmp     isr_common
isr_EE:         push    0
                push    0EEh
                jmp     isr_common
isr_EF:         push    0
                push    0EFh
                jmp     isr_common
isr_F0:         push    0
                push    0F0h
                jmp     isr_common
isr_F1:         push    0
                push    0F1h
                jmp     isr_common
isr_F2:         push    0
                push    0F2h
                jmp     isr_common
isr_F3:         push    0
                push    0F3h
                jmp     isr_common
isr_F4:         push    0
                push    0F4h
                jmp     isr_common
isr_F5:         push    0
                push    0F5h
                jmp     isr_common
isr_F6:         push    0
                push    0F6h
                jmp     isr_common
isr_F7:         push    0
                push    0F7h
                jmp     isr_common
isr_F8:         push    0
                push    0F8h
                jmp     isr_common
isr_F9:         push    0
                push    0F9h
                jmp     isr_common
isr_FA:         push    0
                push    0FAh
                jmp     isr_common
isr_FB:         push    0
                push    0FBh
                jmp     isr_common
isr_FC:         push    0
                push    0FCh
                jmp     isr_common
isr_FD:         push    0
                push    0FDh
                jmp     isr_common
isr_FE:         push    0
                push    0FEh
                jmp     isr_common
isr_FF:         push    0
                push    0FFh
                jmp     isr_common

isr_common:     pushad
                push    ds
                push    es
                mov     ax, SEL_DATA
                mov     ds, ax
                mov     ax, SEL_FLAT
                mov     es, ax
                mov     ebp, esp
                cld
                test    dword ptr [ebp+FR_EFL], F_VM
                jz      isr_ring0
                call    v86_event
isr_ret:        pop     es
                pop     ds
                popad
                add     esp, 8
                iretd
isr_ring0:      ; interruption pendant le moniteur : seulement des IRQ, pendant HLT
                mov     eax, [ebp+FR_VEC]
                sub     eax, PIC_M
                cmp     eax, 16
                jae     panic
                cmp     eax, 1
                je      ir0_kbd
                bts     word ptr [pending], ax
                jmp     isr_ret
ir0_kbd:        call    kbd_capture
                jmp     isr_ret

; --------------------------------------------- evenement venant d'une console
v86_event:      mov     byte ptr [at28], 0
                mov     eax, [ebp+FR_VEC]
                mov     ecx, eax
                sub     ecx, PIC_M
                cmp     ecx, 16
                jb      ev_irq
                cmp     eax, 13
                je      ev_gp
                cmp     eax, 0
                je      ev_reflect
                cmp     eax, 1
                je      ev_reflect
                cmp     eax, 2
                je      ev_reflect
                cmp     eax, 5
                je      ev_reflect
                cmp     eax, 6
                je      ev_reflect
                cmp     eax, 7
                je      ev_reflect
                jmp     panic
ev_reflect:     call    reflect
                jmp     ev_done
ev_irq:         cmp     ecx, 1
                je      ev_kbd
                bts     word ptr [pending], cx
                jmp     ev_irq0
ev_kbd:         call    kbd_capture
                mov     ecx, 1
ev_irq0:
                IFDEF   DEBUGLINE
                cmp     ecx, 0
                jne     ev_nodbg
                call    dbg_line
ev_nodbg:
                ENDIF
                cmp     ecx, 0                  ; horloge : tour de la suivante
                jne     ev_nokt
                cmp     byte ptr [kb_busy], 0   ; securite : un gestionnaire du
                je      ev_nokt                 ; clavier qui ne revient pas par
                inc     byte ptr [kb_ticks]     ; IRET (programme qui change de
                cmp     byte ptr [kb_ticks], 9  ; pile) ne bloque pas les
                jb      ev_nokt                 ; changements de console plus
                mov     byte ptr [kb_busy], 0   ; d'une demi-seconde
ev_nokt:        cmp     ecx, 0
                jne     ev_irq2
                cmp     byte ptr [n_active], 1
                jbe     ev_irq2
                mov     byte ptr [sw_due], 1
ev_irq2:        cmp     ecx, 1                  ; clavier pour une autre console
                jne     ev_done
                test    word ptr [pending], 2
                jz      ev_done
                mov     al, [cur]
                cmp     al, [fg]
                je      ev_done
                mov     byte ptr [sw_due], 1
                jmp     ev_done
ev_gp:
                IFDEF   DEBUGLINE
                inc     word ptr [dbg_gp]
                ENDIF
                call    gp_v86
ev_done:        call    deliver
                call    maybe_switch
                ret

; IRQ en attente, si la console accepte les interruptions. Le clavier (IRQ 1)
; ne va qu'a la console au premier plan.
deliver:        cmp     byte ptr [gone], 0
                jne     dl_ret
                cmp     byte ptr [vm_if], 0
                je      dl_ret
                movzx   eax, word ptr [pending]
                mov     cl, [cur]
                cmp     cl, [fg]
                je      dl_any
                and     eax, not 2
dl_any:         bsf     eax, eax
                jz      dl_ret
                btr     word ptr [pending], ax
                cmp     eax, 1
                jne     dl_go
                ; clavier : l'octet suivant de la file devient celui du port 60h
                cmp     byte ptr [v_isr1], 0
                jne     dl_ret
                call    kq_pop
                jc      dl_ret
                mov     [kb_byte], al
                mov     byte ptr [kb_valid], 1
                mov     byte ptr [v_isr1], 1
                mov     byte ptr [obf_shown], 0
                mov     eax, 1
                call    irq_vec
                call    reflect
                ; le gestionnaire du clavier est en cours jusqu'a son IRET
                ; (pas seulement jusqu'a sa fin d'interruption) : on retient
                ; la pile sur laquelle il reviendra
                mov     eax, [ebp+FR_ESP]
                mov     [kb_hsp], ax
                mov     ax, word ptr [ebp+FR_SS]
                mov     [kb_hss], ax
                mov     al, [cur]
                mov     [kb_con], al
                mov     byte ptr [kb_ticks], 0
                mov     byte ptr [kb_busy], 1
                ret
dl_go:          call    irq_vec
                call    reflect
dl_ret:         ret

irq_vec:        cmp     eax, 8
                jae     iv_slave
                add     eax, 08h
                ret
iv_slave:       add     eax, 70h-8
                ret

; ------------------------------------------------- changement de console
; Seulement a un moment sur : IF virtuel a 1, ErrorMode = 0, InDOS = 0 (ou 1
; si DOS est au repos dans INT 28h), BIOS video/disque libres, et aucune IRQ
; en cours de traitement par la console (en dehors de celles qu'on garde en
; attente).
maybe_switch:   cmp     byte ptr [sw_due], 0
                je      ms_ret
                cmp     byte ptr [gone], 0
                jne     ms_go
                cmp     byte ptr [n_active], 1
                ja      ms_check
                mov     byte ptr [sw_due], 0
ms_ret:         ret
ms_check:       cmp     byte ptr [at28], 0      ; entree dans INT 28h : point sur,
                jne     ms_if                   ; meme si l'INT vient de couper IF
                cmp     byte ptr [vm_if], 0
                je      ms_ret
ms_if:
                mov     ebx, [p_sda]
                cmp     byte ptr es:[ebx], 0    ; ErrorMode
                jne     ms_ret
                mov     al, es:[ebx+1]          ; InDOS
                cmp     al, 0
                je      ms_dosok
                cmp     al, 1
                jne     ms_ret
                cmp     byte ptr [at28], 0
                je      ms_ret
ms_dosok:       cmp     byte ptr [v_isr1], 0    ; clavier en cours de traitement
                jne     ms_ret
                cmp     byte ptr [kb_busy], 0   ; (jusqu'a l'IRET du gestionnaire :
                je      ms_kbok                 ; KEYB finit son travail, et
                mov     al, [cur]               ; remet a zero l'indicateur E0,
                cmp     al, [kb_con]            ; apres sa fin d'interruption)
                je      ms_ret
ms_kbok:
                mov     ax, word ptr [ebp+FR_CS]
                cmp     ax, [p_xms_seg]         ; au milieu d'un appel a HIMEM
                je      ms_ret
                mov     ebx, [p_busy]
                cmp     byte ptr es:[ebx], 0
                jne     ms_ret
                ; IRQ en service dans le PIC, hors celles qu'on retient
                mov     al, 0Bh
                out     20h, al
                in      al, 20h
                mov     ah, al
                mov     al, 0Ah
                out     20h, al
                mov     cl, byte ptr [pending]
                not     cl
                and     ah, cl
                test    ah, not 4
                jnz     ms_ret
                test    ah, 4
                jz      ms_go
                mov     al, 0Bh
                out     0A0h, al
                in      al, 0A0h
                mov     ah, al
                mov     al, 0Ah
                out     0A0h, al
                mov     cl, byte ptr [pending+1]
                not     cl
                test    ah, cl
                jnz     ms_ret
ms_go:          ; console suivante : celle du premier plan si le clavier
                ; l'attend, sinon la suivante active
                mov     byte ptr [sw_due], 0
                movzx   eax, byte ptr [fg]
                test    word ptr [pending], 2
                jz      ms_rr
                cmp     al, [cur]
                jne     ms_have
ms_rr:          movzx   eax, byte ptr [cur]
                mov     ecx, NVM
ms_next:        inc     eax
                cmp     eax, NVM
                jb      ms_n1
                xor     eax, eax
ms_n1:          imul    ebx, eax, V_SIZE
                cmp     byte ptr [vms+ebx+V_STATE], 0
                jne     ms_have
                loop    ms_next
                ret                             ; personne d'autre
ms_have:        cmp     al, [cur]
                je      ms_ret
                call    switch_to
                ret

; EAX = console cible. Sauve la console courante (sauf si elle vient de finir)
; et charge la cible dans le cadre de pile : le IRETD repartira dans la cible.
switch_to:      push    eax
                movzx   ebx, byte ptr [cur]
                imul    ebx, ebx, V_SIZE
                add     ebx, offset vms
                cmp     byte ptr [gone], 0
                jne     sw_load
                call    save_vm
sw_load:        mov     byte ptr [gone], 0
                pop     eax
                mov     [cur], al
                imul    ebx, eax, V_SIZE
                add     ebx, offset vms
                call    load_vm
                call    deliver
                ret

; EBX = console : sauvegarde de son etat
save_vm:        ; registres
                lea     esi, [ebp+FR_EDI]
                lea     edi, [ebx+V_REGS]
                push    es
                push    ds
                pop     es
                mov     ecx, FR_NREG
                rep     movsd
                pop     es
                mov     al, [vm_if]
                mov     [ebx+V_IF], al
                mov     al, [vm_hi]
                mov     [ebx+V_HI], al
                mov     al, [a20_on]
                mov     [ebx+V_A20], al
                ; SDA : minimale si DOS est libre, complete sinon
                ; (toujours complete : DOS laisse dans la zone longue des
                ; variables qu'il ne reinitialise pas, ex. le controle du ^C)
                mov     edi, [ebx+V_STA]
                mov     byte ptr [ebx+V_FULL], 1
                mov     esi, [p_sda_full]
                mov     ecx, [p_sda_flen]
                call    flat_copy
                mov     esi, [p_cds]
                mov     edi, [ebx+V_STA]
                add     edi, ST_CDS
                mov     ecx, [p_cds_len]
                call    flat_copy
                xor     esi, esi
                mov     edi, [ebx+V_STA]
                add     edi, ST_IVT
                mov     ecx, 400h
                call    flat_copy
                mov     esi, 400h
                mov     edi, [ebx+V_STA]
                add     edi, ST_BDA
                mov     ecx, 100h
                call    flat_copy
                ret

; EBX = console : chargement de son etat (la console doit avoir ete sauvee
; ou preparee par new_vm)
load_vm:        mov     eax, [ebx+V_PT0]
                mov     [pt0_cur], eax
                ; A20 de la console (HIMEM ne la gere plus : voir xms_hook)
                mov     al, [ebx+V_A20]
                mov     [a20_on], al
                cmp     byte ptr [a20_on], 0
                jne     lv_a20on
                call    map_hma
                jmp     lv_cr3
lv_a20on:       call    unmap_hma
lv_cr3:         mov     eax, [ebx+V_PD]
                mov     cr3, eax
                mov     esi, [ebx+V_STA]
                cmp     byte ptr [ebx+V_FULL], 0
                je      lv_min
                mov     edi, [p_sda_full]
                mov     ecx, [p_sda_flen]
                jmp     lv_sda
lv_min:         add     esi, [p_sda_pre]
                mov     edi, [p_sda]
                mov     ecx, [p_sda_min]
lv_sda:         call    flat_copy
                mov     esi, [ebx+V_STA]
                add     esi, ST_CDS
                mov     edi, [p_cds]
                mov     ecx, [p_cds_len]
                call    flat_copy
                mov     esi, [ebx+V_STA]
                add     esi, ST_IVT
                xor     edi, edi
                mov     ecx, 400h
                call    flat_copy
                ; zone BIOS : clavier et video seulement (le reste, dont le
                ; compteur d'horloge et l'etat des disques, est commun)
                mov     esi, [ebx+V_STA]
                add     esi, ST_BDA
                push    ebx
                ; les verrouillages (Maj, Num, Defil) sont ceux du clavier,
                ; donc de la machine entiere : on garde les actuels
                mov     al, es:[417h]
                and     al, 70h
                mov     ah, es:[497h]
                and     ah, 07h
                push    eax
                mov     edx, offset bda_parts
lv_bda:         movzx   eax, word ptr [edx]
                test    eax, eax
                jz      lv_bda_done
                movzx   ecx, word ptr [edx+2]
                push    esi
                add     esi, eax
                lea     edi, [eax+400h]
                call    flat_copy
                pop     esi
                add     edx, 4
                jmp     lv_bda
lv_bda_done:    pop     eax
                and     byte ptr es:[417h], not 70h
                or      es:[417h], al
                and     byte ptr es:[497h], not 07h
                or      es:[497h], ah
                pop     ebx
                mov     al, [ebx+V_IF]
                mov     [vm_if], al
                mov     al, [ebx+V_HI]
                mov     [vm_hi], al
                ; registres
                lea     esi, [ebx+V_REGS]
                lea     edi, [ebp+FR_EDI]
                push    es
                push    ds
                pop     es
                mov     ecx, FR_NREG
                rep     movsd
                pop     es
                ret

; positions (dans la zone BIOS 0040:0000) et longueurs echangees
bda_parts       dw      17h, 27h                ; clavier : etats et tampon
                dw      49h, 1Eh                ; video
                dw      80h, 0Bh                ; tampon clavier, lignes video...
                dw      96h, 2                  ; clavier etendu
                dw      0, 0

; Copie ECX octets de ES:ESI vers ES:EDI (adresses lineaires)
flat_copy:      push    ds
                push    eax
                mov     ax, SEL_FLAT
                mov     ds, ax
                rep     movsb
                pop     eax
                pop     ds
                ret

; ----------------------------------------- creation / premier plan / fin
; Nouvelle console : -> EAX = numero, CF = 1 si aucune libre
new_vm:         mov     ecx, 1
nv_find:        imul    ebx, ecx, V_SIZE
                cmp     byte ptr [vms+ebx+V_STATE], 0
                je      nv_found
                inc     ecx
                cmp     ecx, NVM
                jb      nv_find
                stc
                ret
nv_found:       jmp     nv_at
; ECX = numero de la console a creer (libre)
new_vm_at:      imul    ebx, ecx, V_SIZE
nv_at:          add     ebx, offset vms
                push    ecx
                ; PT0 : copie de celle de la console 1 (identite), puis zone
                ; privee et video privee
                mov     esi, dword ptr [vms+V_PT0]
                mov     edi, [ebx+V_PT0]
                mov     ecx, 1024
                call    flat_copy4
                mov     edi, [ebx+V_PT0]
                mov     eax, [p_reg_lin]
                shr     eax, 12
                lea     edi, [edi+eax*4]
                mov     ecx, [p_reg_len]
                shr     ecx, 12
                mov     eax, [ebx+V_REG]
                or      eax, 7
nv_pr:          mov     es:[edi], eax
                add     edi, 4
                add     eax, 4096
                loop    nv_pr
                mov     edi, [ebx+V_PT0]
                mov     eax, [ebx+V_VID]
                call    map_video
                ; HMA : comme l'A20 ouverte
                mov     edi, [ebx+V_PT0]
                add     edi, 100h*4
                mov     eax, 100000h + 7
                mov     ecx, 16
nv_hma:         mov     es:[edi], eax
                add     edi, 4
                add     eax, 4096
                loop    nv_hma
                mov     byte ptr [ebx+V_A20], 1
                mov     byte ptr [ebx+V_XG], 1
                mov     byte ptr [ebx+V_XL], 0
                call    build_pd
                ; zone privee : un seul bloc libre
                mov     edi, [ebx+V_REG]
                mov     esi, offset p_mcb
                mov     ecx, 16
nv_mcb:         lodsb
                mov     es:[edi], al
                inc     edi
                loop    nv_mcb
                ; ecran vide
                mov     edi, [ebx+V_VID]
                mov     eax, 07200720h
                mov     ecx, 8192
                rep     stosd
                ; CRTC : comme la console 1, curseur en haut a gauche
                push    es
                push    ds
                pop     es
                mov     esi, offset vms+V_CRTC
                lea     edi, [ebx+V_CRTC]
                mov     ecx, 32
                rep     movsb
                pop     es
                mov     word ptr [ebx+V_CRTC+0Eh], 0
                mov     byte ptr [ebx+V_CIDX], 0Eh
                ; etat DOS propre, vecteurs propres, zone BIOS de la courante
                mov     esi, offset snap_sda
                add     esi, [p_base]
                mov     edi, [ebx+V_STA]
                mov     ecx, [p_sda_flen]
                call    flat_copy
                mov     esi, offset snap_cds
                add     esi, [p_base]
                mov     edi, [ebx+V_STA]
                add     edi, ST_CDS
                mov     ecx, [p_cds_len]
                call    flat_copy
                mov     esi, offset snap_ivt
                add     esi, [p_base]
                mov     edi, [ebx+V_STA]
                add     edi, ST_IVT
                mov     ecx, 400h
                call    flat_copy
                mov     esi, 400h
                mov     edi, [ebx+V_STA]
                add     edi, ST_BDA
                mov     ecx, 100h
                call    flat_copy
                mov     edi, [ebx+V_STA]
                add     edi, ST_BDA
                mov     word ptr es:[edi+1Ah], 1Eh      ; tampon clavier vide
                mov     word ptr es:[edi+1Ch], 1Eh
                mov     word ptr es:[edi+17h], 0        ; Maj, Ctrl, Alt...
                mov     word ptr es:[edi+50h], 0        ; curseur page 0
                mov     word ptr es:[edi+80h], 1Eh      ; debut et fin du
                mov     word ptr es:[edi+82h], 3Eh      ; tampon clavier
                mov     byte ptr [ebx+V_FULL], 1
                ; registres de depart : code de demarrage du chargeur
                pop     ecx
                push    ecx
                lea     edi, [ebx+V_REGS]
                push    es
                push    ds
                pop     es
                push    edi
                xor     eax, eax
                mov     ecx, FR_NREG
                rep     stosd
                pop     edi
                pop     es
                pop     ecx
                push    ecx
                mov     [edi+FR_EAX-FR_EDI], ecx
                movzx   eax, [p_stub_ip]
                mov     [edi+FR_EIP-FR_EDI], eax
                movzx   eax, [p_stub_cs]
                mov     [edi+FR_CS-FR_EDI], eax
                mov     [edi+FR_SS-FR_EDI], eax
                mov     [edi+FR_VES-FR_EDI], eax
                mov     [edi+FR_VDS-FR_EDI], eax
                mov     [edi+FR_VFS-FR_EDI], eax
                mov     [edi+FR_VGS-FR_EDI], eax
                mov     dword ptr [edi+FR_EFL-FR_EDI], F_VM or F_IF or 2
                ; pile : fin du bloc PSP racine de la console, en segment SS
                movzx   eax, [p_root_seg]
                mov     edx, ecx
                dec     edx
                imul    edx, edx, 30h
                add     eax, edx                ; segment du PSP racine
                movzx   edx, [p_stub_cs]
                sub     eax, edx
                shl     eax, 4
                add     eax, 30h*16 - 2         ; haut de la pile, par rapport a SS
                mov     [edi+FR_ESP-FR_EDI], eax
                mov     byte ptr [ebx+V_IF], 1
                mov     byte ptr [ebx+V_HI], 0
                mov     byte ptr [ebx+V_STATE], 1
                inc     byte ptr [n_active]
                pop     eax
                clc
                ret

; Copie ECX doubles mots de ES:ESI vers ES:EDI
flat_copy4:     push    ds
                push    eax
                mov     ax, SEL_FLAT
                mov     ds, ax
                rep     movsd
                pop     eax
                pop     ds
                ret

; EDI = PT0, EAX = adresse physique des 32 Ko de B8000h
map_video:      push    ecx
                push    edi
                or      eax, 7
                add     edi, 0B8h*4
                mov     ecx, 8
mvd_l:          mov     es:[edi], eax
                add     edi, 4
                add     eax, 4096
                loop    mvd_l
                pop     edi
                pop     ecx
                ret

; EAX = nouvelle console au premier plan (active)
set_fg:         cmp     al, [fg]
                je      sf_ret
                push    eax
                ; ancien premier plan : la vraie memoire video va dans son tampon
                movzx   ebx, byte ptr [fg]
                imul    ebx, ebx, V_SIZE
                add     ebx, offset vms
                cmp     byte ptr [ebx+V_STATE], 0
                je      sf_nosave
                mov     esi, LINALIAS + 0B8000h
                mov     edi, [ebx+V_VID]
                mov     ecx, 8192
                call    flat_copy4
                mov     edi, [ebx+V_PT0]
                mov     eax, [ebx+V_VID]
                call    map_video
sf_nosave:      pop     eax
                mov     [fg], al
                imul    ebx, eax, V_SIZE
                add     ebx, offset vms
                mov     esi, [ebx+V_VID]
                mov     edi, LINALIAS + 0B8000h
                mov     ecx, 8192
                call    flat_copy4
                mov     edi, [ebx+V_PT0]
                mov     eax, 0B8000h
                call    map_video
                mov     eax, cr3
                mov     cr3, eax
                ; registres du curseur de la console
                mov     edx, 3D4h
                mov     ecx, 0Ah
sf_crtc:        mov     al, cl
                out     dx, al
                inc     edx
                mov     al, byte ptr [ebx+V_CRTC+ecx]
                out     dx, al
                dec     edx
                inc     ecx
                cmp     ecx, 10h
                jb      sf_crtc
                mov     al, [ebx+V_CIDX]
                out     dx, al
sf_ret:         ret

; Appels au moniteur : INT 15h AX=4D44h ("MD"), BX = fonction
hypercall:      mov     eax, [ebp+FR_EBX]
                and     eax, 0FFFFh
                and     dword ptr [ebp+FR_EFL], not F_CF
                cmp     eax, 0
                je      hc_ping
                cmp     eax, 1
                je      hc_new
                cmp     eax, 2
                je      hc_fg
                cmp     eax, 3
                je      hc_exit
                cmp     eax, 4
                je      hc_a20
hc_err:         or      dword ptr [ebp+FR_EFL], F_CF
                ret
; XMS 03h-07h pour la console courante (CL = fonction) -> AX
hc_a20:         call    cur_vm
                mov     al, byte ptr [ebp+FR_ECX]
                cmp     al, 3
                jne     ha_4
                mov     byte ptr [ebx+V_XG], 1
                jmp     ha_on
ha_4:           cmp     al, 4
                jne     ha_5
                mov     byte ptr [ebx+V_XG], 0
                jmp     ha_chk
ha_5:           cmp     al, 5
                jne     ha_6
                inc     byte ptr [ebx+V_XL]
                jmp     ha_on
ha_6:           cmp     al, 6
                jne     ha_7
                cmp     byte ptr [ebx+V_XL], 0
                je      ha_chk
                dec     byte ptr [ebx+V_XL]
ha_chk:         cmp     byte ptr [ebx+V_XG], 0
                jne     ha_ok
                cmp     byte ptr [ebx+V_XL], 0
                jne     ha_ok
                push    ebx
                xor     eax, eax
                call    set_a20
                pop     ebx
                jmp     ha_ok
ha_on:          push    ebx
                mov     eax, 1
                call    set_a20
                pop     ebx
ha_ok:          mov     word ptr [ebp+FR_EAX], 1
                ret
ha_7:           movzx   eax, byte ptr [a20_on]
                mov     word ptr [ebp+FR_EAX], ax
                ret
hc_ping:        mov     word ptr [ebp+FR_EAX], 4F4Bh    ; 'OK'
                xor     eax, eax
                mov     ecx, NVM
                mov     ebx, offset vms + (NVM-1)*V_SIZE
hc_pl:          shl     eax, 1
                cmp     byte ptr [ebx+V_STATE], 0
                je      hc_p0
                or      eax, 1
hc_p0:          sub     ebx, V_SIZE
                loop    hc_pl
                mov     word ptr [ebp+FR_ECX], ax       ; consoles actives
                mov     al, [cur]
                mov     ah, [fg]
                mov     word ptr [ebp+FR_EDX], ax
                ret
hc_new:         call    new_vm
                jc      hc_err
                push    eax
                call    set_fg
                pop     eax
                inc     eax
                mov     word ptr [ebp+FR_EAX], ax
                mov     byte ptr [sw_due], 1
                ret
hc_fg:          mov     eax, [ebp+FR_ECX]
                and     eax, 0FFh
                cmp     eax, NVM
                jae     hc_err
                imul    ebx, eax, V_SIZE
                cmp     byte ptr [vms+ebx+V_STATE], 0
                je      hc_err
                call    set_fg
                mov     byte ptr [sw_due], 1
                ret
hc_exit:        movzx   eax, byte ptr [cur]
                test    eax, eax
                jz      hc_err                  ; la console 1 ne finit pas
                imul    ebx, eax, V_SIZE
                mov     byte ptr [vms+ebx+V_STATE], 0
                dec     byte ptr [n_active]
                cmp     al, [fg]
                jne     hc_ex1
                xor     eax, eax
                mov     [fg], al                ; son ecran n'est plus a sauver
                mov     ebx, offset vms
                mov     esi, [ebx+V_VID]
                mov     edi, LINALIAS + 0B8000h
                mov     ecx, 8192
                call    flat_copy4
                mov     edi, [ebx+V_PT0]
                mov     eax, 0B8000h
                call    map_video
                mov     edx, 3D4h
                mov     ecx, 0Ah
hc_crtc:        mov     al, cl
                out     dx, al
                inc     edx
                mov     al, byte ptr [ebx+V_CRTC+ecx]
                out     dx, al
                dec     edx
                inc     ecx
                cmp     ecx, 10h
                jb      hc_crtc
hc_ex1:         mov     byte ptr [gone], 1
                mov     byte ptr [sw_due], 1
                ret

; ----------------------------------------------- pile et drapeaux de la console
vm_push16:      push    ebx
                push    edx
                mov     edx, [ebp+FR_ESP]
                sub     edx, 2
                and     edx, 0FFFFh
                mov     [ebp+FR_ESP], edx
                movzx   ebx, word ptr [ebp+FR_SS]
                shl     ebx, 4
                add     ebx, edx
                mov     es:[ebx], ax
                pop     edx
                pop     ebx
                ret

vm_push32:      push    ebx
                push    edx
                mov     edx, [ebp+FR_ESP]
                sub     edx, 4
                and     edx, 0FFFFh
                mov     [ebp+FR_ESP], edx
                movzx   ebx, word ptr [ebp+FR_SS]
                shl     ebx, 4
                add     ebx, edx
                mov     es:[ebx], eax
                pop     edx
                pop     ebx
                ret

vm_pop16:       push    ebx
                push    edx
                mov     edx, [ebp+FR_ESP]
                and     edx, 0FFFFh
                movzx   ebx, word ptr [ebp+FR_SS]
                shl     ebx, 4
                add     ebx, edx
                movzx   eax, word ptr es:[ebx]
                add     edx, 2
                and     edx, 0FFFFh
                mov     [ebp+FR_ESP], edx
                pop     edx
                pop     ebx
                ret

vm_pop32:       push    ebx
                push    edx
                mov     edx, [ebp+FR_ESP]
                and     edx, 0FFFFh
                movzx   ebx, word ptr [ebp+FR_SS]
                shl     ebx, 4
                add     ebx, edx
                mov     eax, es:[ebx]
                add     edx, 4
                and     edx, 0FFFFh
                mov     [ebp+FR_ESP], edx
                pop     edx
                pop     ebx
                ret

vflags16:       mov     eax, [ebp+FR_EFL]
                and     eax, F_ARITH
                or      eax, 2
                cmp     byte ptr [vm_if], 0
                je      vf_noif
                or      eax, F_IF
vf_noif:        movzx   ecx, byte ptr [vm_hi]
                shl     ecx, 12
                or      eax, ecx
                ret

vflags32:       call    vflags16
                mov     ecx, [ebp+FR_EFL]
                and     ecx, F_EXT32
                or      eax, ecx
                ret

; EAX = drapeaux ecrits par la console (POPF, IRET), BL = 1 si 32 bits
set_vflags:     mov     ecx, [ebp+FR_EFL]
                and     ecx, not F_ARITH
                mov     edx, eax
                and     edx, F_ARITH
                or      ecx, edx
                cmp     bl, 0
                je      sv_16
                and     ecx, not F_EXT32
                mov     edx, eax
                and     edx, F_EXT32
                or      ecx, edx
sv_16:          or      ecx, F_VM or F_IF or 2
                and     ecx, not 3000h
                mov     [ebp+FR_EFL], ecx
                bt      eax, 9
                setc    byte ptr [vm_if]
                shr     eax, 12
                and     al, 7
                mov     [vm_hi], al
                ret

; Interruption vers la console : EAX = vecteur
reflect:        push    eax
                call    vflags16
                call    vm_push16
                mov     eax, [ebp+FR_CS]
                call    vm_push16
                mov     eax, [ebp+FR_EIP]
                call    vm_push16
                pop     eax
                mov     byte ptr [vm_if], 0
                and     dword ptr [ebp+FR_EFL], not F_TF
                movzx   ecx, word ptr es:[eax*4]
                mov     [ebp+FR_EIP], ecx
                movzx   ecx, word ptr es:[eax*4+2]
                mov     [ebp+FR_CS], ecx
                ret

; ----------------------------------------- faute de protection en mode V86
gp_v86:         movzx   esi, word ptr [ebp+FR_CS]
                shl     esi, 4
                movzx   eax, word ptr [ebp+FR_EIP]
                add     esi, eax
                xor     ecx, ecx
                xor     ebx, ebx
gp_pref:        mov     al, es:[esi+ecx]
                cmp     al, 66h
                je      gp_o32
                cmp     al, 67h
                je      gp_skip
                cmp     al, 0F3h
                je      gp_rep
                cmp     al, 0F2h
                je      gp_rep
                cmp     al, 0F0h
                je      gp_skip
                cmp     al, 26h
                je      gp_skip
                cmp     al, 2Eh
                je      gp_skip
                cmp     al, 36h
                je      gp_skip
                cmp     al, 3Eh
                je      gp_skip
                cmp     al, 64h
                je      gp_skip
                cmp     al, 65h
                je      gp_skip
                jmp     gp_op
gp_o32:         mov     bl, 1
                jmp     gp_skip
gp_rep:         mov     bh, 1
gp_skip:        inc     ecx
                cmp     ecx, 8
                jb      gp_pref
                jmp     panic
gp_op:          inc     ecx
                mov     [cur_op], al
                cmp     al, 0FAh
                je      op_cli
                cmp     al, 0FBh
                je      op_sti
                cmp     al, 9Ch
                je      op_pushf
                cmp     al, 9Dh
                je      op_popf
                cmp     al, 0CDh
                je      op_int
                cmp     al, 0CCh
                je      op_int3
                cmp     al, 0CEh
                je      op_into
                cmp     al, 0CFh
                je      op_iret
                cmp     al, 0F4h
                je      op_hlt
                cmp     al, 0E4h
                je      op_in_imm
                cmp     al, 0E5h
                je      op_in_imm
                cmp     al, 0E6h
                je      op_out_imm
                cmp     al, 0E7h
                je      op_out_imm
                cmp     al, 0ECh
                je      op_in_dx
                cmp     al, 0EDh
                je      op_in_dx
                cmp     al, 0EEh
                je      op_out_dx
                cmp     al, 0EFh
                je      op_out_dx
                cmp     al, 0Fh
                je      op_0f
                jmp     panic

advance:        add     [ebp+FR_EIP], ecx
                and     dword ptr [ebp+FR_EIP], 0FFFFh
                ret

op_cli:         call    advance
                mov     byte ptr [vm_if], 0
                ret
op_sti:         call    advance
                mov     byte ptr [vm_if], 1
                ret
op_pushf:       call    advance
                cmp     bl, 0
                jne     op_pushfd
                call    vflags16
                call    vm_push16
                ret
op_pushfd:      call    vflags32
                call    vm_push32
                ret
op_popf:        call    advance
                cmp     bl, 0
                jne     op_popfd
                call    vm_pop16
                call    set_vflags
                ret
op_popfd:       call    vm_pop32
                call    set_vflags
                ret
op_int:         movzx   eax, byte ptr es:[esi+ecx]
                inc     ecx
                call    advance
                cmp     eax, 15h
                je      op_int15
                cmp     eax, 21h
                je      op_int21
                cmp     eax, 28h
                jne     op_int_go
                mov     byte ptr [at28], 1      ; DOS au repos
                ; console qui attend une touche (DOS dans une fonction de
                ; lecture du clavier) : elle cede tout de suite son tour
                cmp     byte ptr [n_active], 1
                jbe     op_int_go
                push    eax
                mov     al, [cur]               ; (pas la console du premier
                cmp     al, [fg]                ; plan : la frappe en cours
                je      oi_noidle               ; serait melangee)
                call    cur_vm
                mov     al, [ebx+V_LFN]
                cmp     al, 01h
                je      oi_idle
                cmp     al, 07h
                je      oi_idle
                cmp     al, 08h
                je      oi_idle
                cmp     al, 0Ah
                je      oi_idle
                cmp     al, 0Ch
                je      oi_idle
                cmp     al, 3Fh
                je      oi_idle
                cmp     al, 0Bh                 ; etat du clavier appele en
                je      oi_poll                 ; boucle (DOSKEY) : au repos
                cmp     al, 06h
                jne     oi_noidle
oi_poll:        cmp     al, [ebx+V_LFN2]
                jne     oi_noidle
oi_idle:        mov     byte ptr [sw_due], 1
oi_noidle:      pop     eax
                jmp     op_int_go
op_int21:       push    eax
                call    cur_vm
                mov     al, [ebx+V_LFN]
                mov     [ebx+V_LFN2], al
                mov     al, byte ptr [ebp+FR_EAX+1]
                mov     [ebx+V_LFN], al
                pop     eax
op_int_go:      call    reflect
                ret
op_int15:       cmp     word ptr [ebp+FR_EAX], 4D44h
                je      hypercall
                mov     dl, byte ptr [ebp+FR_EAX+1]
                cmp     dl, 87h
                je      int15_move
                cmp     dl, 89h
                je      int15_fail
                jmp     op_int_go
op_int3:        call    advance
                mov     eax, 3
                call    reflect
                ret
op_into:        call    advance
                test    dword ptr [ebp+FR_EFL], F_OF
                jz      op_into_r
                mov     eax, 4
                call    reflect
op_into_r:      ret
op_iret:        call    kb_iret_chk
                cmp     bl, 0
                jne     op_iretd
                call    vm_pop16
                mov     [ebp+FR_EIP], eax
                call    vm_pop16
                mov     [ebp+FR_CS], eax
                call    vm_pop16
                call    set_vflags
                ret
op_iretd:       call    vm_pop32
                and     eax, 0FFFFh
                mov     [ebp+FR_EIP], eax
                call    vm_pop32
                and     eax, 0FFFFh
                mov     [ebp+FR_CS], eax
                call    vm_pop32
                call    set_vflags
                ret
; IRET du gestionnaire du clavier de la console du premier plan ?
kb_iret_chk:    cmp     byte ptr [kb_busy], 0
                je      kic_r
                mov     al, [cur]
                cmp     al, [kb_con]
                jne     kic_r
                mov     ax, word ptr [ebp+FR_SS]
                cmp     ax, [kb_hss]
                jne     kic_r
                mov     ax, word ptr [ebp+FR_ESP]
                cmp     ax, [kb_hsp]
                jne     kic_r
                mov     byte ptr [kb_busy], 0
kic_r:          ret

op_hlt:         call    advance
                cmp     byte ptr [vm_if], 0
                je      op_hlt_r
                cmp     word ptr [pending], 0
                jne     op_hlt_r
                cmp     byte ptr [n_active], 1       ; d'autres consoles : on passe
                jbe     op_hlt_w                ; la main
                mov     byte ptr [sw_due], 1
                ret
op_hlt_w:       sti
                hlt
                cli
op_hlt_r:       ret

op_in_imm:      movzx   edx, byte ptr es:[esi+ecx]
                inc     ecx
                jmp     op_in
op_in_dx:       movzx   edx, word ptr [ebp+FR_EDX]
op_in:          call    advance
                call    io_size
                call    port_in
                cmp     bh, 4
                je      op_in4
                cmp     bh, 2
                je      op_in2
                mov     byte ptr [ebp+FR_EAX], al
                ret
op_in2:         mov     word ptr [ebp+FR_EAX], ax
                ret
op_in4:         mov     dword ptr [ebp+FR_EAX], eax
                ret
op_out_imm:     movzx   edx, byte ptr es:[esi+ecx]
                inc     ecx
                jmp     op_out
op_out_dx:      movzx   edx, word ptr [ebp+FR_EDX]
op_out:         call    advance
                call    io_size
                mov     eax, [ebp+FR_EAX]
                call    port_out
                ret

io_size:        mov     bh, 1
                test    byte ptr [cur_op], 1
                jz      io_sz_r
                mov     bh, 2
                cmp     bl, 0
                je      io_sz_r
                mov     bh, 4
io_sz_r:        ret

op_0f:          mov     al, es:[esi+ecx]
                inc     ecx
                cmp     al, 09h
                je      op_wbinvd
                cmp     al, 08h
                je      op_wbinvd
                cmp     al, 06h
                je      op_clts
                jmp     panic
op_wbinvd:      call    advance
                db      0Fh, 09h                ; WBINVD (486)
                ret
op_clts:        call    advance
                clts
                ret

; --- INT 15h/87h : copie de memoire etendue (HIMEM en mode V86). Les adresses
;     sous 1 Mo sont celles de la console courante (CR3 est le sien).
int15_move:     call    int15_addr
                push    ds
                mov     ecx, [ebp+FR_ECX]
                and     ecx, 0FFFFh
                shl     ecx, 1
                mov     ax, SEL_FLAT
                mov     ds, ax
                push    ecx
                shr     ecx, 2
                rep     movsd
                pop     ecx
                and     ecx, 3
                rep     movsb
                pop     ds
                mov     byte ptr [ebp+FR_EAX+1], 0
                and     dword ptr [ebp+FR_EFL], not F_CF
                or      dword ptr [ebp+FR_EFL], F_ZF
                ret
int15_fail:     mov     byte ptr [ebp+FR_EAX+1], 0FFh
                or      dword ptr [ebp+FR_EFL], F_CF
                ret

int15_addr:     movzx   ebx, word ptr [ebp+FR_VES]
                shl     ebx, 4
                movzx   eax, word ptr [ebp+FR_ESI]
                add     ebx, eax
                mov     esi, es:[ebx+12h]
                and     esi, 0FFFFFFh
                movzx   eax, byte ptr es:[ebx+17h]
                shl     eax, 24
                or      esi, eax
                mov     edi, es:[ebx+1Ah]
                and     edi, 0FFFFFFh
                movzx   eax, byte ptr es:[ebx+1Fh]
                shl     eax, 24
                or      edi, eax
                ret

; ------------------------------------------------------ ports interceptes
; EDX = port, BH = taille -> EAX
port_in:        cmp     edx, 3D4h
                je      pi_crtc_i
                cmp     edx, 3D5h
                je      pi_crtc_d
                cmp     bh, 1
                jne     pi_real
                cmp     edx, 92h
                je      pi_92
                cmp     edx, 60h
                je      pi_60
                cmp     edx, 64h
                je      pi_64
pi_real:        cmp     bh, 2
                je      pi_w
                cmp     bh, 4
                je      pi_d
                in      al, dx
                movzx   eax, al
                ret
pi_w:           in      ax, dx
                movzx   eax, ax
                ret
pi_d:           in      eax, dx
                ret
pi_92:          in      al, dx
                and     al, not 2
                cmp     byte ptr [a20_on], 0
                je      pi_92r
                or      al, 2
pi_92r:         movzx   eax, al
                ret
; (BH = taille de l'acces : cur_vm ecrase EBX, on le garde sur la pile)
pi_crtc_i:      push    ebx
                call    cur_vm
                movzx   eax, byte ptr [ebx+V_CIDX]
                pop     ebx
                ret
pi_crtc_d:      push    ebx
                call    cur_vm
                mov     al, [cur]
                cmp     al, [fg]
                jne     pi_cd_v
                in      al, dx                  ; premier plan : le vrai
                movzx   eax, al
                pop     ebx
                ret
pi_cd_v:        movzx   eax, byte ptr [ebx+V_CIDX]
                and     eax, 1Fh
                movzx   eax, byte ptr [ebx+V_CRTC+eax]
                pop     ebx
                ret

; Lecture du clavier : Ctrl+Alt+F1..F4 change de console. Le BIOS (et KEYB)
; recoivent a la place le relachement de la touche, qu'ils ignorent.
pi_60:          ; octet livre avec l'IRQ 1 virtuelle
                cmp     byte ptr [kb_valid], 0
                je      p60_nv
                mov     byte ptr [kb_valid], 0
                movzx   eax, byte ptr [kb_byte]
                ret
p60_nv:         cmp     byte ptr [v_isr1], 0    ; relecture pendant l'IRQ 1 :
                jne     p60_old                 ; le meme octet
                mov     cl, [cur]               ; console en arriere-plan : elle
                cmp     cl, [fg]                ; ne doit rien prendre au clavier
                jne     p60_old
                ; lecture sans IRQ : on ne prend dans la file que si la console
                ; vient de voir, au port 64h, qu'un octet etait pret (attente
                ; active). Sinon c'est une relecture tardive du gestionnaire
                ; (apres sa fin d'interruption) : elle doit voir le meme octet,
                ; et surtout ne pas avaler le suivant.
                cmp     byte ptr [obf_shown], 0
                je      p60_old
                mov     byte ptr [obf_shown], 0
                call    kq_pop
                jc      p60_real
                mov     [kb_byte], al           ; pour garder l'ordre
                IFDEF   DEBUGLINE
                inc     byte ptr [dbg_pop]
                ENDIF
                and     word ptr [pending], not 2
                call    kq_repend
                jmp     p60_old
p60_real:       in      al, 64h                 ; puis un octet pas encore capte
                test    al, 1                   ; (souris, reponse a une
                jz      p60_old                 ; commande)
                in      al, 60h
                mov     [kb_byte], al
                IFDEF   DEBUGLINE
                inc     byte ptr [dbg_real]
                ENDIF
p60_old:        movzx   eax, byte ptr [kb_byte]
                ret
pi_64:          in      al, 64h
                mov     cl, [cur]               ; arriere-plan : jamais de
                cmp     cl, [fg]                ; donnee a lire
                je      p64_fg
                and     al, not 1
                jmp     p64_r
p64_fg:         cmp     byte ptr [kb_valid], 0
                jne     p64_obf
                cmp     byte ptr [v_isr1], 0
                jne     p64_r
                mov     cl, [cur]
                cmp     cl, [fg]
                jne     p64_r
                mov     cl, [kq_head]
                cmp     cl, [kq_tail]
                je      p64_r
p64_obf:        or      al, 1
                and     al, not 20h
                cmp     byte ptr [kb_valid], 0  ; octet de la file annonce :
                jne     p64_r                   ; la prochaine lecture du port
                mov     byte ptr [obf_shown], 1 ; 60h le prendra
p64_r:          movzx   eax, al
                ret

; IRQ 1 reelle : le moniteur lit l'octet tout de suite et acquitte le
; controleur d'interruptions, pour qu'aucune IRQ ne reste en service pendant
; qu'on attend la console du premier plan (sinon, IRQ 14 bloquee : le disque
; d'une autre console attendrait indefiniment). L'octet va dans une file ;
; la console du premier plan le recoit par une IRQ 1 virtuelle.
kbd_capture:    push    eax
                push    ecx
                in      al, 64h
                test    al, 1
                jz      kc_eoi
                in      al, 60h
                ; Ctrl et Alt, suivis par le moniteur lui-meme
                cmp     al, 1Dh
                jne     kc_m1
                or      byte ptr [kmods], 1
kc_m1:          cmp     al, 9Dh
                jne     kc_m2
                and     byte ptr [kmods], not 1
kc_m2:          cmp     al, 38h
                jne     kc_m3
                or      byte ptr [kmods], 2
kc_m3:          cmp     al, 0B8h
                jne     kc_m4
                and     byte ptr [kmods], not 2
kc_m4:          cmp     al, 53h                 ; Ctrl+Alt+Suppr : le BIOS ne
                jne     kc_m5                   ; peut pas redemarrer depuis le
                cmp     byte ptr [kmods], 3     ; mode V86 (il lit CR0) : c'est
                je      reboot                  ; le moniteur qui le fait
kc_m5:          cmp     al, 3Bh                 ; Ctrl+Alt+F1..F4 ?
                jb      kc_put
                cmp     al, 3Bh + NVM - 1
                ja      kc_put
                cmp     byte ptr [kmods], 3
                jne     kc_put
                movzx   eax, al                 ; raccourci : la touche n'est
                sub     eax, 3Bh                ; pas transmise
                call    hotkey
                jmp     kc_eoi
kc_put:         movzx   ecx, byte ptr [kq_tail]
                mov     [kq_buf+ecx], al
                inc     ecx
                and     ecx, KQ_SIZE-1
                cmp     cl, [kq_head]
                je      kc_eoi                  ; file pleine : octet perdu
                mov     [kq_tail], cl
kc_eoi:         mov     al, 61h                 ; fin d'interruption IRQ 1
                out     20h, al
                call    kq_repend
                pop     ecx
                pop     eax
                ret

; Redemarrage complet de la machine (Ctrl+Alt+Suppr)
reboot:         cli
                mov     word ptr es:[472h], 0   ; demarrage a froid
                mov     ecx, 10000h             ; controleur clavier : impulsion
rb_wait:        in      al, 64h                 ; sur la ligne RESET
                test    al, 2
                loopnz  rb_wait
                mov     al, 0FEh
                out     64h, al
                mov     ecx, 100000h
rb_d1:          loop    rb_d1
                in      al, 92h                 ; sinon port 92h
                and     al, not 1
                out     92h, al
                or      al, 1
                out     92h, al
                mov     ecx, 100000h
rb_d2:          loop    rb_d2
                lidt    fword ptr [idt_null]    ; sinon triple faute
                int     3
                jmp     $
idt_null        dw      0
                dd      0

; IRQ 1 virtuelle a livrer si la file n'est pas vide et que la console a fini
; la precedente
kq_repend:      cmp     byte ptr [v_isr1], 0
                jne     kr_r
                push    eax
                mov     al, [kq_head]
                cmp     al, [kq_tail]
                pop     eax
                je      kr_r
                or      word ptr [pending], 2
kr_r:           ret

; AL = octet suivant de la file (CF = 1 si vide)
kq_pop:         push    ecx
                movzx   ecx, byte ptr [kq_head]
                cmp     cl, [kq_tail]
                je      kp_empty
                mov     al, [kq_buf+ecx]
                inc     ecx
                and     ecx, KQ_SIZE-1
                mov     [kq_head], cl
                pop     ecx
                clc
                ret
kp_empty:       pop     ecx
                stc
                ret

; OUT 20h de la console : la fin d'interruption de l'IRQ 1 virtuelle ne va pas
; au vrai controleur (deja acquitte). Une fin non specifique est pour l'IRQ 1
; si aucune IRQ de priorite plus haute (IRQ 0) n'est en service.
po_20:          cmp     byte ptr [v_isr1], 0
                je      po_real
                cmp     al, 61h
                je      p20_mine
                cmp     al, 20h
                jne     po_real
                push    eax
                mov     al, 0Bh
                out     20h, al
                in      al, 20h
                mov     ah, al
                mov     al, 0Ah
                out     20h, al
                test    ah, 1
                pop     eax
                jnz     po_real
p20_mine:       mov     byte ptr [v_isr1], 0
                call    kq_repend
                ret

; EAX = console voulue au premier plan (la cree si besoin)
hotkey:         cmp     al, [fg]
                je      hk_r
                ; ni la console quittee ni la nouvelle ne doivent croire Ctrl et
                ; Alt enfoncees : la quittee ne verra pas leur relachement, et
                ; la nouvelle (copiee de la zone BIOS courante) ne le recevra
                ; peut-etre pas en entier
                and     byte ptr es:[417h], not 0Ch
                and     byte ptr es:[418h], not 03h
                and     byte ptr es:[496h], not 0Ch
                imul    ebx, eax, V_SIZE
                cmp     byte ptr [vms+ebx+V_STATE], 0
                jne     hk_fg
                test    eax, eax
                jz      hk_r
                mov     ecx, eax
                push    eax
                call    new_vm_at
                pop     eax
hk_fg:          call    set_fg
                ; dans la console qui arrive, Ctrl et Alt relaches aussi
                movzx   ebx, byte ptr [fg]
                imul    ebx, ebx, V_SIZE
                mov     ebx, dword ptr [vms+ebx+V_STA]
                and     byte ptr es:[ebx+ST_BDA+17h], not 0Ch
                and     byte ptr es:[ebx+ST_BDA+18h], not 03h
                and     byte ptr es:[ebx+ST_BDA+96h], not 0Ch
                mov     byte ptr [sw_due], 1
hk_r:           ret

; EBX = entree de la console courante
cur_vm:         movzx   ebx, byte ptr [cur]
                imul    ebx, ebx, V_SIZE
                add     ebx, offset vms
                ret

; EDX = port, BH = taille, EAX = valeur
port_out:       cmp     edx, 3D4h
                je      po_crtc_i
                cmp     edx, 3D5h
                je      po_crtc_d
                cmp     bh, 1
                jne     po_real
                cmp     edx, 92h
                je      po_92
                cmp     edx, 64h
                je      po_64
                cmp     edx, 60h
                je      po_60
                cmp     edx, 20h
                je      po_20
po_real:        cmp     bh, 2
                je      po_w
                cmp     bh, 4
                je      po_d
                out     dx, al
                ret
po_w:           out     dx, ax
                ret
po_d:           out     dx, eax
                ret
po_92:          push    eax
                and     eax, 2
                call    set_a20
                pop     eax
                or      al, 2
                and     al, not 1
                out     dx, al
                ret
po_64:          mov     byte ptr [kbc_state], 0
                cmp     al, 0D1h
                jne     po_64b
                mov     byte ptr [kbc_state], 1
                out     dx, al
                ret
po_64b:         cmp     al, 0DDh
                jne     po_64c
                xor     eax, eax
                call    set_a20
                ret
po_64c:         cmp     al, 0DFh
                jne     po_64d
                mov     eax, 1
                call    set_a20
                mov     al, 0DFh
po_64d:         out     dx, al
                ret
po_60:          cmp     byte ptr [kbc_state], 0
                je      po_real
                mov     byte ptr [kbc_state], 0
                push    eax
                and     eax, 2
                call    set_a20
                pop     eax
                or      al, 3
                out     dx, al
                ret
; CRTC : OUT 3D4h (index, ou index + donnee en 16 bits), OUT 3D5h (donnee)
po_crtc_i:      push    ebx
                call    cur_vm
                mov     [ebx+V_CIDX], al
                cmp     byte ptr [esp+1], 1     ; taille (BH d'origine)
                je      po_ci_hw
                push    eax                     ; 16 bits : AH = donnee
                movzx   ecx, al
                and     ecx, 1Fh
                mov     byte ptr [ebx+V_CRTC+ecx], ah
                pop     eax
po_ci_hw:       pop     ebx
                mov     cl, [cur]
                cmp     cl, [fg]
                jne     po_c_r
                jmp     po_real
po_crtc_d:      push    ebx
                call    cur_vm
                movzx   ecx, byte ptr [ebx+V_CIDX]
                and     ecx, 1Fh
                mov     byte ptr [ebx+V_CRTC+ecx], al
                pop     ebx
                mov     cl, [cur]
                cmp     cl, [fg]
                jne     po_c_r
                jmp     po_real
po_c_r:         ret

; EAX <> 0 : A20 ouverte pour la console courante
set_a20:        test    eax, eax
                setnz   al
                cmp     al, [a20_on]
                je      sa_r
                mov     [a20_on], al
                test    al, al
                jz      sa_off
                call    unmap_hma
                jmp     sa_flush
sa_off:         call    map_hma
sa_flush:       mov     eax, cr3
                mov     cr3, eax
sa_r:           ret

map_hma:        push    edi
                push    ecx
                push    eax
                mov     edi, [pt0_cur]
                add     edi, 100h*4
                mov     eax, 7
                mov     ecx, 16
mh_l:           mov     es:[edi], eax
                add     edi, 4
                add     eax, 4096
                loop    mh_l
                pop     eax
                pop     ecx
                pop     edi
                ret
unmap_hma:      push    edi
                push    ecx
                push    eax
                mov     edi, [pt0_cur]
                add     edi, 100h*4
                mov     eax, 100000h+7
                mov     ecx, 16
uh_l:           mov     es:[edi], eax
                add     edi, 4
                add     eax, 4096
                loop    uh_l
                pop     eax
                pop     ecx
                pop     edi
                ret

; ------------------------------------------------------------ erreur fatale
panic:          cli
                mov     ax, SEL_FLAT
                mov     es, ax
                mov     ax, SEL_DATA
                mov     ds, ax
                mov     edi, LINALIAS + 0B8000h    ; vraie memoire video
                mov     ecx, 160
                mov     eax, 4F204F20h
                push    edi
                rep     stosd
                pop     edi
                mov     esi, offset msg_panic
                call    pstr
                mov     eax, [ebp+FR_VEC]
                call    phex2
                mov     esi, offset msg_err
                call    pstr
                mov     eax, [ebp+FR_ERR]
                call    phex4
                mov     esi, offset msg_at
                call    pstr
                mov     eax, [ebp+FR_CS]
                call    phex4
                mov     al, ':'
                call    pchr
                mov     eax, [ebp+FR_EIP]
                call    phex4
                mov     esi, offset msg_cons
                call    pstr
                mov     al, [cur]
                add     al, '1'
                call    pchr
                mov     edi, LINALIAS + 0B8000h + 160
                mov     esi, offset msg_efl
                call    pstr
                mov     eax, [ebp+FR_EFL]
                call    phex8
                mov     esi, offset msg_bytes
                call    pstr
                test    dword ptr [ebp+FR_EFL], F_VM
                jz      pn_halt
                movzx   ebx, word ptr [ebp+FR_CS]
                shl     ebx, 4
                movzx   eax, word ptr [ebp+FR_EIP]
                add     ebx, eax
                mov     ecx, 8
pn_b:           mov     al, es:[ebx]
                call    phex2
                mov     al, ' '
                call    pchr
                inc     ebx
                loop    pn_b
pn_halt:        hlt
                jmp     pn_halt

                IFDEF   DEBUGLINE
; Ligne d'etat (mise au point) en bas de l'ecran reel, a chaque IRQ 0
dbg_line:       pushad
                mov     edi, LINALIAS + 0B8000h + 24*160
                mov     al, [cur]
                call    phex2
                mov     al, [fg]
                call    phex2
                mov     al, [n_active]
                call    phex2
                mov     al, ' '
                call    pchr
                mov     al, [vm_if]
                call    phex2
                mov     al, [sw_due]
                call    phex2
                mov     ebx, [p_busy]
                mov     al, es:[ebx]
                call    phex2
                mov     ebx, [p_sda]
                mov     al, es:[ebx+1]
                call    phex2
                mov     al, ' '
                call    pchr
                mov     ax, [pending]
                call    phex4
                mov     al, ' '
                call    pchr
                mov     eax, [ebp+FR_CS]
                call    phex4
                mov     al, ':'
                call    pchr
                mov     eax, [ebp+FR_EIP]
                call    phex4
                mov     al, ' '
                call    pchr
                mov     al, 0Bh
                out     20h, al
                in      al, 20h
                call    phex2
                mov     al, 0Bh
                out     0A0h, al
                in      al, 0A0h
                call    phex2
                mov     al, 0Ah
                out     20h, al
                out     0A0h, al
                mov     al, ' '
                call    pchr
                in      al, 21h
                call    phex2
                in      al, 0A1h
                call    phex2
                mov     al, ' '
                call    pchr
                inc     word ptr [dbg_cnt]
                mov     ax, [dbg_cnt]
                call    phex4
                mov     al, ' '
                call    pchr
                mov     ax, [dbg_gp]
                call    phex4
                mov     al, ' '
                call    pchr
                mov     al, [dbg_pop]
                call    phex2
                mov     al, [dbg_real]
                call    phex2
                mov     al, ' '
                call    pchr
                call    cur_vm
                mov     al, [ebx+V_LFN]
                call    phex2
                mov     al, [kmods]
                call    phex1
                mov     al, [v_isr1]
                call    phex1
                mov     al, [kq_head]
                call    phex2
                mov     al, [kq_tail]
                call    phex2
                mov     al, es:[417h]
                call    phex2
                popad
                ret
dbg_cnt         dw      0
dbg_gp          dw      0
dbg_k60         db      0
dbg_pop         db      0
dbg_real        db      0
dbg_k17         db      0
                ENDIF

pstr:           lodsb
                test    al, al
                jz      ps_r
                call    pchr
                jmp     pstr
ps_r:           ret
pchr:           mov     ah, 4Fh
                mov     es:[edi], ax
                add     edi, 2
                ret
phex8:          push    eax
                shr     eax, 16
                call    phex4
                pop     eax
phex4:          push    eax
                shr     eax, 8
                call    phex2
                pop     eax
phex2:          push    eax
                shr     al, 4
                call    phex1
                pop     eax
phex1:          push    eax
                push    ebx
                and     eax, 0Fh
                mov     al, [hexdig+eax]
                call    pchr
                pop     ebx
                pop     eax
                ret

                align   8
idt             dq      256 dup (0)

mon_end:
MON     ends

STK     segment use16 stack 'STACK'
                db      1024 dup (?)
STK     ends

        end     start
