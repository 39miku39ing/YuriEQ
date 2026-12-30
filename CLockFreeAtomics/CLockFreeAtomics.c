#include "CLockFreeAtomics.h"

#include <stdatomic.h>
#include <stdlib.h>

struct CAtomicUInt64 {
    _Alignas(64) _Atomic uint64_t value;
};

CAtomicUInt64 *catomic_u64_create(uint64_t initial_value) {
    void *mem = NULL;
    if (posix_memalign(&mem, 64, sizeof(struct CAtomicUInt64)) != 0 || mem == NULL) {
        abort();
    }
    CAtomicUInt64 *atom = (CAtomicUInt64 *)mem;
    atomic_init(&atom->value, initial_value);
    return atom;
}

void catomic_u64_destroy(CAtomicUInt64 *atom) {
    free(atom);
}

uint64_t catomic_u64_load_relaxed(const CAtomicUInt64 *atom) {
    return atomic_load_explicit(&((CAtomicUInt64 *)atom)->value, memory_order_relaxed);
}

uint64_t catomic_u64_load_acquire(const CAtomicUInt64 *atom) {
    return atomic_load_explicit(&((CAtomicUInt64 *)atom)->value, memory_order_acquire);
}

void catomic_u64_store_relaxed(CAtomicUInt64 *atom, uint64_t value) {
    atomic_store_explicit(&atom->value, value, memory_order_relaxed);
}

void catomic_u64_store_release(CAtomicUInt64 *atom, uint64_t value) {
    atomic_store_explicit(&atom->value, value, memory_order_release);
}

uint64_t catomic_u64_fetch_add_acq_rel(CAtomicUInt64 *atom, uint64_t delta) {
    return atomic_fetch_add_explicit(&atom->value, delta, memory_order_acq_rel);
}

bool catomic_u64_is_lock_free(const CAtomicUInt64 *atom) {
    return atomic_is_lock_free(&((CAtomicUInt64 *)atom)->value);
}
