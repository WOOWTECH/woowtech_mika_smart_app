package com.wangzan101.mika.woowbot

import org.junit.runners.model.MultipleFailureException

/** One OS service binding per test class; Activity/WebView fixtures remain per method. */
internal class ReaderLikeClassBinding(private val owner: String) {
    private var fixture: ReaderLikeServiceFixture? = null
    private var cleanupFailed = false
    val service: ReaderLikeServiceFixture
        get() = checkNotNull(fixture) { "$owner reader class fixture has not been created" }

    fun setUp() {
        cleanupFailed = false
        check(fixture == null) { "$owner reader class fixture is already bound" }
        // Save before setUp: JUnit's @AfterClass must restore even a partially failed setup.
        val created = ReaderLikeServiceFixture()
        fixture = created
        created.setUp()
    }

    fun beforeMethod() {
        check(!cleanupFailed) { "$owner previous method did not clean up; refusing another host" }
        service.assertVisible("$owner-before-method")
    }

    fun afterMethod(vararg cleanup: Pair<String, () -> Unit>) {
        val failures = mutableListOf<Throwable>()
        fun attempt(step: String, action: () -> Unit) {
            try { action() } catch (failure: Throwable) {
                failures += AssertionError("$owner method cleanup failed: $step").apply {
                    initCause(failure)
                }
            }
        }
        // Neither a visibility failure nor a close failure may prevent the other checks.
        cleanup.forEach { (step, action) -> attempt(step, action) }
        attempt("service visibility after method") {
            service.assertVisible("$owner-after-method")
        }
        if (failures.isNotEmpty()) cleanupFailed = true
        MultipleFailureException.assertEmpty(failures)
    }

    fun tearDown() {
        try {
            // Restores both saved settings and UiAutomation serviceInfo, aggregating failures.
            fixture?.tearDown()
        } finally {
            fixture = null
        }
    }
}
