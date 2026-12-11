; DEBUG option ROM for the 8088 IBM PC. BIOS calls offset 3 during POST.
; All code and tables execute in ROM. Reserve 4 KiB at the top of base RAM
; until B: lower 2 KiB for monitor state/stack, upper 2 KiB for target.
program segment
        assume cs:program
        org 0
rom_start label byte
        db 55h,0aah,16              ; 8 KiB in 512-byte blocks
        jmp initialize

; Byte offsets relative to the workspace segment (DS=ES=SS at the prompt).
saved_ax                 equ 0
saved_bx                 equ saved_ax + 2
saved_cx                 equ saved_bx + 2
saved_dx                 equ saved_cx + 2
saved_sp                 equ saved_dx + 2
saved_bp                 equ saved_sp + 2
saved_si                 equ saved_bp + 2
saved_di                 equ saved_si + 2
saved_ds                 equ saved_di + 2
saved_es                 equ saved_ds + 2
saved_ss                 equ saved_es + 2
saved_cs                 equ saved_ss + 2
saved_ip                 equ saved_cs + 2
saved_flags              equ saved_ip + 2
bios_ss                  equ saved_flags + 2
bios_sp                  equ bios_ss + 2
old_vectors              equ bios_sp + 2
unassemble_offset        equ old_vectors + 8
unassemble_seg           equ unassemble_offset + 2
unassemble_remaining     equ unassemble_seg + 2
effective_addr           equ unassemble_remaining + 2
dump_offset              equ effective_addr + 2
dump_seg                 equ dump_offset + 2
def_range_count          equ dump_seg + 2
current_mnemonic         equ def_range_count + 2
def_op_seg               equ current_mnemonic + 2
trace_count              equ def_op_seg + 2
breakpt_count            equ trace_count + 2
regs_remaining           equ breakpt_count + 2
insn_byte_count          equ regs_remaining + 1
op_is_word               equ insn_byte_count + 1
modrm_rm                 equ op_is_word + 1
modrm_reg                equ modrm_rm + 1
modrm_mode               equ modrm_reg + 1
override_seg             equ def_op_seg + 1
op_text                  equ modrm_mode + 1
cmd_buffer               equ op_text + 24
console_input_text       equ cmd_buffer + 80
breakpt_table            equ console_input_text + 80
far_pointer_work equ breakpt_table+50
saved_flags_high equ saved_flags+1
cmd_buffer_before equ cmd_buffer-1
reserve_kib equ 4
stack_top equ 800h

initialize:
        pushf
        cli
        push ax
        push bx
        push cx
        push dx
        push si
        push di
        push bp
        push ds
        push es
        xor ax,ax
        mov ds,ax
        ; Some PC BIOS extensions assume at least 64 KiB. Probe the last
        ; word of each candidate KiB, restoring it before selecting a stack.
        mov bx,ds:[413h]
find_ram_top:
        cmp bx,8
        jae probe_last_word
        jmp return_to_post
probe_last_word:
        mov ax,bx
        mov cl,6
        shl ax,cl
        dec ax
        mov es,ax
        mov di,14
        mov dx,es:[di]
        mov ax,dx
        not ax
        mov es:[di],ax
        cmp ax,es:[di]
        mov es:[di],dx
        je reserve_workspace
        dec bx
        jmp find_ram_top
reserve_workspace:
        sub bx,reserve_kib
        mov ds:[413h],bx
        call workspace_segment
        mov es,ax
        xor ax,ax
        xor di,di
        mov cx,stack_top/2
        cld
        rep stosw
        mov word ptr es:[bios_ss],ss
        mov word ptr es:[bios_sp],sp
        mov ax,es
        mov ss,ax
        mov sp,stack_top
        mov si,4
        mov di,old_vectors
        movsw
        movsw
        mov si,0ch
        movsw
        movsw
        mov ds,ax
        add ax,stack_top/16
        mov word ptr ds:[saved_cs],ax
        mov word ptr ds:[saved_ds],ax
        mov word ptr ds:[saved_es],ax
        mov word ptr ds:[saved_ss],ax
        mov word ptr ds:[unassemble_seg],ax
        mov word ptr ds:[dump_seg],ax
        mov word ptr ds:[saved_sp],stack_top
        mov word ptr ds:[saved_flags],0202h
        sti
        mov si,offset banner
        call print_highbit_string
        jmp cmd_loop

return_to_post:
        pop es
        pop ds
        pop bp
        pop di
        pop si
        pop dx
        pop cx
        pop bx
        pop ax
        popf
        db 0cbh ; far return to BIOS

; DS=0. BIOS base memory in KiB converts to paragraphs by shifting six.
workspace_segment:
        mov ax,ds:[413h]
        mov cl,6
        shl ax,cl
        ret

quit_monitor:
        cli
        xor ax,ax
        mov es,ax
        mov si,old_vectors
        mov di,4
        movsw
        movsw
        mov di,0ch
        movsw
        movsw
        add word ptr es:[413h],reserve_kib
        mov ss,ds:[bios_ss]
        mov sp,ds:[bios_sp]
        jmp return_to_post

; Request a cold POST even when a previous boot left the warm-start flag set.
full_reboot:
        call require_cmd_end
        cli
        xor ax,ax
        mov ds,ax
        mov word ptr ds:[0472h],ax
        db 0eah                  ; JMP FAR F000:FFF0, the 8088 reset vector
        dw 0fff0h,0f000h

banner db 13,10,"DEBUG ROM   ? for help   B to boot",13,8ah
; Restore DEBUG segments/stack after commands; uppercase the command and dispatch A..Z.

cmd_loop:
                cld
                mov      ax,ss
                mov      ds,ax
                mov      es,ax
                mov      ss,ax
                mov      sp,stack_top
                sti
                mov      al,2Dh
                call     print_char
                call     read_cmd_line
                call     skip_whitespace
                je       cmd_loop
                lodsb
                cmp      al,"?"
                je       show_help
                sub      al,41h
                jb       reject_command
                cmp      al,19h
                ja       reject_command
                shl      al,1
                cbw
                xchg     bx,ax
                call     word ptr cs:[bx+cmd_dispatch]
                jmp      short cmd_loop

show_help:
                call     require_cmd_end
                mov      si,offset help_text
                call     print_highbit_string
                jmp      short cmd_loop

reject_command:
                jmp      syntax_error_previous


help_text       db "D [range]           Dump memory",13,10
                db "E addr [bytes]      Edit memory",13,10
                db "F                   Full reboot (cold POST)",13,10
                db "G [=addr] [breaks]  Run to a RAM breakpoint",13,10
                db "H value value       Hex sum and difference",13,10
                db "I port              Read port byte",13,10
                db "O port byte         Write port byte",13,10
                db "R [reg]             Show or edit registers (F for flags)",13,10
                db "T [=addr] [count]   Trace instructions",13,10
                db "U [range]           Disassemble",13,10
                db "V                   List reset, boot and interrupt addresses",13,10
                db "B                   Boot",13,10
                db "?                   Show help",13,10
                db "Range: addr [end | L count]. Numbers are hex.",13,8ah

; Read a bounded line using BIOS INT 16h. Ignore extended keys and support
; destructive backspace. Preserve BX for the R register-edit path.
read_cmd_line:
        push bx
        push ds
        pop es
        mov di,console_input_text
read_key:
        xor ah,ah
        int 16h
        cmp al,13
        je end_line
        cmp al,8
        je backspace
        cmp al,32
        jb read_key
        cmp di,console_input_text+79
        jae read_key
        stosb
        call print_char
        jmp read_key
backspace:
        cmp di,console_input_text
        je read_key
        dec di
        call print_char
        call print_space
        mov al,8
        call print_char
        jmp read_key
end_line:
        stosb
        pop bx
        ; Command parsing always uses the workspace for ES.
        mov si,console_input_text
        mov di,cmd_buffer
uppercase_command_syntax:
                lodsb
                cmp      al,61h
                jb       store_command_character
                cmp      al,7Ah
                ja       store_command_character
                add      al,0E0h

store_command_character:
                stosb
                cmp      al,0Dh
                je       select_parsed_command
                cmp      al,22h
                je       begin_quoted_command_text
                cmp      al,27h
                jne      uppercase_command_syntax

begin_quoted_command_text:
                mov      ah,al

copy_quoted_command_text:
                lodsb
                stosb
                cmp      al,0Dh
                je       select_parsed_command
                cmp      al,ah
                jne      copy_quoted_command_text
                jmp      short uppercase_command_syntax

select_parsed_command:
                mov      si,cmd_buffer

; Print CR/LF through the common console character routine.

print_crlf:
                mov      al,0Dh
                call     print_char
                mov      al,0Ah
                jmp      print_char

erase_echoed_char:
                mov      si,offset erase_char_text

; CS:SI points to text with bit 7 set on the last character; output masks that bit.

print_highbit_string:
                lods     byte ptr cs:[si]
                call     print_char
                shl      al,1
                jae      print_highbit_string
                ret

; Skip whitespace and at most one comma; return ZF if the remaining text is empty.

skip_opt_comma:
                call     skip_whitespace
                cmp      byte ptr [si],2Ch
                jne      test_cmd_end
                inc      si

; Skip spaces/tabs at DS:SI; leave SI on the next character and test for CR.

