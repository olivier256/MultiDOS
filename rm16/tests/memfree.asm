; MEMFREE.COM - affiche le plus grand bloc memoire libre (en Ko)
        .model  tiny
        .code
        org 100h
start:
        mov ah, 4Ah             ; on rend la memoire inutile
        mov bx, 1000h/16
        int 21h
        mov ah, 48h
        mov bx, 0FFFFh
        int 21h
        mov ax, bx
        mov cl, 6
        shr ax, cl
        xor cx, cx
        mov bx, 10
start_d1:       xor dx, dx
        div bx
        push dx
        inc cx
        test ax, ax
        jnz start_d1
        mov dx, offset msg
        mov ah, 9
        int 21h
start_d2:       pop dx
        add dl, '0'
        mov ah, 2
        int 21h
        loop start_d2
        mov dx, offset ko
        mov ah, 9
        int 21h
        mov ax, 4C00h
        int 21h
msg     db 'Plus grand bloc libre : $'
ko      db ' Ko',13,10,'$'

        end     start
