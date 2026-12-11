#ifndef WM_PARTIAL_SUBMIT_ACK_H
#define WM_PARTIAL_SUBMIT_ACK_H

#include "partial-submit-ledger.h"

/*
 * Dormant native adapter: take actual terminal statuses of admitted buffers,
 * attach an independent serial to execution evidence, and keep retirement
 * proof separate. No live bridge/ABI, Metal, callbacks, or resource release.
 *
 * One adapter per submission; its owner reserves the true predecessor + 1
 * before issuing work and retains the adapter and tickets through callbacks.
 * The owner must serialize admission plus commit against sealing, poison the
 * owning queue on a negative ack, and supply only proven prior frontiers.
 * Lock order is adapter -> embedded ledger (private); neither lock guards
 * driver operations or invokes the consumer of a ready pin.
 */
enum wm_pa_status {
    WM_PA_PENDING, WM_PA_OK, WM_PA_ERROR, WM_PA_INDETERMINATE
};

struct wm_pa_observation {
    uint64_t retired_through;
    uint64_t ack_serial; // Zero only when no execution acknowledgement exists.
    enum wm_pa_status ack;
};

struct wm_pa_retirement {
    struct wm_pa_observation observation;
    // One-shot transfer to the caller. Release the actual resources outside locks.
    enum wm_partial_release release;
};

struct wm_partial_ack {
    pthread_mutex_t mutex;
    struct wm_partial_ledger ledger;
    uint64_t serial, retired_through;
    size_t admitted, terminal;
    enum wm_pa_status first_failure;
    bool sealed, accepted, tail;
};

static inline bool wm_pa_init(struct wm_partial_ack *p, uint64_t predecessor, uint64_t proved)
{
    if (predecessor == UINT64_MAX || proved > predecessor) return false;
    *p = (struct wm_partial_ack){ .serial = predecessor + 1, .retired_through = proved };
    if (pthread_mutex_init(&p->mutex, NULL) != 0) return false;
    if (wm_pl_init(&p->ledger, predecessor, proved)) return true;
    (void)pthread_mutex_destroy(&p->mutex);
    return false;
}

static inline void wm_pa_destroy(struct wm_partial_ack *p)
{
    wm_pl_destroy(&p->ledger);
    (void)pthread_mutex_destroy(&p->mutex);
}

static inline bool wm_pa_reserve(struct wm_partial_ack *p, struct wm_partial_ticket *t)
{
    pthread_mutex_lock(&p->mutex);
    bool ok = !p->tail && p->first_failure == WM_PA_PENDING && wm_pl_acquire(&p->ledger, t);
    pthread_mutex_unlock(&p->mutex);
    return ok;
}

static inline bool wm_pa_admit(struct wm_partial_ack *p, struct wm_partial_ticket *t, bool tail)
{
    pthread_mutex_lock(&p->mutex);
    bool ok = t->owner == &p->ledger && p->admitted < SIZE_MAX && !p->tail
        && p->first_failure == WM_PA_PENDING && wm_pl_admit(t);
    if (ok) {
        ++p->admitted;
        p->tail = tail;
    }
    pthread_mutex_unlock(&p->mutex);
    return ok;
}

static inline bool wm_pa_cancel(struct wm_partial_ack *p, struct wm_partial_ticket *t)
{
    pthread_mutex_lock(&p->mutex);
    bool ok = t->owner == &p->ledger && wm_pl_cancel(t);
    pthread_mutex_unlock(&p->mutex);
    return ok;
}

static inline bool wm_pa_terminal(struct wm_partial_ack *p, struct wm_partial_ticket *t, enum wm_pa_status status)
{
    pthread_mutex_lock(&p->mutex);
    bool known = status == WM_PA_OK || status == WM_PA_ERROR || status == WM_PA_INDETERMINATE;
    bool ok = known && t->owner == &p->ledger && wm_pl_terminal(t);
    if (ok) {
        ++p->terminal;
        // A validated negative terminal is immediately actionable and sticky.
        if (status != WM_PA_OK && p->first_failure == WM_PA_PENDING) p->first_failure = status;
    }
    pthread_mutex_unlock(&p->mutex);
    return ok;
}

static inline bool wm_pa_seal(struct wm_partial_ack *p, bool accepted, uint64_t *serial)
{
    pthread_mutex_lock(&p->mutex);
    bool ok = !p->sealed && (!accepted || p->tail);
    if (ok) {
        // The leaf abort operation only seals admissions and computes the
        // retirement serial; acceptance/execution status lives in this adapter.
        *serial = wm_pl_abort(&p->ledger);
        p->accepted = accepted;
        p->sealed = true;
    }
    pthread_mutex_unlock(&p->mutex);
    return ok;
}

static inline bool wm_pa_prove_prior(struct wm_partial_ack *p, uint64_t proved)
{
    pthread_mutex_lock(&p->mutex);
    bool ok = wm_pl_prove_prior(&p->ledger, proved);
    if (ok && proved > p->retired_through) p->retired_through = proved;
    pthread_mutex_unlock(&p->mutex);
    return ok;
}

static inline bool wm_pa_quarantine(struct wm_partial_ack *p)
{
    pthread_mutex_lock(&p->mutex);
    bool ok = wm_pl_quarantine(&p->ledger);
    if (ok && p->terminal < p->admitted && p->first_failure == WM_PA_PENDING)
        p->first_failure = WM_PA_INDETERMINATE;
    pthread_mutex_unlock(&p->mutex);
    return ok;
}

// Caller holds the adapter mutex; this never mutates the ledger.
static inline struct wm_pa_observation wm_pa_observe_locked(const struct wm_partial_ack *p)
{
    enum wm_pa_status ack = p->first_failure;
    if (ack == WM_PA_PENDING && p->accepted && p->admitted > 0 && p->terminal == p->admitted)
        ack = WM_PA_OK;
    return (struct wm_pa_observation){
        .retired_through = p->retired_through,
        .ack_serial = ack == WM_PA_PENDING ? 0 : p->serial,
        .ack = ack,
    };
}

// Diagnostics and negative-ack observers must use this non-consuming API.
// The retirement watermark reflects prior proof and already-claimed work.
static inline struct wm_pa_observation wm_pa_peek(struct wm_partial_ack *p)
{
    pthread_mutex_lock(&p->mutex);
    struct wm_pa_observation out = wm_pa_observe_locked(p);
    pthread_mutex_unlock(&p->mutex);
    return out;
}

// Only the owner that can actually release the pin may call this operation.
// Multiple attempts are safe, but only one caller receives a transfer.
static inline struct wm_pa_retirement wm_pa_claim_retirement(struct wm_partial_ack *p)
{
    pthread_mutex_lock(&p->mutex);
    enum wm_partial_release release = wm_pl_take_pin(&p->ledger);
    if (release == WM_PL_RELEASE_PREFIX) p->retired_through = p->serial;
    struct wm_pa_retirement out = { wm_pa_observe_locked(p), release };
    pthread_mutex_unlock(&p->mutex);
    return out;
}

#endif
