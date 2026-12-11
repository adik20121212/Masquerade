/*
 * CPU-only fixture:
 *   cc -std=c11 -O2 -Wall -Wextra -Werror -pthread tools/macos/tests/partial-submit-ledger.c -o /tmp/partial-submit-ledger
 * No Metal headers/frameworks, macOS application, Wine, or game.
 */
#include "../partial-submit-ledger.h"

#include <assert.h>
#include <stdio.h>

static void out_of_order_prior_and_prefix(void)
{
    unsigned trials = 0;
    for (unsigned a = 0; a < 4; ++a)
        for (unsigned b = 0; b < 4; ++b)
            for (unsigned c = 0; c < 4; ++c)
                for (unsigned d = 0; d < 4; ++d) {
                    if ((1u << a | 1u << b | 1u << c | 1u << d) != 15) continue;
                    struct wm_partial_ledger ledger;
                    struct wm_partial_ticket pre = {0}, scale = {0}, follower = {0};
                    unsigned seen = 0, order[4] = {a, b, c, d};
                    assert(wm_pl_init(&ledger, 10, 8));
                    assert(wm_pl_acquire(&ledger, &pre) && wm_pl_acquire(&ledger, &scale));
                    assert(wm_pl_admit(&pre) && wm_pl_admit(&scale));
                    assert(wm_pl_take_pin(&ledger) == WM_PL_KEEP);
                    assert(wm_pl_abort(&ledger) == 11);
                    assert(!wm_pl_acquire(&ledger, &follower));
                    assert(!wm_pl_prove_prior(&ledger, 11));
                    for (unsigned i = 0; i < 4; ++i) {
                        seen |= 1u << order[i];
                        switch (order[i]) {
                        case 0: assert(wm_pl_terminal(&pre)); assert(!wm_pl_terminal(&pre)); break;
                        case 1: assert(wm_pl_terminal(&scale)); break;
                        case 2:
                            assert(wm_pl_prove_prior(&ledger, seen & 8u ? 10 : 9));
                            break;
                        case 3:
                            if (seen & 4u) assert(wm_pl_prove_prior(&ledger, 10));
                            break;
                        }
                        if (i < 3) assert(wm_pl_take_pin(&ledger) == WM_PL_KEEP);
                    }
                    assert(wm_pl_take_pin(&ledger) == WM_PL_RELEASE_PREFIX);
                    assert(wm_pl_take_pin(&ledger) == WM_PL_KEEP);
                    assert(!wm_pl_acquire(&ledger, &follower));
                    wm_pl_destroy(&ledger);
                    ++trials;
                }
    assert(trials == 24);
}

static void admission_and_no_commit(void)
{
    struct wm_partial_ledger ledger;
    struct wm_partial_ticket reserved = {0}, stranger = {0};
    assert(wm_pl_init(&ledger, 10, 8));
    assert(wm_pl_take_pin(&ledger) == WM_PL_KEEP);
    assert(!wm_pl_admit(&stranger) && !wm_pl_terminal(&stranger));
    assert(wm_pl_acquire(&ledger, &reserved) && !wm_pl_acquire(&ledger, &reserved));
    assert(wm_pl_abort(&ledger) == 0);
    assert(wm_pl_take_pin(&ledger) == WM_PL_KEEP);
    assert(!wm_pl_admit(&reserved));
    assert(wm_pl_cancel(&reserved) && !wm_pl_cancel(&reserved));
    assert(!wm_pl_terminal(&reserved));
    assert(wm_pl_take_pin(&ledger) == WM_PL_RELEASE_UNCOMMITTED);
    assert(wm_pl_take_pin(&ledger) == WM_PL_KEEP);
    wm_pl_destroy(&ledger);
}

static void terminal_before_abort_with_late_prior(void)
{
    struct wm_partial_ledger ledger;
    struct wm_partial_ticket t = {0};
    assert(wm_pl_init(&ledger, 10, 8));
    assert(wm_pl_acquire(&ledger, &t) && wm_pl_admit(&t));
    assert(!wm_pl_cancel(&t) && !wm_pl_admit(&t));
    assert(wm_pl_terminal(&t));
    assert(wm_pl_take_pin(&ledger) == WM_PL_KEEP);
    assert(wm_pl_abort(&ledger) == 11 && wm_pl_abort(&ledger) == 11);
    assert(!wm_pl_prove_prior(&ledger, 7));
    assert(wm_pl_prove_prior(&ledger, 9));
    assert(wm_pl_take_pin(&ledger) == WM_PL_KEEP);
    assert(wm_pl_prove_prior(&ledger, 10));
    assert(wm_pl_take_pin(&ledger) == WM_PL_RELEASE_PREFIX);
    wm_pl_destroy(&ledger);
}

static void quarantine_missing_callback(void)
{
    struct wm_partial_ledger ledger;
    struct wm_partial_ticket pre = {0}, mfx = {0};
    assert(wm_pl_init(&ledger, 10, 8));
    assert(wm_pl_acquire(&ledger, &pre) && wm_pl_admit(&pre));
    assert(wm_pl_acquire(&ledger, &mfx) && wm_pl_admit(&mfx));
    assert(wm_pl_abort(&ledger) == 11);
    assert(wm_pl_terminal(&mfx));
    assert(wm_pl_prove_prior(&ledger, 10));
    assert(wm_pl_take_pin(&ledger) == WM_PL_KEEP);
    assert(wm_pl_quarantine(&ledger));
    // A delayed callback can dispose its own ticket, but cannot unquarantine.
    assert(wm_pl_terminal(&pre));
    assert(wm_pl_take_pin(&ledger) == WM_PL_KEEP);
    wm_pl_destroy(&ledger); // Only the fake ledger, not the quarantine pin.
}

static void *callback_thread(void *arg)
{
    assert(wm_pl_terminal(arg));
    return NULL;
}

static void racing_callbacks_and_abort(void)
{
    for (unsigned run = 0; run < 128; ++run) {
        struct wm_partial_ledger ledger;
        struct wm_partial_ticket t[2] = {{0}, {0}};
        pthread_t thread[2];
        assert(wm_pl_init(&ledger, 10, 9));
        for (unsigned i = 0; i < 2; ++i) {
            assert(wm_pl_acquire(&ledger, &t[i]) && wm_pl_admit(&t[i]));
            assert(!pthread_create(&thread[i], NULL, callback_thread, &t[i]));
        }
        assert(wm_pl_abort(&ledger) == 11);
        enum wm_partial_release first = wm_pl_take_pin(&ledger);
        assert(first == WM_PL_KEEP); // Cannot jump the prior frontier, even if callbacks won.
        assert(wm_pl_prove_prior(&ledger, 10));
        first = wm_pl_take_pin(&ledger);
        for (unsigned i = 0; i < 2; ++i) assert(!pthread_join(thread[i], NULL));
        enum wm_partial_release second = wm_pl_take_pin(&ledger);
        assert((first == WM_PL_RELEASE_PREFIX) != (second == WM_PL_RELEASE_PREFIX));
        wm_pl_destroy(&ledger);
    }
}

int main(void)
{
    struct wm_partial_ledger invalid;
    assert(!wm_pl_init(&invalid, UINT64_MAX, UINT64_MAX));
    assert(!wm_pl_init(&invalid, 9, 10));
    admission_and_no_commit();
    terminal_before_abort_with_late_prior();
    quarantine_missing_callback();
    out_of_order_prior_and_prefix();
    racing_callbacks_and_abort();
    puts("partial submit ledger: PASS (5 scenarios, 24 completion permutations, 128 threaded trials)");
}