skip_whitespace:
                push     ax

skip_whitespace_character:
                lodsb
                cmp      al,20h
                je       skip_whitespace_character
                cmp      al,9
                je       skip_whitespace_character
                dec      si
                pop      ax

test_cmd_end:
                cmp      byte ptr [si],0Dh
                ret

; H: parse two words and print their 16-bit sum and difference.

cmd_hex_arithmetic:
                mov      cx,4
                call     parse_hex_number
                mov      di,dx
                mov      cx,4
                call     parse_hex_number
                call     require_cmd_end
                push     dx
                add      dx,di
                call     print_hex_word
                call     print_space
                call     print_space
                pop      dx
                sub      di,dx
                mov      dx,di
                call     print_hex_word
                jmp      short print_crlf

; Print DS:SI as a hexadecimal segment:offset address.

print_ds_si:
                mov      dx,ds
                call     print_hex_word
                mov      al,3Ah
                call     print_char
                mov      dx,si
                jmp      short print_hex_word

; Print ES:DI as a hexadecimal segment:offset address.

print_es_di:
                mov      dx,es
                call     print_hex_word
                mov      al,3Ah
                call     print_char
                mov      dx,di

; Print DX as four hexadecimal digits, preserving its value.

print_hex_word:
                mov      al,dh
                call     print_hex_byte
                mov      al,dl

; Print AL as two hex digits. AH is scratch; the character routine preserves AX.

print_hex_byte:
                mov      ah,al
                push     cx
                mov      cl,4
                shr      al,cl
                pop      cx
                call     print_hex_nibble
                mov      al,ah

; Convert AL low nibble using the original DAA sequence; fall through to output.

print_hex_nibble:
                and      al,0Fh
                add      al,90h
                daa
                adc      al,40h
                daa


print_char:
        push ax
        push bx
        push bp
        and al,7fh
        cmp al,9
        jne teletype
        mov al,20h
teletype:
        mov bx,0007h
        mov ah,0eh
        int 10h
        pop bp
        pop bx
        pop ax
        ret
print_space:
                mov      al,20h
                jmp      short print_char

print_spaces:
                jcxz     spaces_done
                call     print_space
                loop     print_spaces
spaces_done:
                ret

; Command letters A..Z, one near ROM pointer each.

cmd_dispatch                        label word
                dw       offset syntax_error_previous
                dw       offset quit_monitor
                dw       offset syntax_error_previous
                dw       offset cmd_dump
                dw       offset cmd_enter
                dw       offset full_reboot
                dw       offset cmd_go
                dw       offset cmd_hex_arithmetic
                dw       offset cmd_input_port
                dw       offset syntax_error_previous
                dw       offset syntax_error_previous
                dw       offset syntax_error_previous
                dw       offset syntax_error_previous
                dw       offset syntax_error_previous
                dw       offset cmd_output_port
                dw       offset syntax_error_previous
                dw       offset syntax_error_previous
                dw       offset cmd_regs
                dw       offset syntax_error_previous
                dw       offset cmd_trace
                dw       offset cmd_unassemble
                dw       offset cmd_vectors
                dw       offset syntax_error_previous
                dw       offset syntax_error_previous
                dw       offset syntax_error_previous
                dw       offset syntax_error_previous

; V: show PC entry points and current interrupt destinations. CS addresses
; the packed ROM labels, DS the workspace, and ES the memory being inspected.
cmd_vectors:
                call     require_cmd_end
                mov      si,offset reset_label
                call     print_highbit_string
                mov      ax,0f000h
                mov      es,ax
                mov      di,0fff0h
                call     print_es_di
                cmp      byte ptr es:[di],0eah
                jne      list_boot_addresses
                mov      si,offset jump_arrow
                call     print_highbit_string
                les      di,dword ptr es:[di+1]
                call     print_es_di
list_boot_addresses:
                mov      si,offset boot_addresses
                call     print_highbit_string
                push     cs
                pop      es
                mov      di,3
                call     print_es_di
                call     print_crlf
                mov      si,offset vector_list
next_vector:
                lods     byte ptr cs:[si]
                cmp      al,0ffh
                je       list_target_address
                xor      ah,ah
                mov      bx,ax
                shl      bx,1
                shl      bx,1
                call     print_hex_byte
                call     print_space
                call     print_highbit_string
                xor      ax,ax
                mov      es,ax
                les      di,dword ptr es:[bx]
                call     print_es_di
                call     print_crlf
                jmp      short next_vector
list_target_address:
                mov      si,offset target_label
                call     print_highbit_string
                mov      es,ds:[saved_cs]
                mov      di,ds:[saved_ip]
                call     print_es_di
                jmp      print_crlf

reset_label     db "CPU reset",0a0h
jump_arrow      db " ->",0a0h
boot_addresses  db 13,10,"Boot sector 0000:7C00",13,10
                db "BIOS data   0040:0000",13,10
                db "IVT base    0000:0000 (4 bytes per vector)",13,10
                db "DEBUG entry",0a0h
target_label    db "Target CS:IP",0a0h
; Each entry is a vector number followed by a high-bit-terminated label.
vector_list     db 01h,"Single step    ",0a0h
                db 03h,"Breakpoint     ",0a0h
                db 08h,"Timer IRQ      ",0a0h
                db 09h,"Keyboard IRQ   ",0a0h
                db 10h,"Video BIOS     ",0a0h
                db 12h,"Base RAM size  ",0a0h
                db 13h,"Disk BIOS      ",0a0h
                db 16h,"Keyboard BIOS  ",0a0h
                db 18h,"ROM BASIC      ",0a0h
                db 19h,"Bootstrap      ",0a0h
                db 1ah,"Clock BIOS     ",0a0h
                db 0ffh

; Parse a range using the saved target DS; default to 80h bytes.

parse_ds_range:
                mov      bp,word ptr ds:[saved_ds]
                mov      word ptr ds:[def_range_count],80h

; Return AX=segment, DX=start, CX=count. Accept an inclusive end or L count.

parse_range:
                call     parse_addr
                push     ax
                push     dx
                call     skip_opt_comma
                mov      al,[si]
                cmp      al,4Ch
                je       parse_explicit_length
                mov      dx,word ptr ds:[def_range_count]
                call     peek_hex_digit
                jb       restore_range_start
                mov      cx,4
                call     parse_hex_number
                mov      cx,dx
                pop      dx
                sub      cx,dx
                inc      cx
                pop      ax
                ret

parse_explicit_length:
                inc      si
                mov      cx,4
                call     parse_hex_number

restore_range_start:
                mov      cx,dx
                pop      dx
                pop      ax
                ret

; Parse a supplied range or reuse the saved offset/segment at DI with CX default count.

parse_opt_range:
                call     skip_opt_comma
                je       reuse_previous_range
                mov      word ptr ds:[def_range_count],cx
                call     parse_range
                jmp      require_cmd_end

reuse_previous_range:
                mov      si,di
                lodsw
                mov      dx,ax
                lodsw
                ret

; D: display hex/ASCII rows and remember the next dump address.

cmd_dump:
                mov      bp,word ptr ds:[saved_ds]
                mov      cx,80h
                mov      di,dump_offset
                call     parse_opt_range
                mov      ds,ax
                mov      si,dx

dump_next_row:
                call     print_ds_si
                push     si
                call     print_space

dump_next_hex_byte:
                call     print_space

dump_hex_byte:
                lodsb
                call     print_hex_byte
                pop      dx
                dec      cx
                je       print_dump_ascii
                mov      ax,si
                test     al,0fh
                je       finish_dump_row
                push     dx
                test     al,7
                jne      dump_next_hex_byte
                mov      al,2Dh
                call     print_char
                jmp      short dump_hex_byte

finish_dump_row:
                call     print_dump_ascii
                jmp      short dump_next_row

; Pad the hex columns and print ASCII; nonprinting characters become dots.

print_dump_ascii:
                push     cx
                mov      ax,si
                mov      si,dx
                sub      ax,dx
                mov      bx,ax
                shl      ax,1
                add      ax,bx
                mov      cx,33h
                sub      cx,ax
                call     print_spaces
                mov      cx,bx

dump_ascii_character:
                lodsb
                and      al,7Fh
                cmp      al,7Fh
                je       replace_nonprinting_byte
                cmp      al,20h
                jae      emit_dump_ascii

replace_nonprinting_byte:
                mov      al,2Eh

emit_dump_ascii:
                call     print_char
                loop     dump_ascii_character
                pop      cx
                mov      word ptr es:[dump_offset],si
                mov      word ptr es:[dump_seg],ds
                jmp      print_crlf

return_common:
                ret

; Parse up to CX hexadecimal digits into DX; report missing/overlong values as syntax errors.

parse_hex_number:
                call     skip_opt_comma

parse_hex_digits:
                xor      dx,dx
                call     peek_hex_digit
                jb       syntax_error
                mov      dl,al

parse_next_hex_digit:
                inc      si
                dec      cx
                call     peek_hex_digit
                jb       return_common
                jcxz     syntax_error
                shl      dx,1
                shl      dx,1
                shl      dx,1
                shl      dx,1
                or       dl,al
                jmp      short parse_next_hex_digit

; Peek a hex digit at SI without consuming it. CF marks a non-hex character.

peek_hex_digit:
                mov      al,[si]

