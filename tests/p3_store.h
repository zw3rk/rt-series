/* Copyright 2026 Moritz Angermann <moritz@zw3rk.com>, zw3rk pte. ltd.
 * SPDX-License-Identifier: Apache-2.0 */
#ifndef P3_STORE_H
#define P3_STORE_H

#include <stdint.h>
#include <string.h>

/* Force one unaligned word store on ISAs that support it. A cast to a
 * uint32_t pointer would require alignment, and memcpy can split the store. */
static inline void store_word(unsigned char *edge, uint32_t value)
{
#if defined(__aarch64__)
    __asm__ volatile("str %w1, [%0]" :: "r"(edge), "r"(value) : "memory");
#elif defined(__arm__) && defined(__ARM_FEATURE_UNALIGNED)
    __asm__ volatile("str %1, [%0]" :: "r"(edge), "r"(value) : "memory");
#elif defined(__i386__) || defined(__x86_64__)
    __asm__ volatile("movl %1, (%0)" :: "r"(edge), "r"(value) : "memory");
#elif defined(__powerpc__)
    __asm__ volatile("stw %1, 0(%0)" :: "b"(edge), "r"(value) : "memory");
#elif defined(__riscv)
    __asm__ volatile("sw %1, 0(%0)" :: "r"(edge), "r"(value) : "memory");
#elif defined(__loongarch__)
    __asm__ volatile("st.w %1, %0, 0" :: "r"(edge), "r"(value) : "memory");
#elif defined(__s390x__)
    __asm__ volatile("st %1, 0(%0)" :: "a"(edge), "d"(value) : "memory");
#else
    /* Strict-alignment guests (e.g. SPARC, MIPS) have no such instruction.
     * Exercise their native unaligned copy sequence and check both halves. */
#define P3_SPLIT_STORE 1
    memcpy(edge, &value, sizeof(value));
#endif
}

#endif /* P3_STORE_H */
