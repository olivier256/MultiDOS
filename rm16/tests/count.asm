; COUNT.COM - affiche un compteur sans fin via DOS (test de bascule en plein travail)
; Une touche arrete le programme.
        .model  tiny
        .code
        org 100h
start:          xor bp, bp
start_loop:     mov ax, bp
        call pdec
        mov dl, ' '
        mov ah, 2
        int 21h
        inc bp
        mov ah, 0Bh            ; touche ?
        int 21h
        test al, al
        jz start_loop
        mov ah, 8
        int 21h
        mov ax, 4C00h
        int 21h
pdec:           xor cx, cx
        mov bx, 10
pdec_d1:        xor dx, dx
        div bx
        push dx
        inc cx
        test ax, ax
        jnz pdec_d1
pdec_d2:        pop dx
        add dl, '0'
        mov ah, 2
        int 21h
        loop pdec_d2
        ret

        end     start