convert_hex_digit:
                sub      al,30h
                jb       return_common
                cmp      al,0Ah
                cmc
                jae      return_common
                and      al,5Fh
                sub      al,7
                cmp      al,0Ah
                jb       return_hex_digit_status
                cmp      al,10h
                cmc

return_hex_digit_status:
                ret

; Append a hex byte or quoted string at BX. Doubled quotes represent a literal quote.

parse_byte_or_string:
                call     skip_opt_comma
                call     peek_hex_digit
                jb       test_quoted_byte_list
                mov      cx,2
                call     parse_hex_number
                mov      [bx],dl
                inc      bx

accept_byte_list_item:
                clc
                ret

test_quoted_byte_list:
                mov      al,[si]
                cmp      al,27h
                je       begin_byte_list_quote
                cmp      al,22h
                je       begin_byte_list_quote
                stc
                ret

begin_byte_list_quote:
                mov      ah,al
                inc      si

read_byte_list_quote:
                lodsb
                cmp      al,0Dh
                je       syntax_error_previous
                cmp      al,ah
                jne      store_byte_list_character
                cmp      ah,[si]
                jne      accept_byte_list_item
                inc      si

store_byte_list_character:
                mov      [bx],al
                inc      bx
                jmp      short read_byte_list_quote

; Build a nonempty byte/string list in the shared command buffer and require end of command.

parse_byte_list:
                mov      bx,cmd_buffer

parse_next_byte_list_item:
                call     parse_byte_or_string
                jae      parse_next_byte_list_item
                sub      bx,cmd_buffer
                je       syntax_error

require_cmd_end:
                call     skip_whitespace
                jne      syntax_error

require_cmd_end_return:
                ret

syntax_error_previous:
                dec      si

; Align a caret under the offending command character, report the error, and abandon the command.

syntax_error:
                sub      si,cmd_buffer_before
                mov      cx,si
                call     print_spaces
                mov      si,offset syntax_error_message

print_error_return_prompt:
                call     print_highbit_string
                jmp      cmd_loop

; Parse [segment:]offset using BP as default segment; CS:/DS:/ES:/SS: use saved target values.

parse_addr:
                call     skip_opt_comma
                mov      al,[si+1]
                cmp      al,53h
                je       parse_saved_segment_name
                mov      cx,4
                call     parse_hex_number
                mov      ax,bp
                cmp      byte ptr [si],3Ah
                jne      require_cmd_end_return
                push     dx

parse_offset_after_colon:
                inc      si
                mov      cx,4
                call     parse_hex_number
                pop      ax
                ret

parse_saved_segment_name:
                mov      al,[si]
                mov      di,offset seg_name_letters
                mov      cx,4
                push     es
                push     cs
                pop      es
                repne    scasb
                pop      es
                jne      syntax_error
                inc      si
                inc      si
                shl      cx,1
                mov      bx,cx
                push     word ptr [bx+saved_ds]
                cmp      byte ptr [si],3Ah
                jne      syntax_error
                jmp      short parse_offset_after_colon

seg_name_letters                    label byte
                db       "CSED"

enter_byte_list:
                call     parse_byte_list
                pop      di
                pop      es
                mov      si,cmd_buffer
                mov      cx,bx
                rep      movsb
                ret

; E: write a byte list directly, or edit memory interactively when the list is omitted.

cmd_enter:
                mov      bp,word ptr ds:[saved_ds]
                call     parse_addr
                push     ax
                push     dx
                call     skip_whitespace
                jne      enter_byte_list
                pop      di
                pop      es

enter_display_address:
                call     print_es_di
                call     print_space
                call     print_space

enter_display_current_byte:
                mov      al,es:[di]
                call     print_hex_byte

enter_display_separator:
                mov      al,2Eh
                call     print_char
                mov      cx,2
                mov      dx,0

enter_read_next_nibble:
                call     read_echoed_char
                mov      ah,al
                call     convert_hex_digit
                xchg     ah,al
                jb       enter_dispatch_key
                mov      dh,dl
                mov      dl,ah
                loop     enter_read_next_nibble

enter_read_terminating_key:
                call     read_echoed_char

enter_dispatch_key:
                cmp      al,8
                je       enter_backspace_nibble
                cmp      al,7Fh
                je       enter_erase_delete_key
                cmp      al,2Dh
                je       enter_previous_byte
                cmp      al,0Dh
                je       finish_enter_command
                cmp      al,20h
                je       enter_next_byte
                mov      al,8
                call     print_char
                call     erase_echoed_char
                jcxz     enter_read_terminating_key
                jmp      short enter_read_next_nibble

enter_erase_delete_key:
                mov      al,8
                call     print_char

enter_backspace_nibble:
                cmp      cl,2
                je       enter_display_separator
                inc      cl
                mov      dl,dh
                mov      dh,ch
                call     erase_echoed_char
                jmp      short enter_read_next_nibble

; Commit the entered nibbles when present; advance DI to the next byte.

commit_entered_byte:
                cmp      cl,2
                je       advance_enter_address
                push     cx
                mov      cl,4
                shl      dh,cl
                pop      cx
                or       dl,dh
                mov      byte ptr es:[di],dl

advance_enter_address:
                inc      di
                ret

enter_next_byte:
                call     commit_entered_byte
                inc      cx
                inc      cx
                call     print_spaces
                mov      ax,di
                and      al,7
                jne      enter_display_current_byte

enter_new_row:
                call     print_crlf
                jmp      enter_display_address

enter_previous_byte:
                call     commit_entered_byte
                dec      di
                dec      di
                jmp      short enter_new_row

finish_enter_command:
                call     commit_entered_byte
                jmp      print_crlf


read_echoed_char:
        xor ah,ah
        int 16h
        jmp print_char
; Display saved target registers/flags and the instruction at saved CS:IP.

display_regs:
                mov      si,offset reg_names
                mov      bx,saved_ax
                mov      byte ptr ds:[regs_remaining],0Dh
                mov      ch,0
                mov      cl,8

display_register_row:
                sub      ds:[regs_remaining],cl
                call     print_reg_row
                call     print_crlf
                mov      ch,0
                mov      cl,8
                cmp      cl,ds:[regs_remaining]
                jl       display_register_row
                mov      cl,ds:[regs_remaining]
                call     print_reg_row
                call     print_space
                call     display_flags
                call     print_crlf
                mov      ax,word ptr ds:[saved_ip]
                mov      word ptr ds:[unassemble_offset],ax
                push     ax
                mov      ax,word ptr ds:[saved_cs]
                mov      word ptr ds:[unassemble_seg],ax
                push     ax
                mov      word ptr ds:[def_op_seg],0FFFFh
                call     disasm_insn
                pop      word ptr ds:[unassemble_seg]
                pop      word ptr ds:[unassemble_offset]
                mov      ax,word ptr ds:[def_op_seg]
                cmp      al,0FFh
                je       finish_register_display
                cmp      ah,0FFh
                je       select_operand_segment
                xchg     al,ah

select_operand_segment:
                cbw
                mov      bx,ax
                shl      bx,1
                mov      ax,word ptr cs:[bx+seg_reg_names]
                call     print_char
                xchg     al,ah
                call     print_char
                mov      al,3Ah
                call     print_char
                mov      dx,word ptr ds:[effective_addr]
                call     print_hex_word
                mov      al,3Dh
                call     print_char
                mov      bx,word ptr cs:[bx+seg_reg_pointers]
                push     ds
                mov      ds,[bx]
                mov      bx,dx
                mov      dx,word ptr [bx]
                pop      ds
                test     byte ptr ds:[op_is_word],0FFh
                je       display_byte_operand_value
                call     print_hex_word

finish_register_display:
                jmp      print_crlf

display_byte_operand_value:
                mov      al,dl
                call     print_hex_byte
                jmp      print_crlf

display_all_registers:
                jmp      display_regs

; R: select a saved register or flags, display it, then accept a replacement value.

cmd_regs:
                call     skip_opt_comma
                je       display_all_registers
                mov      dl,[si]
                inc      si
                mov      dh,[si]
                cmp      dh,0Dh
                je       test_flags_register
                inc      si
                call     require_cmd_end
                cmp      dh,20h
                je       test_flags_register
                mov      di,offset reg_names
                xchg     dx,ax
                push     cs
                pop      es
                mov      cx,0Eh
                repne    scasw
                jne      bad_register_error
                or       cx,cx
                jne      display_selected_register
                dec      di
                dec      di
                mov      ax,word ptr cs:[di-2]

display_selected_register:
                call     print_char
                mov      al,ah
                call     print_char
                call     print_space
                push     ds
                pop      es
                mov      bx,di
                sub      bx,offset reg_names+2
                add      bx,saved_ax
                mov      dx,word ptr [bx]
                call     print_hex_word
                call     print_crlf
                mov      al,3Ah
                call     print_char
                call     read_cmd_line
                call     skip_whitespace
                je       return_register_command
                mov      cx,4
                call     parse_hex_digits
                call     require_cmd_end
                mov      [bx],dx

return_register_command:
                ret

bad_register_error:
                mov      ax,5242h
                jmp      print_two_letter_error

test_flags_register:
                cmp      dl,46h
                jne      bad_register_error
                call     display_flags
                mov      al,2Dh
                call     print_char
                call     read_cmd_line
                call     skip_whitespace
                xor      bx,bx
                mov      dx,word ptr ds:[saved_flags]

