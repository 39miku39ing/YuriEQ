#ifndef CLOCKFREE_ATOMICS_H
#define CLOCKFREE_ATOMICS_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct CAtomicUInt64 CAtomicUInt64;

CAtomicUInt64 * _Nonnull catomic_u64_create(uint64_t initial_value);
void catomic_u64_destroy(CAtomicUInt64 * _Nonnull atom);

uint64_t catomic_u64_load_relaxed(const CAtomicUInt64 * _Nonnull atom);
uint64_t catomic_u64_load_acquire(const CAtomicUInt64 * _Nonnull atom);

void catomic_u64_store_relaxed(CAtomicUInt64 * _Nonnull atom, uint64_t value);
void catomic_u64_store_release(CAtomicUInt64 * _Nonnull atom, uint64_t value);

uint64_t catomic_u64_fetch_add_acq_rel(CAtomicUInt64 * _Nonnull atom, uint64_t delta);
bool catomic_u64_is_lock_free(const CAtomicUInt64 * _Nonnull atom);

#ifdef __cplusplus
}
#endif

#endif /* CLOCKFREE_ATOMICS_H */
