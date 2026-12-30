import com.opengm.helper.CarePlan
import com.opengm.helper.CarePlan.Job

/** When the helper brings touch control back by itself. */
fun careChecks(check: (Boolean, String) -> Unit) {
    val day = 86_400_000L
    check(CarePlan.job(shell = false, touch = false, enrolled = false, sinceConnectionMs = 0) == null, "a helper no computer has set up leaves Android alone")
    check(CarePlan.job(shell = true, touch = true, enrolled = false, sinceConnectionMs = 0) == Job.ENROL, "enrols while the part a computer started is running")
    check(CarePlan.job(shell = false, touch = false, enrolled = true, sinceConnectionMs = 0) == Job.TOUCH, "after a restart, touch control comes back")
    check(CarePlan.job(shell = true, touch = true, enrolled = true, sinceConnectionMs = day) == null, "nothing to do while it works")
    check(CarePlan.job(shell = true, touch = true, enrolled = true, sinceConnectionMs = 4 * day) == Job.KEEP, "connects before Android forgets it")
    check(CarePlan.job(shell = true, touch = true, enrolled = true, sinceConnectionMs = -day) == Job.KEEP, "a clock set back does not hide an old connection")
    check(CarePlan.job(true, true, false, 0, weightOn = true) == null && CarePlan.job(true, true, true, 4 * day, weightOn = true) == null, "pairing waits while the weight is on")
    check(CarePlan.job(false, false, true, 0, weightOn = true) == Job.TOUCH, "touch control never waits for the weight")
    val waits = (0..5).map { CarePlan.wait(it) }
    check(waits.take(5).filterNotNull().zipWithNext().all { (a, b) -> a < b } && waits[5] == null, "waits longer each time, then stops asking")
}
