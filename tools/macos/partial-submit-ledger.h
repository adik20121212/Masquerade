#ifndef WM_PARTIAL_SUBMIT_LEDGER_H
#define WM_PARTIAL_SUBMIT_LEDGER_H

#include <pthread.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/*
 * Failure-only retirement core. No queue, event, GPU resource, or ABI side
 * effects. A future caller owns an independent strong reference to the ledger
 * and each ticket through its callback, and owns a separate pin until
 * wm_pl_take_pin hands it back. A pin is not permission to destroy this
 * storage; destroy only after no thread can touch the ledger or its tickets.
 *
 * Use one fresh, zeroed ticket per admitted command buffer: acquire before
 * arranging its terminal callback; publish ticket storage to that callback
 * before admitting and committing. The callback runs wm_pl_terminal only
 * after completed/error status proves that buffer no longer executes. A
 * reserved ticket may be cancelled before admission, never after admission.
 * Failed admission means the caller must not issue the command. The caller
 * serializes admission plus actual commit against abort under its submit
 * coordinator lock; this leaf mutex never guards driver calls or waits.
 *
 * The submit coordinator owns the serial namespace and chooses predecessor
 * as the actual latest preceding serial. It must stop future work when
 * sealing a failed admitted submission; this core rejects later acquisitions
 * but cannot block unrelated entry points or retire Rust-side effects.
 */
struct wm_partial_ledger {
    pthread_mutex_t mutex;
    uint64_t predecessor, prior_proved;
    size_t outstanding;
    bool sealed, any_admitted, quarantined, pin_taken;
};

enum wm_partial_ticket_state {
    WM_PL_RESERVED, WM_PL_ADMITTED, WM_PL_ENDED
};

struct wm_partial_ticket {
    // Written once by the submitter, then immutable after ticket publication.
    struct wm_partial_ledger *owner;
    enum wm_partial_ticket_state state;
};

enum wm_partial_release {
    WM_PL_KEEP, WM_PL_RELEASE_UNCOMMITTED, WM_PL_RELEASE_PREFIX
};

static inline bool wm_pl_init(struct wm_partial_ledger *p, uint64_t predecessor, uint64_t proved)
{
    if (predecessor == UINT64_MAX || proved > predecessor) return false;
    *p = (struct wm_partial_ledger){.predecessor = predecessor, .prior_proved = proved};
    return pthread_mutex_init(&p->mutex, NULL) == 0;
}

static inline void wm_pl_destroy(struct wm_partial_ledger *p)
{
    (void)pthread_mutex_destroy(&p->mutex);
}

static inline bool wm_pl_acquire(struct wm_partial_ledger *p, struct wm_partial_ticket *t)
{
    // The caller exclusively owns a fresh ticket until publishing it.
    pthread_mutex_lock(&p->mutex);
    bool ok = !t->owner && !p->sealed && !p->quarantined && p->outstanding < SIZE_MAX;
    if (ok) {
        t->owner = p;
        t->state = WM_PL_RESERVED;
        ++p->outstanding;
    }
    pthread_mutex_unlock(&p->mutex);
    return ok;
}

static inline bool wm_pl_admit(struct wm_partial_ticket *t)
{
    struct wm_partial_ledger *p = t->owner;
    if (!p) return false;
    pthread_mutex_lock(&p->mutex);
    bool ok = t->state == WM_PL_RESERVED && !p->sealed && !p->quarantined;
    if (ok) {
        t->state = WM_PL_ADMITTED;
        p->any_admitted = true;
    }
    pthread_mutex_unlock(&p->mutex);
    return ok;
}

static inline bool wm_pl_end_ticket(struct wm_partial_ticket *t, bool was_admitted)
{
    struct wm_partial_ledger *p = t->owner;
    if (!p) return false;
    pthread_mutex_lock(&p->mutex);
    bool ok = t->state == (was_admitted ? WM_PL_ADMITTED : WM_PL_RESERVED);
    if (ok) {
        t->state = WM_PL_ENDED;
        --p->outstanding;
    }
    pthread_mutex_unlock(&p->mutex);
    return ok;
}

static inline bool wm_pl_cancel(struct wm_partial_ticket *t) { return wm_pl_end_ticket(t, false); }
static inline bool wm_pl_terminal(struct wm_partial_ticket *t) { return wm_pl_end_ticket(t, true); }

// This is an error receipt, not permission to publish command-stream effects.
static inline uint64_t wm_pl_abort(struct wm_partial_ledger *p)
{
    pthread_mutex_lock(&p->mutex);
    p->sealed = true;
    uint64_t serial = p->any_admitted ? p->predecessor + 1 : 0;
    pthread_mutex_unlock(&p->mutex);
    return serial;
}

// Caller must supply the actual contiguous completion frontier, not an
// individual callback serial. A healthy shared event may establish that
// frontier; a value for the failed serial itself is not a proof here.
static inline bool wm_pl_prove_prior(struct wm_partial_ledger *p, uint64_t proved)
{
    pthread_mutex_lock(&p->mutex);
    bool ok = proved >= p->prior_proved && proved <= p->predecessor;
    if (ok) p->prior_proved = proved;
    pthread_mutex_unlock(&p->mutex);
    return ok;
}

static inline bool wm_pl_quarantine(struct wm_partial_ledger *p)
{
    pthread_mutex_lock(&p->mutex);
    bool ok = !p->pin_taken;
    if (ok) p->quarantined = true;
    pthread_mutex_unlock(&p->mutex);
    return ok;
}

static inline enum wm_partial_release wm_pl_take_pin(struct wm_partial_ledger *p)
{
    pthread_mutex_lock(&p->mutex);
    enum wm_partial_release result = WM_PL_KEEP;
    if (p->sealed && !p->quarantined && !p->pin_taken && p->outstanding == 0
        && (!p->any_admitted || p->prior_proved == p->predecessor)) {
        p->pin_taken = true;
        result = p->any_admitted ? WM_PL_RELEASE_PREFIX : WM_PL_RELEASE_UNCOMMITTED;
    }
    pthread_mutex_unlock(&p->mutex);
    return result;
}
#endif
