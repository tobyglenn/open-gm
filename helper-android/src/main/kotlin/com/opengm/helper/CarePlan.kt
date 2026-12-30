package com.opengm.helper

/** When the helper looks after itself. Apart from Android, so it can be tested on a computer. */
object CarePlan {
    enum class Job { ENROL, TOUCH, KEEP }

    /** Android forgets a paired device after 7 days without a connection. */
    const val KEEP_AFTER_MS = 3 * 86_400_000L
    private val waits = longArrayOf(60_000, 180_000, 600_000, 1_800_000)

    /**
     * [shell]: the part started over debugging answers. It is needed once, to let the helper in, and gone after a restart.
     * [touch]: something can touch the screen, whichever way.
     * With the weight on only touch control matters, because turning it off can need it. The rest waits.
     */
    fun job(shell: Boolean, touch: Boolean, enrolled: Boolean, sinceConnectionMs: Long, weightOn: Boolean? = null): Job? = when {
        !enrolled -> if (shell && weightOn != true) Job.ENROL else null
        !touch -> Job.TOUCH
        sinceConnectionMs !in 0..KEEP_AFTER_MS && weightOn != true -> Job.KEEP
        else -> null
    }

    /** Null means stop trying until someone else has started touch control: each try can put a question on the machine's screen. */
    fun wait(failures: Int): Long? = if (failures == 0) 20_000 else waits.getOrNull(failures - 1)
}