parse_flag_name_pair:
                lodsw
                cmp      al,0Dh
                je       save_target_flags
                cmp      ah,0Dh
                je       bad_flag_error
                mov      di,offset flag_set_names
                mov      cx,20h
                push     cs
                pop      es
                repne    scasw
                jne      bad_flag_error
                mov      ch,cl
                and      cl,0Fh
                mov      ax,1
                rol      ax,cl
                test     bx,ax
                jne      duplicate_flag_error
                or       bx,ax
                or       dx,ax
                test     ch,10h
                jne      parse_next_flag_pair
                xor      dx,ax

parse_next_flag_pair:
                call     skip_opt_comma
                jmp      short parse_flag_name_pair

; CS:SI names registers; BX addresses their saved words. Print CX name=value pairs.

print_reg_row:
                lods     word ptr cs:[si]
                call     print_char
                mov      al,ah
                call     print_char
                mov      al,3Dh
                call     print_char
                mov      dx,word ptr [bx]
                inc      bx
                inc      bx
                call     print_hex_word
                call     print_space
                call     print_space
                loop     print_reg_row
                ret

duplicate_flag_error:
                mov      ax,4644h

save_flags_before_error:
                call     save_target_flags

print_two_letter_error:
                call     print_char
                mov      al,ah
                call     print_char
                mov      si,offset reg_error_suffix
                jmp      print_error_return_prompt

save_target_flags:
                mov      word ptr ds:[saved_flags],dx
                ret

bad_flag_error:
                mov      ax,4642h
                jmp      short save_flags_before_error

; Select set/clear flag-name pairs by shifting the saved flags through carry.

display_flags:
                mov      si,offset flag_set_names
                mov      cx,10h
                mov      dx,word ptr ds:[saved_flags]

select_flag_name:
                lods     word ptr cs:[si]
                shl      dx,1
                jb       emit_visible_flag_name
                mov      ax,word ptr cs:[si+1Eh]

emit_visible_flag_name:
                or       ax,ax
                je       advance_flag_bit
                call     print_char
                mov      al,ah
                call     print_char
                call     print_space

advance_flag_bit:
                loop     select_flag_name
                ret

; T: set the target trap flag and execute the requested number of instructions.

cmd_trace:
                call     parse_execution_addr
                call     skip_opt_comma
                call     peek_hex_digit
                mov      dx,1
                jb       save_requested_trace_count
                mov      cx,4
                call     parse_hex_number

save_requested_trace_count:
                mov      word ptr ds:[trace_count],dx
                call     require_cmd_end

resume_single_step:
                mov      word ptr ds:[breakpt_count],0
                or       byte ptr ds:[saved_flags_high],1

; Install the trace and breakpoint vectors before resuming the target.
install_debug_traps:
        cli
        xor ax,ax
        mov es,ax
        mov word ptr es:[4],offset capture_target_regs
        mov word ptr es:[6],cs
        mov word ptr es:[0ch],offset breakpt_trap
        mov word ptr es:[0eh],cs
        mov sp,saved_ax
                pop      ax
                pop      bx
                pop      cx
                pop      dx
                pop      bp
                pop      bp
                pop      si
                pop      di
                pop      es
                pop      es
                pop      ss
                mov      sp,word ptr ds:[saved_sp]
                push     word ptr ds:[saved_flags]
                push     word ptr ds:[saved_cs]
                push     word ptr ds:[saved_ip]
                mov      ds,ds:[saved_ds]
                iret

display_next_trace:
                call     print_crlf
                call     display_regs
                jmp      short resume_single_step

; The CPU placed IP, CS and FLAGS on the target stack. Save scratch
; registers there before resolving the workspace independently of target DS.
breakpt_trap:
        push bp
        mov bp,sp
        dec word ptr [bp+2]
        pop bp
capture_target_regs:
        push ds
        push ax
        push cx
        push bp
        xor ax,ax
        mov ds,ax
        call workspace_segment
        mov ds,ax
        pop word ptr ds:[saved_bp]
        pop word ptr ds:[saved_cx]
        pop word ptr ds:[saved_ax]
        pop word ptr ds:[saved_ds]
        mov word ptr ds:[saved_es],es
        mov word ptr ds:[saved_bx],bx
        mov word ptr ds:[saved_dx],dx
        mov word ptr ds:[saved_si],si
        mov word ptr ds:[saved_di],di
        mov word ptr ds:[saved_ss],ss
        pop word ptr ds:[saved_ip]
        pop word ptr ds:[saved_cs]
        pop ax
        and ah,0feh
        mov word ptr ds:[saved_flags],ax
        mov word ptr ds:[saved_sp],sp
        mov ax,ds
        mov ss,ax
        mov sp,stack_top
        mov es,ax
        sti
        cld
                dec      word ptr ds:[trace_count]
                je       restore_breakpt_bytes
                jmp      display_next_trace

; Restore the original byte at every temporary breakpoint before returning to the prompt.

restore_breakpt_bytes:
                call     remove_breakpoints
display_stopped_program:
                call     print_crlf
                call     display_regs
                jmp      cmd_loop

; I: read a byte from the specified hardware port and print it.

cmd_input_port:
                mov      cx,4
                call     parse_hex_number
                call     require_cmd_end
                in       al,dx
                call     print_hex_byte
                jmp      print_crlf

; O: parse a port and byte, then write that byte with OUT.

cmd_output_port:
                mov      cx,4
                call     parse_hex_number
                push     dx
                mov      cx,2
                call     parse_hex_number
                call     require_cmd_end
                xchg     dx,ax
                pop      dx
                out      dx,al

keep_execution_address:
                ret

; An optional =address replaces the saved execution CS:IP; otherwise leave it unchanged.

parse_execution_addr:
                mov      bp,word ptr ds:[saved_cs]
                call     skip_opt_comma
                cmp      byte ptr [si],3Dh
                jne      keep_execution_address
                inc      si
                call     parse_addr
                mov      word ptr ds:[saved_cs],ax
                mov      word ptr ds:[saved_ip],dx
                ret

; G: parse up to ten breakpoint addresses, save their original bytes, and insert CC opcodes.

cmd_go:
                call     parse_execution_addr
                xor      bx,bx
                mov      di,breakpt_table

parse_next_breakpoint:
                call     skip_opt_comma
                je       install_breakpts
                mov      bp,word ptr ds:[saved_cs]
                push     di
                push     bx
                call     parse_addr
                pop      bx
                pop      di
                inc      bx
                cmp      di,breakpt_table+50
                jae      too_many_breakpoints
                mov      [di],dx
                mov      [di+2],ax
                add      di,5
                jmp      short parse_next_breakpoint
too_many_breakpoints:
                mov      ax,5042h
                jmp      print_two_letter_error

install_breakpts:
                mov      word ptr ds:[breakpt_count],0
                mov      cx,bx
                jcxz     resume_until_breakpoint
                mov      di,breakpt_table
                push     ds

install_breakpts_lds:
                lds      si,dword ptr es:[di]
                add      di,4
                movsb
                mov      byte ptr [si-1],0cch
                cmp      byte ptr [si-1],0cch
                jne      readonly_breakpoint
                inc      word ptr es:[breakpt_count]
                loop     install_breakpts_lds
                pop      ds
                jmp      short resume_until_breakpoint

readonly_breakpoint:
                pop      ds
                call     remove_breakpoints
                mov      si,offset readonly_message
                jmp      print_error_return_prompt

readonly_message db "Breakpoint is read-only",13,8ah

; Restore in reverse installation order, including repeated addresses.
remove_breakpoints:
                mov      cx,word ptr ds:[breakpt_count]
                jcxz     breakpoints_done
                mov      si,cx
                shl      si,1
                shl      si,1
                add      si,cx
                add      si,breakpt_table
                push     es
remove_last_breakpoint:
                sub      si,5
                les      di,dword ptr [si]
                mov      al,[si+4]
                mov      es:[di],al
                loop     remove_last_breakpoint
                pop      es
                mov      word ptr ds:[breakpt_count],0
breakpoints_done:
                ret

resume_until_breakpoint:
                mov      word ptr ds:[trace_count],1
                jmp      install_debug_traps

; U: disassemble a range and retain the next instruction address for another U command.

cmd_unassemble:
                mov      bp,word ptr ds:[saved_cs]
                mov      di,unassemble_offset
                mov      cx,80h
                shr      cx,1
                shr      cx,1
                call     parse_opt_range
                mov      word ptr ds:[unassemble_offset],dx
                mov      word ptr ds:[unassemble_seg],ax
                mov      word ptr ds:[unassemble_remaining],cx

unassemble_next_instruction:
                call     disasm_insn
                call     print_crlf
                test     word ptr ds:[unassemble_remaining],0FFFFh
                jne      unassemble_next_instruction
                ret

; Fetch from the target CS:IP cursor, echo its hex byte, and update byte/range counts.

fetch_insn_byte:
                push     ds
                lds      si,dword ptr ds:[unassemble_offset]
                lodsb
                pop      ds
                mov      word ptr ds:[unassemble_offset],si
                push     ax
                call     print_hex_byte
                mov      si,word ptr ds:[unassemble_remaining]
                or       si,si
                je       count_instruction_byte
                dec      si
                mov      word ptr ds:[unassemble_remaining],si

