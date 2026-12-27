package com.wangzan101.mika.ui

import android.content.Context

/** 首次上手的三步。 */
enum class OnboardingStep { Welcome, Model, Phone }

/**
 * 首次打开时走哪几步(纯函数,便于测试)。和手机引导一样按「看过没有」判断,不每次都弹:
 * - 欢迎和配置模型:还没有主模型、也没在上手流程里配过模型时才走。已经配过模型的(包括老用户)直接跳过。
 *   WOOWTECH fork(和 iOS 对齐 Q18,owner 2026-11-28):存了 woowtechbot 服务的(扫码配对或手动添加,连不连得上都算)也跳过,
 *   他们用的是服务上的机器人;服务全删了、又没有主模型,下次打开再走。
 * - 手机操作:系统够新、手机操作还没就绪、引导没看过时走。
 */
object Onboarding {
    data class Inputs(
        val hasMainModel: Boolean,
        val modelSetupDone: Boolean,
        /** 系统够新且手机操作还没就绪。 */
        val phoneNeeded: Boolean,
        val phoneGuideSeen: Boolean,
        /** WOOWTECH fork: 存了至少一个 woowtechbot 服务(打开 App 时看一次)。 */
        val botServicesSaved: Boolean = false,
        /** WOOWTECH fork (model onboarding 12/27): 在「連接 AI」選過「稍後設定」,之後打開不再跳出來(對話裡有小卡)。 */
        val setupDeferred: Boolean = false,
    )

    fun start(i: Inputs): OnboardingStep? = when {
        !i.hasMainModel && !i.modelSetupDone && !i.botServicesSaved && !i.setupDeferred -> OnboardingStep.Welcome
        i.phoneNeeded && !i.phoneGuideSeen -> OnboardingStep.Phone
        else -> null
    }

    /** [step] 做完后的下一步;没有了为 null(进对话)。 */
    fun next(step: OnboardingStep, i: Inputs): OnboardingStep? = when (step) {
        OnboardingStep.Welcome -> OnboardingStep.Model
        OnboardingStep.Model -> if (i.phoneNeeded && !i.phoneGuideSeen) OnboardingStep.Phone else null
        OnboardingStep.Phone -> null
    }

    /**
     * WOOWTECH fork (model onboarding 12/27): 在欢迎或配置模型那一步存了 woowtechbot 服务(「我已经有 woowtechbot 服务」):
     * 不再逼着配模型,和 [start] 的规则一样;接着走手机操作那一步(要的话),否则进对话。
     */
    fun afterBotService(i: Inputs): OnboardingStep? = if (i.phoneNeeded && !i.phoneGuideSeen) OnboardingStep.Phone else null

    /** WOOWTECH fork (model onboarding 12/27): 配置模型做完就进对话(没有手机操作那一步)时,底部按钮写「开始对话」而不是「下一步」。 */
    fun modelStepStartsChat(i: Inputs): Boolean = next(OnboardingStep.Model, i) == null

    /**
     * WOOWTECH fork (model onboarding 12/27, 审查修正): [page] 这一页现在算不算首次上手。[step] 是记下的上手进度,
     * [openedLater] 是「连接 AI」这一串页面从对话或设置打开的。首次上手时按系统返回离开,[step] 会一直留着 Welcome／Model
     * (只有 goOnboarding 改它),所以之后从对话的「连接 AI」或设置 › 模型的「更换 AI」打开时,不能只看 [step]。
     */
    fun inStep(step: OnboardingStep?, page: OnboardingStep, openedLater: Boolean): Boolean = !openedLater && step == page

    /** 底部分页点:三步里的第几步。 */
    fun dot(step: OnboardingStep): Int = step.ordinal
    const val DOTS = 3
}

/** 上手流程里「配置模型」做完没有;存在本机。 */
class OnboardingState(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun modelSetupDone(): Boolean = prefs.getBoolean(MODEL_DONE, false)

    fun markModelSetupDone() {
        // WOOWTECH fork (model onboarding 12/27): 配好了,「稍后设定」就不作数了
        prefs.edit().putBoolean(MODEL_DONE, true).putBoolean(SETUP_DEFERRED, false).apply()
    }

    /** WOOWTECH fork (model onboarding 12/27): 在「连接 AI」选了「稍后设定」。只存这一个旗标,不动模型和金钥的存法。 */
    fun setupDeferred(): Boolean = prefs.getBoolean(SETUP_DEFERRED, false)

    fun markSetupDeferred() {
        prefs.edit().putBoolean(SETUP_DEFERRED, true).apply()
    }

    private companion object {
        const val PREFS = "onboarding"
        const val MODEL_DONE = "model_setup_done"
        const val SETUP_DEFERRED = "setup_deferred"
    }
}
