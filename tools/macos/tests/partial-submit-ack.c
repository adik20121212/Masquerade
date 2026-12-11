/*
 * Standalone CPU race fixture for the dormant acknowledgment adapter:
 *   cc -std=c11 -O1 -g -Wall -Wextra -Werror -pedantic -pthread \
 *      -fsanitize=address,undefined tools/macos/tests/partial-submit-ack.c -o /tmp/wm-ack-cpu
 */
#include "../partial-submit-ack.h"

#include <assert.h>
#include <sched.h>
#include <stdio.h>

struct producer {
    struct wm_partial_ack *ack;
    struct wm_partial_ticket *ticket;
    enum wm_pa_status status;
    bool accepted;
};

static void *terminal_thread(void *opaque)
{
    struct producer *p = opaque;
    p->accepted = wm_pa_terminal(p->ack, p->ticket, p->status);
    return NULL;
}

struct claimant {
    struct wm_partial_ack *p;
    struct wm_pa_retirement seen;
};

struct observer {
    struct wm_partial_ack *p;
    struct wm_pa_observation seen;
};

static void *claim_thread(void *opaque)
{
    struct claimant *o = opaque;
    o->seen = wm_pa_claim_retirement(o->p);
    return NULL;
}

static void *diagnostic_thread(void *opaque)
{
    struct observer *o = opaque;
    for (unsigned i = 0; i < 64; ++i)
        o->seen = wm_pa_peek(o->p);
    return NULL;
}

static void race_negative_and_duplicate_producers(void)
{
    for (unsigned run = 0; run < 128; ++run) {
        struct wm_partial_ack slot, other;
        struct wm_partial_ticket c[3] = {{0}, {0}, {0}};
        uint64_t serial = 0;
        assert(wm_pa_init(&slot, 10, 8));
        assert(wm_pa_init(&other, 11, 10));
        for (unsigned i = 0; i < 3; ++i) {
            assert(wm_pa_reserve(&slot, &c[i]));
            assert(wm_pa_admit(&slot, &c[i], i == 2));
        }
        assert(wm_pa_seal(&slot, true, &serial) && serial == 11);
        assert(!wm_pa_terminal(&other, &c[0], WM_PA_ERROR)); // unrelated submission
        assert(!wm_pa_terminal(&slot, &c[0], WM_PA_PENDING)); // no terminal evidence
        struct producer reports[4] = {
            {&slot, &c[0], WM_PA_ERROR, false},
            {&slot, &c[1], WM_PA_INDETERMINATE, false},
            {&slot, &c[0], WM_PA_OK, false},
            {&slot, &c[1], WM_PA_OK, false},
        };
        pthread_t threads[4];
        for (unsigned i = 0; i < 2; ++i)
            assert(pthread_create(&threads[i], NULL, terminal_thread, &reports[i]) == 0);
        enum wm_pa_status first_observed = WM_PA_PENDING;
        for (unsigned i = 0; i < 64; ++i) {
            struct wm_pa_observation r = wm_pa_peek(&slot);
            assert(r.retired_through == 8);
            if (r.ack != WM_PA_PENDING) {
                assert(r.ack_serial == serial && (r.ack == WM_PA_ERROR || r.ack == WM_PA_INDETERMINATE));
                if (first_observed == WM_PA_PENDING) first_observed = r.ack;
                assert(r.ack == first_observed);
            }
            sched_yield();
        }
        for (unsigned i = 0; i < 2; ++i) {
            assert(pthread_join(threads[i], NULL) == 0 && reports[i].accepted);
            assert(pthread_create(&threads[i + 2], NULL, terminal_thread, &reports[i + 2]) == 0);
        }
        struct wm_pa_observation early = wm_pa_peek(&slot);
        assert(early.ack == WM_PA_ERROR || early.ack == WM_PA_INDETERMINATE);
        assert(early.ack_serial == serial && early.retired_through == 8);
        if (first_observed != WM_PA_PENDING) assert(first_observed == early.ack);
        for (unsigned i = 2; i < 4; ++i)
            assert(pthread_join(threads[i], NULL) == 0 && !reports[i].accepted);
        assert(wm_pa_prove_prior(&slot, 10));
        struct wm_pa_observation before_tail = wm_pa_peek(&slot);
        assert(before_tail.retired_through == 10);
        assert(before_tail.ack == early.ack && before_tail.ack_serial == serial);
        assert(wm_pa_terminal(&slot, &c[2], WM_PA_OK));
        struct claimant owners[2] = {{.p = &slot}, {.p = &slot}};
        struct observer readers[2] = {{.p = &slot}, {.p = &slot}};
        for (unsigned i = 0; i < 2; ++i) {
            assert(pthread_create(&threads[i], NULL, diagnostic_thread, &readers[i]) == 0);
            assert(pthread_create(&threads[i + 2], NULL, claim_thread, &owners[i]) == 0);
        }
        for (unsigned i = 0; i < 2; ++i) {
            assert(pthread_join(threads[i], NULL) == 0);
            assert(readers[i].seen.ack == early.ack && readers[i].seen.ack_serial == serial);
            assert(readers[i].seen.retired_through == 10 || readers[i].seen.retired_through == serial);
            assert(pthread_join(threads[i + 2], NULL) == 0);
            assert(owners[i].seen.observation.ack == early.ack && owners[i].seen.observation.ack_serial == serial);
            assert(owners[i].seen.observation.retired_through == serial);
        }
        assert((owners[0].seen.release == WM_PL_RELEASE_PREFIX)
            != (owners[1].seen.release == WM_PL_RELEASE_PREFIX));
        struct wm_pa_observation none = wm_pa_peek(&other);
        assert(none.ack == WM_PA_PENDING && none.ack_serial == 0);
        wm_pa_destroy(&other);
        wm_pa_destroy(&slot);
    }
}