count_instruction_byte:
                inc      byte ptr ds:[insn_byte_count]
                pop      ax
                ret

; Segment override: save its selector, discard this handler return, and finish prefix output.

decode_seg_override:
                call     decode_seg_reg
                mov      byte ptr ds:[override_seg],al

finish_prefix_output:
                pop      bx
                call     print_disasm_line
                call     print_crlf

; Read an opcode and dispatch through its mnemonic/handler entry in opcode_dispatch.

disasm_insn:
                push     ds
                lds      si,dword ptr ds:[unassemble_offset]
                call     print_ds_si
                pop      ds
                call     print_space
                mov      byte ptr ds:[insn_byte_count],0
                mov      di,op_text
                mov      al,20h
                mov      cx,17h
                rep      stosb
                mov      byte ptr [di],0A0h
                call     fetch_insn_byte
                mov      ah,0
                mov      bx,ax
                and      al,1
                mov      byte ptr ds:[op_is_word],al
                mov      al,bl
                shl      bx,1
                shl      bx,1
                add      bx,offset opcode_dispatch
                mov      dx,word ptr cs:[bx]
                mov      word ptr ds:[current_mnemonic],dx
                mov      di,op_text
                call     word ptr cs:[bx+2]

; Pad the instruction bytes, then print the selected mnemonic and constructed operand string.

print_disasm_line:
                mov      si,unassemble_offset
                mov      ah,ds:[insn_byte_count]
                add      ah,ah
                mov      al,0Eh
                sub      al,ah
                cbw
                xchg     cx,ax
                call     print_spaces
                mov      si,word ptr ds:[current_mnemonic]
                call     print_highbit_string
                mov      al,9
                call     print_char
                mov      si,op_text
print_operands:
                lodsb
                call     print_char
                test     al,80h
                jz       print_operands
                ret

; Split the following ModR/M byte into r/m, reg and mode fields.

decode_modrm:
                call     fetch_insn_byte
                mov      ah,al
                and      al,7
                mov      byte ptr ds:[modrm_rm],al
                shr      ah,1
                shr      ah,1
                shr      ah,1
                mov      al,ah
                and      al,7
                mov      byte ptr ds:[modrm_reg],al
                shr      ah,1
                shr      ah,1
                shr      ah,1
                mov      byte ptr ds:[modrm_mode],ah
                ret

; Group 1: select the arithmetic mnemonic from ModR/M, then format r/m and immediate.

decode_group1_imm:
                mov      bx,offset arithmetic_mnemonics
                call     select_group_mnemonic

format_group1_size:
                call     append_op_size
                jmp      short append_immediate_separator

decode_modrm_imm:
                call     decode_modrm
                jmp      short format_group1_size

decode_accumulator_imm:
                xor      al,al

append_opcode_register:
                call     append_reg

append_immediate_separator:
                mov      al,2Ch
                stosb
                test     byte ptr ds:[op_is_word],0FFh
                jne      append_word_imm

append_byte_imm:
                call     fetch_insn_byte
                jmp      short append_hex_byte

; Fetch far offset and segment words; print them in segment:offset order.

append_far_pointer:
                push     di
                mov      di,far_pointer_work
                call     append_word_imm
                pop      di
                call     append_word_imm
                mov      al,3Ah
                stosb
                mov      si,far_pointer_work
                mov      cx,4

append_far_offset_digits:
                lodsb
                stosb
                loop     append_far_offset_digits
                ret

; Fetch a little-endian word and append four hexadecimal digits.

append_word_imm:
                call     fetch_insn_byte
                mov      dl,al
                call     fetch_insn_byte
                mov      dh,al
                call     append_hex_byte
                mov      al,dl

; Append AL as two hex digits at ES:DI; preserve the original DAA conversion.

append_hex_byte:
                mov      ah,al
                shr      al,1
                shr      al,1
                shr      al,1
                shr      al,1
                call     append_hex_nibble
                mov      al,ah

append_hex_nibble:
                and      al,0Fh
                add      al,90h
                daa
                adc      al,40h
                daa
                stosb
                ret

decode_aam_aad_base:
                call     fetch_insn_byte
                cmp      al,0Ah
                jne      append_hex_byte
                ret

decode_group1_signed:
                mov      bx,offset arithmetic_mnemonics
                call     select_group_mnemonic
                call     append_op_size
                mov      al,2Ch
                stosb

; Sign-extend an 8-bit displacement and append its explicit + or - magnitude.

append_signed_disp:
                call     fetch_insn_byte
                cbw
                mov      dx,ax
                mov      ah,al
                mov      al,2Bh
                or       ah,ah
                jns      append_displacement_sign
                mov      al,2Dh
                neg      ah

append_displacement_sign:
                stosb
                mov      al,ah
                jmp      short append_hex_byte

decode_rm_reg:
                call     decode_rm_op
                mov      al,2Ch
                stosb

append_reg_field:
                mov      al,ds:[modrm_reg]

; Append one register name; operand_is_word selects the byte or word table.

append_reg:
                mov      si,offset byte_reg_names
                cmp      byte ptr ds:[op_is_word],1
                jne      copy_encoded_register_name

append_word_reg:
                mov      si,offset word_reg_names

copy_encoded_register_name:
                cbw
                add      si,ax
                add      si,ax
                lods     word ptr cs:[si]
                stosw
                ret

decode_seg_reg:
                shr      al,1
                shr      al,1
                shr      al,1

append_seg_reg:
                and      al,3
                mov      si,offset seg_reg_names
                jmp      short copy_encoded_register_name

decode_word_reg:
                and      al,7
                jmp      short append_word_reg

decode_rm_seg:
                mov      byte ptr ds:[op_is_word],1
                call     decode_rm_op
                mov      al,2Ch
                stosb
                mov      al,ds:[modrm_reg]
                jmp      short append_seg_reg

decode_seg_rm:
                call     decode_modrm
                call     append_seg_reg
                mov      byte ptr ds:[op_is_word],1
                jmp      short append_comma_rm

decode_rm_op:
                call     decode_modrm
                jmp      short append_rm_op

decode_reg_rm:
                mov      byte ptr ds:[op_is_word],1

decode_reg_rm_fields:
                call     decode_modrm
                call     append_reg_field

append_comma_rm:
                mov      al,2Ch
                stosb

; Format ModR/M r/m: register mode, direct address, or 8086 base/index plus displacement.

append_rm_op:
                cmp      byte ptr ds:[modrm_mode],3
                mov      al,ds:[modrm_rm]
                je       append_reg
                xor      bx,bx
                mov      byte ptr ds:[def_op_seg],3
                mov      byte ptr [di],5Bh
                inc      di
                cmp      al,6
                jne      select_address_base_register
                cmp      byte ptr ds:[modrm_mode],0
                je       append_direct_address_word

select_address_base_register:
                mov      dl,al
                cmp      al,1
                jbe      use_bx_based_address
                cmp      al,7
                je       use_bx_based_address
                cmp      al,3
                jbe      use_bp_based_address
                cmp      al,6
                jne      test_address_index_needed

use_bp_based_address:
                mov      bx,word ptr ds:[saved_bp]
                mov      byte ptr ds:[def_op_seg],2
                mov      ax,5042h

append_rm_op_stosw:
                stosw

test_address_index_needed:
                cmp      dl,4
                jae      test_address_index_register
                mov      al,2Bh
                stosb

test_address_index_register:
                cmp      dl,6
                jae      append_modrm_displacement
                and      dl,1
                je       use_si_index_register
                add      bx,word ptr ds:[saved_di]
                mov      ax,4944h

append_rm_op_stosw_2:
                stosw

append_modrm_displacement:
                mov      al,ds:[modrm_mode]
                or       al,al
                je       close_memory_operand
                cmp      al,2
                je       append_word_displacement_sign
                call     append_signed_disp

add_effective_displacement:
                add      bx,dx

close_memory_operand:
                mov      al,5Dh
                stosb
                mov      word ptr ds:[effective_addr],bx

return_op:
                ret

append_word_displacement_sign:
                mov      al,2Bh
                stosb

append_direct_address_word:
                call     append_word_imm
                jmp      short add_effective_displacement

use_bx_based_address:
                mov      bx,word ptr ds:[saved_bx]
                mov      ax,5842h
                jmp      short append_rm_op_stosw

use_si_index_register:
                add      bx,word ptr ds:[saved_si]
                mov      ax,4953h
                jmp      short append_rm_op_stosw_2

; Short relative branch: add the signed byte to the updated instruction cursor.

decode_short_rel:
                call     fetch_insn_byte
                cbw
                add      ax,word ptr ds:[unassemble_offset]
                xchg     dx,ax

append_relative_target:
                mov      al,dh
                call     append_hex_byte
                mov      al,dl
                jmp      append_hex_byte

; Near relative branch: add the word displacement to the updated instruction cursor.

decode_near_rel:
                call     fetch_insn_byte
                mov      dl,al
                call     fetch_insn_byte
                mov      dh,al
                add      dx,word ptr ds:[unassemble_offset]
                jmp      short append_relative_target

decode_accumulator_exchange:
                and      al,7
                call     append_word_reg
                mov      al,2Ch
                stosb
                xor      al,al
                jmp      append_word_reg

