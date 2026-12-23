; READLN.COM - lit une ligne avec INT 21h/0Ah (DOS reste dans InDOS pendant
; l'attente : teste la bascule par INT 28h) puis la reaffiche.
        .model  tiny
        .code
        locals  @@
        org 100h
start:
        mov dx, offset prompt
        mov ah, 9
        int 21h
        mov dx, offset buf
        mov ah, 0Ah
        int 21h
        mov bl, [buf+1]
        xor bh, bh
        mov byte ptr [buf+2+bx], '$'
        mov dx, offset msg_lu
        mov ah, 9
        int 21h
        mov dx, offset buf+2
        mov ah, 9
        int 21h
        mov dx, offset crlf
        mov ah, 9
        int 21h
        mov ax, 4C00h
        int 21h
prompt  db 'Tapez une ligne : $'
msg_lu    db 13,10,'Lu : $'
crlf    db 13,10,'$'
buf     db 60, 0
        db 62 dup (0)

        end     start
