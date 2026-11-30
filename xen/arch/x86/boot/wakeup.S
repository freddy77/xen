        .code16

/*
 * The first page of trampoline is permanent, the rest boot-time only.  Reuse
 * the boot logic in the first trampoline page as the stack for S3 wakeup.
 */
        .equ    wakeup_stack, l_trampoline_start + PAGE_SIZE
        .local  wakeup_stack

/*
 * acpi_sleep_prepare() programs the S3 wakeup vector to point here.
 *
 * The ACPI spec says that we shall be entered in Real Mode with:
 *   %cs = entry_S3 >> 4
 *   %ip = entry_S3 & 0xf
 *
 * As entry_S3 is 16-byte aligned, %ip is 0 in practice.
 */
ENTRY(entry_S3)
        cli
        cld

        # setup data segment
        movw    %cs, %ax
        sub     $bootsym(entry_S3) / 16, %ax
        movw    %ax, %ds
        movw    %ax, %ss        # A stack required for BIOS call
        movw    $bootsym(wakeup_stack), %sp

        pushl   $0              # Kill dangerous flag early
        popfl

        push    %ds
        push    $bootsym(1f)
        lret
1:

        # check magic number
        movl    bootsym(real_magic), %eax
        cmpl    $0x12345678, %eax
        jne     bogus_real_magic

        # for acpi_sleep=s3_bios
        testb   $1, bootsym(l_video_flags)
        jz      1f
        lcall   $0xc000, $3
        movw    %cs, %ax        # In case messed by BIOS
        movw    %ax, %ds
        movw    %ax, %ss        # Need this? How to ret if clobbered?

1:      # for acpi_sleep=s3_mode
        testb   $2, bootsym(l_video_flags)
        jz      1f
        movw    bootsym(video_mode), %ax
        call    mode_setw

1:      # Show some progress if VGA is resumed
        movw    $0xb800, %ax
        movw    %ax, %fs
        movw    $0x0e00 + 'L', %fs:(0x10)

        lidt    bootsym(idt_48)
        lgdt    bootsym(l_gdt_48)

        mov     $X86_CR0_PE, %eax
        mov     %eax, %cr0

        /* Setup next address for long jump. */
        mov     %ds, %eax
        shl     $4, %eax
        add     $bootsym(wakeup_64), %eax
        movl    %eax, bootsym(.Lwakeup_64_jmp) + 1

        ljmpl   $BOOT_CS32_BL, $bootsym(wakeup_32)

# Setting of user mode (AX=mode ID) => CF=success
mode_setw:
        movw    %ax, %bx
        cmpb    $VIDEO_FIRST_VESA>>8, %ah
        jnc     check_vesaw

setbadw: clc
        ret

check_vesaw:
        subb    $VIDEO_FIRST_VESA>>8, %bh
        orb     $0x40, %bh                      # Use linear frame buffer
        movw    $0x4f02, %ax                    # VESA BIOS mode set call
        int     $0x10
        cmpw    $0x004f, %ax                    # AL=4f if implemented
        jnz     setbadw                         # AH=0 if OK

        stc
        ret

bogus_real_magic:
        movw    $0xb800, %ax
        movw    %ax, %fs
1:
        movw    $0x0e00 + 'B', %fs:(0x12)
        jmp     1b

        .align 4
real_magic:     .long 0x12345678
video_mode:     .word 0
GLOBAL_COPY(video_flags)
        .byte 0

        .code32

        # Now in protect mode, with paging disabled
        # Add offset for any reference to xen specific symbols

wakeup_32:
        /* Set up segment registers and initial stack for protected mode */
        mov     $BOOT_DS_BL, %eax
        mov     %eax, %ds
        mov     bootsym(l_trampoline_gdt)+BOOT_DS_BL+1, %ecx
        shr     $8, %ecx
        add     $bootsym(wakeup_stack), %ecx
        mov     $BOOT_DS, %eax
        mov     %eax, %ss
        mov     %ecx, %esp

        # check saved magic again
        mov     $abs_saved_magic, %eax
        add     bootsym(l_trampoline_xen_phys_start), %eax
        mov     %ss:(%eax), %eax
        cmp     $0x9abcdef0, %eax
        jne     bogus_saved_magic
        
        /* fpu init? */

        /* Initialise CR4. */
        mov     $X86_CR4_PAE, %ecx
        mov     %ecx, %cr4

        /* Load pagetable base register */
        mov     $abs_idle_pg_table, %eax
        add     bootsym(l_trampoline_xen_phys_start), %eax
        mov     %eax,%cr3

        /* Reapply IA32_MISC_ENABLE modifications from early_init_intel(). */
        mov     bootsym(l_trampoline_misc_enable_off), %esi
        mov     bootsym(l_trampoline_misc_enable_off + 4), %edi
        mov     %esi, %eax
        or      %edi, %eax
        jz      1f
        mov     $MSR_IA32_MISC_ENABLE, %ecx
        rdmsr
        not     %esi
        not     %edi
        and     %esi, %eax
        and     %edi, %edx
        wrmsr
1:
        /* Set up PAT before enabling paging. */
        mov     $XEN_MSR_PAT & 0xffffffff, %eax
        mov     $XEN_MSR_PAT >> 32, %edx
        mov     $MSR_IA32_CR_PAT, %ecx
        wrmsr

        /* Set up EFER (Extended Feature Enable Register). */
        movl    $MSR_EFER,%ecx
        rdmsr
        or      bootsym(l_trampoline_efer), %eax
        wrmsr

        wbinvd

        /* Enable paging and flush prefetch queue */
        mov     $0x80050033,%eax /* hi-to-lo: PG,AM,WP,NE,ET,MP,PE */
        mov     %eax,%cr0
        jmp     1f
1:

        /* Now in compatibility mode. Long-jump to 64-bit mode */
        mov     $BOOT_DS, %ebx
        mov     %ebx, %ds
        mov     %ebx, %es
.Lwakeup_64_jmp:
        ljmpl   $BOOT_CS64, $0

FUNC_LOCAL(bogus_saved_magic, 0)
        movw    $0x0e00 + 'S', 0xb8014
        jmp     bogus_saved_magic
END(bogus_saved_magic)

        .code64
wakeup_64:
        /* Jump to high mappings and the higher-level wakeup code. */
        movabs  $(abs_s3_resume + XEN_VIRT_START), %rbx
        jmp     *%rbx
