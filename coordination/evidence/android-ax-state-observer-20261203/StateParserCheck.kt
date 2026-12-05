object StateParserCheck {
    private data class LoggedServiceState(val uptimeUs: Long, val values: List<Boolean>)

    private fun parseServiceState(line: String, pid: Int, startMs: Long, failureMs: Long): LoggedServiceState? {
        val match = SERVICE_STATE_LINE.matchEntire(line) ?: return null
        if (match.groupValues[3].toIntOrNull() != pid) return null
        val uptimeUs = match.groupValues[1].toLong() * 1_000_000 + match.groupValues[2].toLong()
        // Reject PID reuse, other instrumentation lifetimes, renderer PIDs and post-probe updates.
        if (uptimeUs < startMs * 1000 || uptimeUs > failureMs * 1000) return null
        return LoggedServiceState(uptimeUs, (5..12).map { match.groupValues[it] == "true" })
    }

    // Exact Chromium 124 AccessibilityState.State.toString() contract. Unknown fields, partial
    // records, non-booleans and extra text cannot become observations. No raw values escape.
    private val SERVICE_STATE_FIELDS = listOf("isScreenReaderEnabled", "isTouchExplorationEnabled",
        "isPerformGesturesEnabled", "isAnyAccessibilityServiceEnabled", "isAccessibilityToolPresent",
        "isSpokenFeedbackServicePresent", "isTextShowPasswordEnabled", "isOnlyPasswordManagersEnabled")
    private val SERVICE_STATE_LINE = Regex("""\s*([0-9]{1,12})\.([0-9]{6})\s+([0-9]{1,10})\s+([0-9]{1,10})\s+I\s+cr_A11yState: New AccessibilityState: State\{""" +
        SERVICE_STATE_FIELDS.joinToString(", ") { "$it=(true|false)" } + "\\}")


    @JvmStatic fun main(args: Array<String>) {
        val payload = SERVICE_STATE_FIELDS.mapIndexed { i, key -> "$key=${i % 2 == 0}" }.joinToString(", ")
        // AOSP android-15.0.0_r1 liblog/logprint.cpp L1460,1469,1552-1554:
        // monotonic seconds width 6, usec width 6, empty uid, pid/tid width 5, tag minimum width 8.
        val good = java.lang.String.format(java.util.Locale.US,
            "%6d.%06d %s%5d %5d %c %-8s: %s", 95, 123456, "", 417, 418, 'I',
            "cr_A11yState", "New AccessibilityState: State{$payload}")
        fun parse(s: String) = parseServiceState(s, 417, 90_000, 100_000)
        val actual = checkNotNull(parse(good))
        check(actual.uptimeUs == 95_123_456L)
        check(actual.values == List(8) { it % 2 == 0 })
        val rejected = listOf(
            good.replace("417", "419"),
            good.replace("95.123456", "89.999999"),
            good.replace("95.123456", "100.000001"),
            good.replace("cr_A11yState", "otherTag"),
            good.replace("isScreenReaderEnabled=true", "isScreenReaderEnabled=unknown"),
            good.replace("isScreenReaderEnabled=true", "isScreenReaderEnabled=TRUE"),
            good.replace("isScreenReaderEnabled=true", "isScreenReaderEnabled=true, isScreenReaderEnabled=false"),
            good.replace("isScreenReaderEnabled=true, ", ""),
            good.replace("}", ", unexpected=true}"),
            good + " secret", good.dropLast(1),
            good.replace("95.123456", "95.123"),
            good.replace("417", "9999999999"),
            good.replace("95.123456", "999999999999.123456"),
            good.replace(" I ", " D "),
            "95.123456 417 418 I cr_A11yState: Enabled accessibility services: [private/component]",
            "95.123456 417 418 I cr_A11yState: Running accessibility services: [private/component]",
            good.replace("true", "https://private.invalid/?session=secret")
        )
        rejected.forEachIndexed { i, line -> check(parse(line) == null) { "rejection case $i" } }
        check(parse(good.replace("95.123456", "90.000000")) != null)
        check(parse(good.replace("95.123456", "100.000000")) != null)
        println("PASS: exact eight booleans; 18 rejection cases; lifetime boundary checks")
    }
}