decode_accumulator_memory:
                xor      al,al
                call     append_reg
                mov      al,2Ch
                stosb

append_direct_memory:
                mov      al,5Bh
                stosb
                xor      bx,bx
                mov      byte ptr ds:[def_op_seg],3
                jmp      append_direct_address_word

decode_memory_accumulator:
                call     append_direct_memory
                mov      al,2Ch
                stosb
                xor      al,al
                jmp      append_reg

decode_byte_reg_imm:
                mov      byte ptr ds:[op_is_word],0
                jmp      short decode_word_reg_imm_and

decode_word_reg_imm:
                mov      byte ptr ds:[op_is_word],1

decode_word_reg_imm_and:
                and      al,7
                jmp      append_opcode_register

decode_long_return:
                mov      al,4Ch
                stosb
                ret

decode_far_return:
                mov      ax,2C4Ch
                stosw
                jmp      append_word_imm

decode_int3:
                mov      byte ptr [di],33h
                ret

decode_escape:
                and      al,7
                mov      dl,al
                call     decode_modrm
                shl      dl,1
                shl      dl,1
                shl      dl,1
                or       al,dl
                call     append_hex_byte
                cmp      byte ptr ds:[modrm_mode],3
                je       append_escape_register
                mov      byte ptr ds:[op_is_word],1
                jmp      append_comma_rm

append_escape_register:
                mov      al,2Ch
                stosb
                mov      al,ds:[modrm_rm]
                and      al,7
                jmp      append_hex_byte

decode_dx_port:
                mov      word ptr [di],5844h
                ret

decode_group2:
                mov      bx,offset shift_mnemonics
                call     select_group_mnemonic

; Add B,/W, for memory operands when their size is not implied by a register.

append_op_size:
                cmp      byte ptr ds:[modrm_mode],3
                je       format_sized_rm_operand
                mov      ax,2C42h
                test     byte ptr ds:[op_is_word],0FFh
                je       store_operand_size_marker
                mov      al,57h

store_operand_size_marker:
                stosw

format_sized_rm_operand:
                jmp      append_rm_op

decode_shift_count:
                call     decode_group2
                mov      al,2Ch
                stosb
                mov      word ptr [di],4C43h
                ret

; Use the ModR/M reg field to select a grouped opcode mnemonic.

select_group_mnemonic:
                call     decode_modrm
                mov      dl,al
                cbw
                shl      ax,1
                add      bx,ax
                mov      ax,word ptr cs:[bx]
                mov      word ptr ds:[current_mnemonic],ax
                mov      al,dl
                ret

; Group 3: TEST/NOT/NEG/MUL/IMUL/DIV/IDIV, with immediate only for TEST.

decode_group3:
                mov      bx,offset unary_mnemonics
                call     select_group_mnemonic
                or       al,al
                je       format_test_immediate
                cmp      al,4
                jb       append_op_size
                xor      al,al
                call     append_reg
                jmp      append_comma_rm

format_test_immediate:
                jmp      format_group1_size

; Groups 4/5: INC/DEC/CALL/JMP/PUSH, adding the long marker for far forms.

decode_group45:
                mov      bx,offset group45_mnemonics
                call     select_group_mnemonic
                cmp      al,2
                jb       append_op_size
                cmp      al,6
                jae      format_group45_rm_operand
                test     al,1
                je       format_group45_rm_operand
                mov      ax,2C4Ch
                stosw

format_group45_rm_operand:
                jmp      append_rm_op

; Two-byte register names indexed by opcode/ModR/M fields.

byte_reg_names                      label byte
                db       "ALCLDLBLAHCHDHBH"

word_reg_names                      label byte
                db       "AXCXDXBXSPBPSIDI"

seg_reg_names                       label byte
                db       "ESCSSSDS"

; 256 entries, indexed by opcode*4: mnemonic pointer followed by formatting callback.

