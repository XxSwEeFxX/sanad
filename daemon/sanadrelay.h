/* sanadrelay.h -- the ntfy relay that lives inside the root daemon.
 *
 * It replaced the separate mobile-owned helper after the helper's launchd job
 * would not load on the phone. The daemon has no run loop of its own (its main
 * thread is a C loop), so everything here runs on its own serial queue with its
 * own timers, and nothing is ever posted to the main queue.
 *
 * The gate is one file: control/enabled. Two verbs only. Results are plaintext.
 */
#ifndef SANADRELAY_H
#define SANADRELAY_H

/* Starts the relay once. Safe to call more than once. */
void sanad_relay_start(void);

/* Implemented in sanad.m: launch an app from the allow-list.
 * 1 launched, 0 refused or failed. */
int sanad_relay_open_app(const char *bundle);

/* Implemented in sanad.m: open YouTube on a search. The scheme and host are
 * fixed in the daemon; only the already-checked query crosses. 1 opened. */
int sanad_relay_open_youtube_search(const char *query);

#endif
