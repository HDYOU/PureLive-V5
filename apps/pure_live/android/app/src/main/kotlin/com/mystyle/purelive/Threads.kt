package com.mystyle.purelive

import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.ThreadFactory
import java.util.concurrent.atomic.AtomicInteger

/**
 * The Java threads this app starts.
 *
 * `top -H` and Perfetto read a thread by the name ART gives its `pthread`,
 * and ART cuts that to 15 characters — a longer name shows up truncated, an
 * unnamed one shows up as `Thread-N` with nothing to tell it apart from the
 * plugins' threads next to it. So: every pool we create here carries a
 * `plr-` (PureLive runtime) name of at most 15 characters, and is a daemon so
 * a finished pool never holds the process.
 */
internal object Threads {
    /**
     * A pool of [size] threads named [name], or `name-1`, `name-2`, …
     * when there is more than one.
     */
    fun pool(name: String, size: Int = 1): ExecutorService {
        val next = AtomicInteger(1)
        val factory = ThreadFactory { runnable ->
            val named = if (size == 1) name else "$name-${next.getAndIncrement()}"
            Thread(runnable, named).apply { isDaemon = true }
        }
        return if (size == 1) Executors.newSingleThreadExecutor(factory) else Executors.newFixedThreadPool(size, factory)
    }
}