opcode_dispatch                     label word
                dw       offset mnemonic_add
                dw       offset decode_rm_reg
                dw       offset mnemonic_add
                dw       offset decode_rm_reg
                dw       offset mnemonic_add
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_add
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_add
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_add
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_push
                dw       offset decode_seg_reg
                dw       offset mnemonic_pop
                dw       offset decode_seg_reg
                dw       offset mnemonic_or
                dw       offset decode_rm_reg
                dw       offset mnemonic_or
                dw       offset decode_rm_reg
                dw       offset mnemonic_or
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_or
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_or
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_or
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_push
                dw       offset decode_seg_reg
                dw       offset mnemonic_pop
                dw       offset decode_seg_reg
                dw       offset mnemonic_adc
                dw       offset decode_rm_reg
                dw       offset mnemonic_adc
                dw       offset decode_rm_reg
                dw       offset mnemonic_adc
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_adc
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_adc
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_adc
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_push
                dw       offset decode_seg_reg
                dw       offset mnemonic_pop
                dw       offset decode_seg_reg
                dw       offset mnemonic_sbb
                dw       offset decode_rm_reg
                dw       offset mnemonic_sbb
                dw       offset decode_rm_reg
                dw       offset mnemonic_sbb
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_sbb
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_sbb
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_sbb
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_push
                dw       offset decode_seg_reg
                dw       offset mnemonic_pop
                dw       offset decode_seg_reg
                dw       offset mnemonic_and
                dw       offset decode_rm_reg
                dw       offset mnemonic_and
                dw       offset decode_rm_reg
                dw       offset mnemonic_and
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_and
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_and
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_and
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_seg
                dw       offset decode_seg_override
                dw       offset mnemonic_daa
                dw       offset return_op
                dw       offset mnemonic_sub
                dw       offset decode_rm_reg
                dw       offset mnemonic_sub
                dw       offset decode_rm_reg
                dw       offset mnemonic_sub
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_sub
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_sub
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_sub
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_seg
                dw       offset decode_seg_override
                dw       offset mnemonic_das
                dw       offset return_op
                dw       offset mnemonic_xor
                dw       offset decode_rm_reg
                dw       offset mnemonic_xor
                dw       offset decode_rm_reg
                dw       offset mnemonic_xor
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_xor
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_xor
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_xor
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_seg
                dw       offset decode_seg_override
                dw       offset mnemonic_aaa
                dw       offset return_op
                dw       offset mnemonic_cmp
                dw       offset decode_rm_reg
                dw       offset mnemonic_cmp
                dw       offset decode_rm_reg
                dw       offset mnemonic_cmp
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_cmp
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_cmp
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_cmp
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_seg
                dw       offset decode_seg_override
                dw       offset mnemonic_aas
                dw       offset return_op
                dw       offset mnemonic_inc
                dw       offset decode_word_reg
                dw       offset mnemonic_inc
                dw       offset decode_word_reg
                dw       offset mnemonic_inc
                dw       offset decode_word_reg
                dw       offset mnemonic_inc
                dw       offset decode_word_reg
                dw       offset mnemonic_inc
                dw       offset decode_word_reg
                dw       offset mnemonic_inc
                dw       offset decode_word_reg
                dw       offset mnemonic_inc
                dw       offset decode_word_reg
                dw       offset mnemonic_inc
                dw       offset decode_word_reg
                dw       offset mnemonic_dec
                dw       offset decode_word_reg
                dw       offset mnemonic_dec
                dw       offset decode_word_reg
                dw       offset mnemonic_dec
                dw       offset decode_word_reg
                dw       offset mnemonic_dec
                dw       offset decode_word_reg
                dw       offset mnemonic_dec
                dw       offset decode_word_reg
                dw       offset mnemonic_dec
                dw       offset decode_word_reg
                dw       offset mnemonic_dec
                dw       offset decode_word_reg
                dw       offset mnemonic_dec
                dw       offset decode_word_reg
                dw       offset mnemonic_push
                dw       offset decode_word_reg
                dw       offset mnemonic_push
                dw       offset decode_word_reg
                dw       offset mnemonic_push
                dw       offset decode_word_reg
                dw       offset mnemonic_push
                dw       offset decode_word_reg
                dw       offset mnemonic_push
                dw       offset decode_word_reg
                dw       offset mnemonic_push
                dw       offset decode_word_reg
                dw       offset mnemonic_push
                dw       offset decode_word_reg
                dw       offset mnemonic_push
                dw       offset decode_word_reg
                dw       offset mnemonic_pop
                dw       offset decode_word_reg
                dw       offset mnemonic_pop
                dw       offset decode_word_reg
                dw       offset mnemonic_pop
                dw       offset decode_word_reg
                dw       offset mnemonic_pop
                dw       offset decode_word_reg
                dw       offset mnemonic_pop
                dw       offset decode_word_reg
                dw       offset mnemonic_pop
                dw       offset decode_word_reg
                dw       offset mnemonic_pop
                dw       offset decode_word_reg
                dw       offset mnemonic_pop
                dw       offset decode_word_reg
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_jo
                dw       offset decode_short_rel
                dw       offset mnemonic_jno
                dw       offset decode_short_rel
                dw       offset mnemonic_jc
                dw       offset decode_short_rel
                dw       offset mnemonic_jnc
                dw       offset decode_short_rel
                dw       offset mnemonic_jz
                dw       offset decode_short_rel
                dw       offset mnemonic_jnz
                dw       offset decode_short_rel
                dw       offset mnemonic_jbe
                dw       offset decode_short_rel
                dw       offset mnemonic_ja
                dw       offset decode_short_rel
                dw       offset mnemonic_js
                dw       offset decode_short_rel
                dw       offset mnemonic_jns
                dw       offset decode_short_rel
                dw       offset mnemonic_jpe
                dw       offset decode_short_rel
                dw       offset mnemonic_jpo
                dw       offset decode_short_rel
                dw       offset mnemonic_jl
                dw       offset decode_short_rel
                dw       offset mnemonic_jge
                dw       offset decode_short_rel
                dw       offset mnemonic_jle
                dw       offset decode_short_rel
                dw       offset mnemonic_jg
                dw       offset decode_short_rel
                dw       offset quit_monitor
                dw       offset decode_group1_imm
                dw       offset quit_monitor
                dw       offset decode_group1_imm
                dw       offset quit_monitor
                dw       offset decode_group1_imm
                dw       offset quit_monitor
                dw       offset decode_group1_signed
                dw       offset mnemonic_test
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_test
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_xchg
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_xchg
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_mov
                dw       offset decode_rm_reg
                dw       offset mnemonic_mov
                dw       offset decode_rm_reg
                dw       offset mnemonic_mov
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_mov
                dw       offset decode_reg_rm_fields
                dw       offset mnemonic_mov
                dw       offset decode_rm_seg
                dw       offset mnemonic_lea
                dw       offset decode_reg_rm
                dw       offset mnemonic_mov
                dw       offset decode_seg_rm
                dw       offset mnemonic_pop
                dw       offset decode_rm_op
                dw       offset mnemonic_nop
                dw       offset return_op
                dw       offset mnemonic_xchg
                dw       offset decode_accumulator_exchange
                dw       offset mnemonic_xchg
                dw       offset decode_accumulator_exchange
                dw       offset mnemonic_xchg
                dw       offset decode_accumulator_exchange
                dw       offset mnemonic_xchg
                dw       offset decode_accumulator_exchange
                dw       offset mnemonic_xchg
                dw       offset decode_accumulator_exchange
                dw       offset mnemonic_xchg
                dw       offset decode_accumulator_exchange
                dw       offset mnemonic_xchg
                dw       offset decode_accumulator_exchange
                dw       offset mnemonic_cbw
                dw       offset return_op
                dw       offset mnemonic_cwd
                dw       offset return_op
                dw       offset mnemonic_call
                dw       offset append_far_pointer
                dw       offset mnemonic_wait
                dw       offset return_op
                dw       offset mnemonic_pushf
                dw       offset return_op
                dw       offset mnemonic_popf
                dw       offset return_op
                dw       offset mnemonic_sahf
                dw       offset return_op
                dw       offset mnemonic_lahf
                dw       offset return_op
                dw       offset mnemonic_mov
                dw       offset decode_accumulator_memory
                dw       offset mnemonic_mov
                dw       offset decode_accumulator_memory
                dw       offset mnemonic_mov
                dw       offset decode_memory_accumulator
                dw       offset mnemonic_mov
                dw       offset decode_memory_accumulator
                dw       offset mnemonic_movsb
                dw       offset return_op
                dw       offset mnemonic_movsw
                dw       offset return_op
                dw       offset mnemonic_cmpsb
                dw       offset return_op
                dw       offset mnemonic_cmpsw
                dw       offset return_op
                dw       offset mnemonic_test
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_test
                dw       offset decode_accumulator_imm
                dw       offset mnemonic_stosb
                dw       offset return_op
                dw       offset mnemonic_stosw
                dw       offset return_op
                dw       offset mnemonic_lodsb
                dw       offset return_op
                dw       offset mnemonic_lodsw
                dw       offset return_op
                dw       offset mnemonic_scasb
                dw       offset return_op
                dw       offset mnemonic_scasw
                dw       offset return_op
                dw       offset mnemonic_mov
                dw       offset decode_byte_reg_imm
                dw       offset mnemonic_mov
                dw       offset decode_byte_reg_imm
                dw       offset mnemonic_mov
                dw       offset decode_byte_reg_imm
                dw       offset mnemonic_mov
                dw       offset decode_byte_reg_imm
                dw       offset mnemonic_mov
                dw       offset decode_byte_reg_imm
                dw       offset mnemonic_mov
                dw       offset decode_byte_reg_imm
                dw       offset mnemonic_mov
                dw       offset decode_byte_reg_imm
                dw       offset mnemonic_mov
                dw       offset decode_byte_reg_imm
                dw       offset mnemonic_mov
                dw       offset decode_word_reg_imm
                dw       offset mnemonic_mov
                dw       offset decode_word_reg_imm
                dw       offset mnemonic_mov
                dw       offset decode_word_reg_imm
                dw       offset mnemonic_mov
                dw       offset decode_word_reg_imm
                dw       offset mnemonic_mov
                dw       offset decode_word_reg_imm
                dw       offset mnemonic_mov
                dw       offset decode_word_reg_imm
                dw       offset mnemonic_mov
                dw       offset decode_word_reg_imm
                dw       offset mnemonic_mov
                dw       offset decode_word_reg_imm
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_ret
                dw       offset append_word_imm
                dw       offset mnemonic_ret
                dw       offset return_op
                dw       offset mnemonic_les
                dw       offset decode_reg_rm
                dw       offset mnemonic_lds
                dw       offset decode_reg_rm
                dw       offset mnemonic_mov
                dw       offset decode_modrm_imm
                dw       offset mnemonic_mov
                dw       offset decode_modrm_imm
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_ret
                dw       offset decode_far_return
                dw       offset mnemonic_ret
                dw       offset decode_long_return
                dw       offset mnemonic_int
                dw       offset decode_int3
                dw       offset mnemonic_int
                dw       offset append_byte_imm
                dw       offset mnemonic_into
                dw       offset return_op
                dw       offset mnemonic_iret
                dw       offset return_op
                dw       offset quit_monitor
                dw       offset decode_group2
                dw       offset quit_monitor
                dw       offset decode_group2
                dw       offset quit_monitor
                dw       offset decode_shift_count
                dw       offset quit_monitor
                dw       offset decode_shift_count
                dw       offset mnemonic_aam
                dw       offset decode_aam_aad_base
                dw       offset mnemonic_aad
                dw       offset decode_aam_aad_base
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_xlat
                dw       offset return_op
                dw       offset mnemonic_esc
                dw       offset decode_escape
                dw       offset mnemonic_esc
                dw       offset decode_escape
                dw       offset mnemonic_esc
                dw       offset decode_escape
                dw       offset mnemonic_esc
                dw       offset decode_escape
                dw       offset mnemonic_esc
                dw       offset decode_escape
                dw       offset mnemonic_esc
                dw       offset decode_escape
                dw       offset mnemonic_esc
                dw       offset decode_escape
                dw       offset mnemonic_esc
                dw       offset decode_escape
                dw       offset mnemonic_loopnz
                dw       offset decode_short_rel
                dw       offset mnemonic_loopz
                dw       offset decode_short_rel
                dw       offset mnemonic_loop
                dw       offset decode_short_rel
                dw       offset mnemonic_jcxz
                dw       offset decode_short_rel
                dw       offset mnemonic_inb
                dw       offset append_byte_imm
                dw       offset mnemonic_inw
                dw       offset append_byte_imm
                dw       offset mnemonic_outb
                dw       offset append_byte_imm
                dw       offset mnemonic_outw
                dw       offset append_byte_imm
                dw       offset mnemonic_call
                dw       offset decode_near_rel
                dw       offset mnemonic_jmp
                dw       offset decode_near_rel
                dw       offset mnemonic_jmp
                dw       offset append_far_pointer
                dw       offset mnemonic_jmps
                dw       offset decode_short_rel
                dw       offset mnemonic_inb
                dw       offset decode_dx_port
                dw       offset mnemonic_inw
                dw       offset decode_dx_port
                dw       offset mnemonic_outb
                dw       offset decode_dx_port
                dw       offset mnemonic_outw
                dw       offset decode_dx_port
                dw       offset mnemonic_lock
                dw       offset finish_prefix_output
                dw       offset mnemonic_db
                dw       offset append_hex_byte
                dw       offset mnemonic_repnz
                dw       offset finish_prefix_output
                dw       offset mnemonic_repz
                dw       offset finish_prefix_output
                dw       offset mnemonic_hlt
                dw       offset return_op
                dw       offset mnemonic_cmc
                dw       offset return_op
                dw       offset quit_monitor
                dw       offset decode_group3
                dw       offset quit_monitor
                dw       offset decode_group3
                dw       offset mnemonic_clc
                dw       offset return_op
                dw       offset mnemonic_stc
                dw       offset return_op
                dw       offset mnemonic_cli
                dw       offset return_op
                dw       offset mnemonic_sti
                dw       offset return_op
                dw       offset mnemonic_cld
                dw       offset return_op
                dw       offset mnemonic_std
                dw       offset return_op
                dw       offset quit_monitor
                dw       offset decode_group45
                dw       offset quit_monitor
                dw       offset decode_group45

; High-bit-terminated mnemonic strings. Pointer aliases may select a suffix.

mnemonic_db                         label byte
                db       "D",0C2h

mnemonic_add                        label byte
                db       "AD",0C4h

mnemonic_adc                        label byte
                db       "AD",0C3h

