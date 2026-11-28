/* SPDX-License-Identifier: GPL-2.0-only */

#include <xen/compiler.h>
#include <xen/stdint.h>
#include <xen/string.h>

#include <asm/boot-helpers.h>
#include <asm/trampoline.h>

#if defined(__i386__)
void asmlinkage copy_trampoline32(void)
#elif defined (__x86_64__)
void copy_trampoline64(void)
#else
#error Unknown architecture
#endif
{
    const unsigned long phys = (unsigned long)trampoline_phys;
    const unsigned long diff = phys - (unsigned long)trampoline_start;
    const unsigned long gdt_phys = (unsigned long)trampoline_gdt + diff;
    const size_t gdt_limit = gdt_48.limit;

    /* Copy bootstrap trampoline to low memory, below 1MB. */
    memcpy((void *)phys, trampoline_start, trampoline_end - trampoline_start);

    *(uint32_t *)((unsigned long)&gdt_48.base + diff) = gdt_phys;
    for ( size_t off = 8; off < gdt_limit; off += 8 )
    {
        uint32_t *const base = (uint32_t *) (gdt_phys + off + 1);
        if ( *base >= 0x100 )
            *base = (phys << 8) | 0xff;
    }
}