static void duplicate_success_callbacks_cannot_count_as_the_missing_prefix(void)
{
    struct wm_partial_ack slot;
    struct wm_partial_ticket prefix = {0}, tail = {0};
    uint64_t serial = 0;
    assert(wm_pa_init(&slot, 90, 90));
    assert(wm_pa_reserve(&slot, &prefix) && wm_pa_admit(&slot, &prefix, false));
    assert(wm_pa_reserve(&slot, &tail) && wm_pa_admit(&slot, &tail, true));
    assert(wm_pa_seal(&slot, true, &serial) && serial == 91);
    assert(wm_pa_terminal(&slot, &tail, WM_PA_OK));
    assert(!wm_pa_terminal(&slot, &tail, WM_PA_OK));
    struct wm_pa_retirement waiting = wm_pa_claim_retirement(&slot);
    assert(waiting.observation.ack == WM_PA_PENDING && waiting.observation.ack_serial == 0);
    assert(waiting.observation.retired_through == 90 && waiting.release == WM_PL_KEEP);
    assert(wm_pa_terminal(&slot, &prefix, WM_PA_OK));
    struct wm_pa_retirement ok = wm_pa_claim_retirement(&slot);
    assert(ok.observation.ack == WM_PA_OK && ok.observation.ack_serial == 91);
    assert(ok.observation.retired_through == 91 && ok.release == WM_PL_RELEASE_PREFIX);
    assert(wm_pa_claim_retirement(&slot).release == WM_PL_KEEP);
    wm_pa_destroy(&slot);
}

static void ready_diagnostics_cannot_take_the_pin(void)
{
    for (unsigned scenario = 0; scenario < 3; ++scenario) {
        struct wm_partial_ack slot;
        struct wm_partial_ticket ticket = {0};
        uint64_t serial = 0;
        assert(wm_pa_init(&slot, 50, 50));
        if (scenario != 0) {
            assert(wm_pa_reserve(&slot, &ticket));
            assert(wm_pa_admit(&slot, &ticket, scenario == 1));
            assert(wm_pa_terminal(&slot, &ticket, scenario == 1 ? WM_PA_OK : WM_PA_ERROR));
        }
        assert(wm_pa_seal(&slot, scenario == 1, &serial));
        assert(serial == (scenario == 0 ? 0 : 51));
        enum wm_pa_status expected = scenario == 0 ? WM_PA_PENDING : (scenario == 1 ? WM_PA_OK : WM_PA_ERROR);
        for (unsigned i = 0; i < 64; ++i) {
            struct wm_pa_observation peek = wm_pa_peek(&slot);
            assert(peek.ack == expected && peek.ack_serial == serial);
            assert(peek.retired_through == 50); // observation does not publish retirement
        }
        struct wm_pa_retirement owner = wm_pa_claim_retirement(&slot);
        assert(owner.release == (scenario == 0 ? WM_PL_RELEASE_UNCOMMITTED : WM_PL_RELEASE_PREFIX));
        assert(owner.observation.retired_through == (scenario == 0 ? 50 : 51));
        assert(wm_pa_peek(&slot).retired_through == owner.observation.retired_through);
        assert(wm_pa_claim_retirement(&slot).release == WM_PL_KEEP);
        wm_pa_destroy(&slot);
    }
}

int main(void)
{
    ready_diagnostics_cannot_take_the_pin();
    duplicate_success_callbacks_cannot_count_as_the_missing_prefix();
    race_negative_and_duplicate_producers();
    puts("partial submit acknowledgment: PASS (128 concurrent trials; non-consuming diagnostics and one retirement owner)");
    return 0;
}