mnemonic_sub                        label byte
                db       "SU",0C2h

mnemonic_sbb                        label byte
                db       "SB",0C2h

mnemonic_xor                        label byte
                db       "XO",0D2h

mnemonic_or                         label byte
                db       "O",0D2h

mnemonic_and                        label byte
                db       "AN",0C4h

mnemonic_cmp                        label byte
                db       "CM",0D0h

mnemonic_mov                        label byte
                db       "MO",0D6h

mnemonic_aaa                        label byte
                db       "AA",0C1h

mnemonic_aad                        label byte
                db       "AA",0C4h

mnemonic_aam                        label byte
                db       "AA",0CDh

mnemonic_aas                        label byte
                db       "AA",0D3h

mnemonic_call                       label byte
                db       "CAL",0CCh

mnemonic_cbw                        label byte
                db       "CB",0D7h

mnemonic_clc                        label byte
                db       "CL",0C3h

mnemonic_cld                        label byte
                db       "CL",0C4h

mnemonic_cli                        label byte
                db       "CL",0C9h

mnemonic_cmc                        label byte
                db       "CM",0C3h

mnemonic_cmpsb                      label byte
                db       "CMPS",0C2h

mnemonic_cmpsw                      label byte
                db       "CMPS",0D7h

mnemonic_cwd                        label byte
                db       "CW",0C4h

mnemonic_daa                        label byte
                db       "DA",0C1h

mnemonic_das                        label byte
                db       "DA",0D3h

mnemonic_dec                        label byte
                db       "DE",0C3h

mnemonic_div                        label byte
                db       "DI",0D6h

mnemonic_esc                        label byte
                db       "ES",0C3h

mnemonic_hlt                        label byte
                db       "HL",0D4h

mnemonic_idiv                       label byte
                db       "IDI",0D6h

mnemonic_imul                       label byte
                db       "IMU",0CCh

mnemonic_inb                        label byte
                db       "IN",0C2h

mnemonic_inw                        label byte
                db       "IN",0D7h

mnemonic_inc                        label byte
                db       "IN",0C3h

mnemonic_int                        label byte
                db       "IN",0D4h

mnemonic_into                       label byte
                db       "INT",0CFh

mnemonic_iret                       label byte
                db       "IRE",0D4h

mnemonic_ja                         label byte
                db       "J",0C1h

mnemonic_jnc                        label byte
                db       "JN",0C3h

mnemonic_jc                         label byte
                db       "J",0C3h

mnemonic_jbe                        label byte
                db       "JB",0C5h

mnemonic_jcxz                       label byte
                db       "JCX",0DAh

mnemonic_jz                         label byte
                db       "J",0DAh

mnemonic_jg                         label byte
                db       "J",0C7h

mnemonic_jge                        label byte
                db       "JG",0C5h

mnemonic_jl                         label byte
                db       "J",0CCh

mnemonic_jle                        label byte
                db       "JL",0C5h

mnemonic_jmp                        label byte
                db       "JM",0D0h

mnemonic_jnz                        label byte
                db       "JN",0DAh

mnemonic_jpe                        label byte
                db       "JP",0C5h

mnemonic_jpo                        label byte
                db       "JP",0CFh

mnemonic_jmps                       label byte
                db       "JMP",0D3h

mnemonic_jns                        label byte
                db       "JN",0D3h

mnemonic_jno                        label byte
                db       "JN",0CFh

mnemonic_jo                         label byte
                db       "J",0CFh

mnemonic_js                         label byte
                db       "J",0D3h

mnemonic_lahf                       label byte
                db       "LAH",0C6h

mnemonic_lds                        label byte
                db       "LD",0D3h

mnemonic_lea                        label byte
                db       "LE",0C1h

mnemonic_les                        label byte
                db       "LE",0D3h

mnemonic_lock                       label byte
                db       "LOC",0CBh

mnemonic_lodsb                      label byte
                db       "LODS",0C2h

mnemonic_lodsw                      label byte
                db       "LODS",0D7h

mnemonic_loop                       label byte
                db       "LOO",0D0h

mnemonic_loopz                      label byte
                db       "LOOP",0DAh

mnemonic_loopnz                     label byte
                db       "LOOPN",0DAh

mnemonic_movsb                      label byte
                db       "MOVS",0C2h

mnemonic_movsw                      label byte
                db       "MOVS",0D7h

mnemonic_mul                        label byte
                db       "MU",0CCh

mnemonic_neg                        label byte
                db       "NE",0C7h

mnemonic_nop                        label byte
                db       "NO",0D0h

mnemonic_not                        label byte
                db       "NO",0D4h

mnemonic_outb                       label byte
                db       "OUT",0C2h

mnemonic_outw                       label byte
                db       "OUT",0D7h

mnemonic_pop                        label byte
                db       "PO",0D0h

mnemonic_popf                       label byte
                db       "POP",0C6h

mnemonic_push                       label byte
                db       "PUS",0C8h

mnemonic_pushf                      label byte
                db       "PUSH",0C6h

mnemonic_rcl                        label byte
                db       "RC",0CCh

mnemonic_rcr                        label byte
                db       "RC",0D2h

mnemonic_repz                       label byte
                db       "REP",0DAh

mnemonic_repnz                      label byte
                db       "REPN",0DAh

mnemonic_ret                        label byte
                db       "RE",0D4h

mnemonic_rol                        label byte
                db       "RO",0CCh

mnemonic_ror                        label byte
                db       "RO",0D2h

mnemonic_sahf                       label byte
                db       "SAH",0C6h

mnemonic_sar                        label byte
                db       "SA",0D2h

mnemonic_scasb                      label byte
                db       "SCAS",0C2h

mnemonic_scasw                      label byte
                db       "SCAS",0D7h

mnemonic_shl                        label byte
                db       "SH",0CCh

mnemonic_shr                        label byte
                db       "SH",0D2h

mnemonic_stc                        label byte
                db       "ST",0C3h

mnemonic_std                        label byte
                db       "ST",0C4h

mnemonic_sti                        label byte
                db       "ST",0C9h

mnemonic_stosb                      label byte
                db       "STOS",0C2h

mnemonic_stosw                      label byte
                db       "STOS",0D7h

mnemonic_test                       label byte
                db       "TES",0D4h

mnemonic_wait                       label byte
                db       "WAI",0D4h

mnemonic_xchg                       label byte
                db       "XCH",0C7h

mnemonic_xlat                       label byte
                db       "XLA",0D4h

mnemonic_seg                        label byte
                db       "SE",0C7h

mnemonic_invalid                    label byte
                db       "??",0BFh

; Grouped opcode mnemonic pointers, selected by the ModR/M reg field.

shift_mnemonics                     label word
                dw       offset mnemonic_rol
                dw       offset mnemonic_ror
                dw       offset mnemonic_rcl
                dw       offset mnemonic_rcr
                dw       offset mnemonic_shl
                dw       offset mnemonic_shr
                dw       offset mnemonic_invalid
                dw       offset mnemonic_sar

arithmetic_mnemonics                label word
                dw       offset mnemonic_add
                dw       offset mnemonic_or
                dw       offset mnemonic_adc
                dw       offset mnemonic_sbb
                dw       offset mnemonic_and
                dw       offset mnemonic_sub
                dw       offset mnemonic_xor
                dw       offset mnemonic_cmp

unary_mnemonics                     label word
                dw       offset mnemonic_test
                dw       offset mnemonic_invalid
                dw       offset mnemonic_not
                dw       offset mnemonic_neg
                dw       offset mnemonic_mul
                dw       offset mnemonic_imul
                dw       offset mnemonic_div
                dw       offset mnemonic_idiv

group45_mnemonics                   label word
                dw       offset mnemonic_inc
                dw       offset mnemonic_dec
                dw       offset mnemonic_call
                dw       offset mnemonic_call
                dw       offset mnemonic_jmp
                dw       offset mnemonic_jmp
                dw       offset mnemonic_push
                dw       offset mnemonic_invalid

; Pointers to saved ES, CS, SS, DS words, in segment-register encoding order.

seg_reg_pointers                    label word
                dw       saved_es
                dw       saved_cs
                dw       saved_ss
                dw       saved_ds

; Names in saved-register order; PC aliases IP in the R command lookup.

reg_names                           label byte
                db       "AXBXCXDXSPBPSIDIDSESSSCSIPPC"

; Sixteen flag-name pairs in bit order from bit 15 down to bit 0; zero pairs are hidden.

flag_set_names                      label byte
                db       0h,0h,0h,0h,0h,0h,0h,0h,"OVDN"
                db       "EI",0h,0h,"NGZR",0h,0h,"AC",0h,0h,"PE",0h,0h,"CY"

; Names for the clear state of the corresponding flags.

flag_clear_names                    label byte
                db       0h,0h,0h,0h,0h,0h,0h,0h,"NVUP"
                db       "DI",0h,0h,"PLNZ",0h,0h,"NA",0h,0h,"PO",0h,0h,"NC"

syntax_error_message                label byte
                db       "^"

reg_error_suffix                    label byte
                db       " Error",0Dh,8Ah

erase_char_text                     label byte
                db       " ",88h


        db 8191-($-rom_start) dup (0ffh)
        db 0 ; Build rule sets checksum over the complete image.
program ends
end
