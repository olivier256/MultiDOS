; SDAINFO.COM - affiche l'adresse et les tailles de la SDA (INT 21h/5D06h)
        .model  tiny
        .code
        org 100h
start:
        push ds
        mov ax, 5D06h
        int 21h
        mov ax, ds
        pop ds
        mov [sseg], ax
        mov [soff], si
        mov [scx], cx
        mov [sdx], dx
        mov dx, offset m1
        call pr
        mov ax, [sseg]
        call hex
        mov dl, ':'
        call pc
        mov ax, [soff]
        call hex
        mov dx, offset m2
        call pr
        mov ax, [scx]
        call hex
        mov dx, offset m3
        call pr
        mov ax, [sdx]
        call hex
        mov dx, offset crlf
        call pr
        mov ax, 4C00h
        int 21h
pr:             mov ah, 9
        int 21h
        ret
pc:             mov ah, 2
        int 21h
        ret
hex:            mov cx, 4
hex_h:          push cx
        mov cl, 4
        rol ax, cl
        push ax
        and al, 0Fh
        add al, '0'
        cmp al, '9'
        jbe hex_p
        add al, 7
hex_p:          mov dl, al
        call pc
        pop ax
        pop cx
        loop hex_h
        ret
sseg    dw 0
soff    dw 0
scx     dw 0
sdx     dw 0
m1      db 'SDA en $'
m2      db '  CX=$'
m3      db '  DX=$'
crlf    db 13,10,'$'

        end     start
