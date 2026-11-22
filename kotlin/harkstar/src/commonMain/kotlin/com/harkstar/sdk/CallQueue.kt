package com.harkstar.sdk

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch

/**
 * The app's calls, run against the engine in the order they were made — including those made before
 * the engine exists, which wait here for it.
 *
 * Each call runs until it first waits — by when the engine has made all of that call's changes (see
 * [Engine]) — and then the next one starts. So the calls change the state strictly in order, while a
 * call waiting on the network holds up none of the rest. [run] must be called on a serial dispatcher.
 */
internal class CallQueue(capacity: Int, private val log: Log) {
    private val calls = Channel<suspend (Engine) -> Unit>(capacity)

    /** Queues [call]; false when too many are waiting, and it was dropped. */
    fun submit(call: suspend (Engine) -> Unit): Boolean = calls.trySend(call).isSuccess

    /** Runs the calls against [engine], as they come, until cancelled. */
    suspend fun run(engine: Engine): Unit = coroutineScope {
        for (call in calls) {
            launch(start = CoroutineStart.UNDISPATCHED) {
                try {
                    call(engine)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Throwable) {
                    log.warn("internal error: $e")
                }
            }
        }
    }

    fun close() {
        calls.cancel()
    }
}
