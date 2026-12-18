#ifndef SPECTRAEQ_ATOMICS_H
#define SPECTRAEQ_ATOMICS_H
#include <stdatomic.h>
#include <stdint.h>
// Acquire/release counters for the lock-free ring. Swift's own Atomic needs macOS 15.
typedef struct { _Atomic(int64_t) value; } seq_counter;
static inline void seq_counter_store(seq_counter *c, int64_t v) { atomic_store_explicit(&c->value, v, memory_order_release); }
static inline int64_t seq_counter_load(seq_counter *c) { return atomic_load_explicit(&c->value, memory_order_acquire); }
#endif
