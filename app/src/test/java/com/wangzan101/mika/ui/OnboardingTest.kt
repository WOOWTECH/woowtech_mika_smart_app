package com.wangzan101.mika.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.assertNull
import org.junit.Test

class OnboardingTest {
    private fun inputs(hasMain: Boolean = false, modelDone: Boolean = false, phoneNeeded: Boolean = true, phoneSeen: Boolean = false) =
        Onboarding.Inputs(hasMain, modelDone, phoneNeeded, phoneSeen)

    @Test fun freshInstallStartsWithWelcomeThenModelThenPhone() {
        val i = inputs()
        assertEquals(OnboardingStep.Welcome, Onboarding.start(i))
        assertEquals(OnboardingStep.Model, Onboarding.next(OnboardingStep.Welcome, i))
        assertEquals(OnboardingStep.Phone, Onboarding.next(OnboardingStep.Model, i))
        assertNull(Onboarding.next(OnboardingStep.Phone, i))
    }

    @Test fun configuredModelSkipsFirstTwoSteps() {
        assertEquals(OnboardingStep.Phone, Onboarding.start(inputs(hasMain = true)))
        assertNull(Onboarding.start(inputs(hasMain = true, phoneSeen = true)))
        assertNull(Onboarding.start(inputs(hasMain = true, phoneNeeded = false)))
    }

    @Test fun modelSetupDoneOnceIsNotRepeatedEvenIfModelsWereRemoved() {
        assertEquals(OnboardingStep.Phone, Onboarding.start(inputs(modelDone = true)))
        assertNull(Onboarding.start(inputs(modelDone = true, phoneSeen = true)))
    }

    @Test fun phoneStepSkippedWhenReadyOrSeen() {
        assertNull(Onboarding.next(OnboardingStep.Model, inputs(phoneNeeded = false)))
        assertNull(Onboarding.next(OnboardingStep.Model, inputs(phoneSeen = true)))
    }

    /** WOOWTECH fork(和 iOS 对齐 Q18):存了 woowtechbot 服务就不走欢迎和配置模型;手机操作那一步照旧。 */
    @Test fun savedBotServiceSkipsWelcomeAndModel() {
        val saved = inputs().copy(botServicesSaved = true)
        assertEquals(OnboardingStep.Phone, Onboarding.start(saved))
        assertNull(Onboarding.start(saved.copy(phoneGuideSeen = true)))
        assertEquals(OnboardingStep.Welcome, Onboarding.start(inputs().copy(botServicesSaved = false)))
    }

    /** WOOWTECH fork (model onboarding 12/27): 選過「稍後設定」就不再跳出歡迎頁;手機那一步照舊。 */
    @Test fun deferredSetupSkipsWelcome() {
        val deferred = inputs().copy(setupDeferred = true)
        assertEquals(OnboardingStep.Phone, Onboarding.start(deferred))
        assertNull(Onboarding.start(deferred.copy(phoneGuideSeen = true)))
    }

    /** WOOWTECH fork (model onboarding 12/27): 在歡迎或設定模型時存了 woowtechbot 服務:接著手機那一步,不需要就進對話。 */
    @Test fun botServiceDuringOnboardingMovesOn() {
        assertEquals(OnboardingStep.Phone, Onboarding.afterBotService(inputs()))
        assertNull(Onboarding.afterBotService(inputs(phoneSeen = true)))
        assertNull(Onboarding.afterBotService(inputs(phoneNeeded = false)))
    }

    /** WOOWTECH fork (model onboarding 12/27): 設定模型後沒有手機那一步時,按鈕寫「開始對話」。 */
    @Test fun modelStepLabel() {
        assertTrue(Onboarding.modelStepStartsChat(inputs(phoneNeeded = false)))
        assertTrue(Onboarding.modelStepStartsChat(inputs(phoneSeen = true)))
        assertFalse(Onboarding.modelStepStartsChat(inputs()))
    }

    @Test fun dotsFollowSteps() {
        assertEquals(listOf(0, 1, 2), OnboardingStep.entries.map(Onboarding::dot))
    }
}
