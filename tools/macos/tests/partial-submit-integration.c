// CPU-only FFI adapter. A fake command site is not a Metal command buffer.
#include "../partial-submit-ack.h"

#include <stddef.h>
#include <stdlib.h>

enum { WM_PRE, WM_TEMPORAL, WM_SPATIAL, WM_TAIL, WM_SLOT_COUNT = 8 };
struct submit_args { uint64_t stream, words, ok, serial, bad; };
struct observation { uint64_t contiguous, ack, ack_serial, local_releases, sites; };
struct fixture {
    struct wm_partial_ack adapter;
    struct wm_partial_ticket tickets[WM_SLOT_COUNT];
    uint64_t local_releases, sites;
};
_Static_assert(sizeof(struct submit_args) == 40, "five-word layout");
_Static_assert(offsetof(struct submit_args, ok) == 16 && offsetof(struct submit_args, serial) == 24
    && offsetof(struct submit_args, bad) == 32, "C/Rust receipt layout");

struct fixture *wm_it_begin(uint64_t predecessor, uint64_t proved)
{
    struct fixture *f = calloc(1, sizeof(*f));
    if (!f || !wm_pa_init(&f->adapter, predecessor, proved)) {
        free(f);
        return NULL;
    }
    return f;
}

void wm_it_free(struct fixture *f)
{
    wm_pa_destroy(&f->adapter);
    free(f); // no asynchronous callbacks or real resources in this fixture
}

int wm_it_reserve(struct fixture *f, unsigned ticket)
{
    return ticket < WM_SLOT_COUNT && wm_pa_reserve(&f->adapter, &f->tickets[ticket]);
}

int wm_it_commit(struct fixture *f, unsigned ticket, unsigned site)
{
    if (ticket >= WM_SLOT_COUNT || site > WM_TAIL
        || !wm_pa_admit(&f->adapter, &f->tickets[ticket], site == WM_TAIL)) return 0;
    f->sites |= UINT64_C(1) << site;
    return 1;
}

int wm_it_cancel(struct fixture *f, unsigned ticket)
{
    return ticket < WM_SLOT_COUNT && wm_pa_cancel(&f->adapter, &f->tickets[ticket]);
}

int wm_it_terminal(struct fixture *f, unsigned ticket, unsigned status)
{
    return ticket < WM_SLOT_COUNT && status <= WM_PA_INDETERMINATE
        && wm_pa_terminal(&f->adapter, &f->tickets[ticket], (enum wm_pa_status)status);
}

int wm_it_prove_prior(struct fixture *f, uint64_t proved)
{
    return wm_pa_prove_prior(&f->adapter, proved);
}

int wm_it_quarantine(struct fixture *f)
{
    return wm_pa_quarantine(&f->adapter);
}

int wm_it_receipt(struct fixture *f, unsigned accepted, uint64_t bad, struct submit_args *out)
{
    uint64_t serial = 0;
    if (accepted > 1 || (accepted && bad != 0) || !wm_pa_seal(&f->adapter, accepted, &serial)) return 0;
    *out = (struct submit_args){ .ok = accepted, .serial = serial, .bad = bad };
    return 1;
}

void wm_it_poll(struct fixture *f, struct observation *out)
{
    struct wm_pa_retirement claim = wm_pa_claim_retirement(&f->adapter);
    struct wm_pa_observation r = claim.observation;
    if (claim.release != WM_PL_KEEP) ++f->local_releases;
    *out = (struct observation){ r.retired_through, r.ack, r.ack_serial, f->local_releases, f->sites };
}

void wm_it_peek(struct fixture *f, struct observation *out)
{
    struct wm_pa_observation r = wm_pa_peek(&f->adapter);
    *out = (struct observation){ r.retired_through, r.ack, r.ack_serial, f->local_releases, f->sites };
}
