package com.wangzan101.mika.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.wangzan101.mika.R
import com.wangzan101.mika.ui.components.ButtonKind
import com.wangzan101.mika.ui.components.ButtonSize
import com.wangzan101.mika.ui.components.GroupCard
import com.wangzan101.mika.ui.components.ListRow
import com.wangzan101.mika.ui.components.MikaButton
import com.wangzan101.mika.ui.components.PageBackground
import com.wangzan101.mika.ui.components.ProgressDots
import com.wangzan101.mika.ui.components.RowChevron
import com.wangzan101.mika.ui.components.TopBar
import com.wangzan101.mika.ui.theme.MikaIcons
import com.wangzan101.mika.ui.theme.MikaTheme

/**
 * WOOWTECH fork (model onboarding 12/27, settings-audit-20261227 §5.3 第 1 頁): 「連接 AI」。一頁一件事:推薦的三條路
 * (ChatGPT 帳號、OpenRouter 帳號、我有 API Key)放在一張卡裡,其他方式收在「其他連接方式」,
 * 有 woowtechbot 服務的人另有一列([onBotService],沒有這項功能的版本傳 null),最下面永遠有「稍後設定」。
 *
 * 首次上手([onboarding] 為真)時是第一步,底下有分頁點;從對話或設定打開([onBack] 不為 null)時頂上有返回。
 * 上游原本的歡迎頁(四項能力介紹＋「約 3 分鐘」)換成這一頁:設計 5.2 第 9 點說那段文案誤導。
 */
@Composable
fun WelcomeScreen(
    onboarding: Boolean,
    onChoose: (ConnectEntry) -> Unit,
    onBotService: (() -> Unit)?,
    onLater: () -> Unit,
    onBack: (() -> Unit)? = null,
) {
    val c = MikaTheme.colors
    var others by rememberSaveable { mutableStateOf(false) }
    PageBackground {
        Column(
            Modifier.fillMaxSize()
                // TopBar pads the status bar itself
                .then(if (onBack == null) Modifier.windowInsetsPadding(WindowInsets.statusBars) else Modifier)
                .windowInsetsPadding(WindowInsets.navigationBars),
        ) {
            if (onBack != null) TopBar("", MikaIcons.Back, onBack, stringResource(R.string.back))
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
                Column(
                    Modifier.fillMaxWidth().padding(top = if (onBack == null) 40.dp else 8.dp, start = 8.dp, end = 8.dp, bottom = 8.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Image(
                        painterResource(R.drawable.mika_launcher_art), null,
                        Modifier.size(56.dp).clip(LogoShape), contentScale = ContentScale.Crop,
                    )
                    Text(
                        ConnectCopy.TITLE, Modifier.padding(top = 16.dp).semantics { heading() },
                        fontSize = 17.sp, lineHeight = 24.sp, fontWeight = FontWeight.SemiBold, color = c.ink, textAlign = TextAlign.Center,
                    )
                    Text(
                        ConnectCopy.LEAD, Modifier.padding(top = 4.dp),
                        fontSize = 13.sp, lineHeight = 18.sp, color = c.ink2, textAlign = TextAlign.Center,
                    )
                }
                GroupCard(Modifier.padding(top = 20.dp)) {
                    EntryRow(MikaIcons.Spark, ConnectCopy.CHATGPT, ConnectCopy.CHATGPT_NOTE, "connect-chatgpt", first = true) {
                        onChoose(ConnectEntry.ChatGpt)
                    }
                    EntryRow(MikaIcons.Route, ConnectCopy.OPENROUTER, ConnectCopy.OPENROUTER_NOTE, "connect-openrouter") {
                        onChoose(ConnectEntry.OpenRouter)
                    }
                    EntryRow(MikaIcons.Key, ConnectCopy.API_KEY, ConnectCopy.API_KEY_NOTE, "connect-api-key") {
                        onChoose(ConnectEntry.ApiKey)
                    }
                }
                MikaButton(
                    if (others) ConnectCopy.HIDE_OTHER_WAYS else ConnectCopy.OTHER_WAYS, { others = !others },
                    Modifier.fillMaxWidth().testTag("connect-other-ways"), kind = ButtonKind.Text, size = ButtonSize.Medium,
                )
                if (others) {
                    GroupCard(Modifier.padding(top = 8.dp)) {
                        EntryRow(MikaIcons.Spark, ConnectCopy.XAI, null, "connect-xai", first = true) { onChoose(ConnectEntry.Xai) }
                        EntryRow(MikaIcons.Desktop, ConnectCopy.SELF_HOSTED, ConnectCopy.SELF_HOSTED_NOTE, "connect-self-hosted") {
                            onChoose(ConnectEntry.SelfHosted)
                        }
                        EntryRow(MikaIcons.Link, ConnectCopy.CUSTOM_URL, null, "connect-custom-url") { onChoose(ConnectEntry.CustomUrl) }
                    }
                }
                if (onBotService != null) {
                    GroupCard(Modifier.padding(top = 12.dp)) {
                        EntryRow(MikaIcons.Chats, ConnectCopy.HAVE_SERVICE, ConnectCopy.HAVE_SERVICE_NOTE, "connect-bot-service", first = true, onClick = onBotService)
                    }
                }
            }
            Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 12.dp)) {
                if (onboarding) ProgressDots(Onboarding.DOTS, Onboarding.dot(OnboardingStep.Welcome), Modifier.padding(top = 4.dp, bottom = 8.dp))
                MikaButton(
                    ConnectCopy.LATER, onLater, Modifier.fillMaxWidth().testTag("welcome-later"),
                    kind = ButtonKind.Text, size = ButtonSize.Medium,
                )
            }
        }
    }
}

/** 一個連接方式:列 44、32 圓圖示(設定樣式下)、右邊箭頭。 */
@Composable
private fun EntryRow(icon: ImageVector, title: String, note: String?, tag: String, first: Boolean = false, onClick: () -> Unit) {
    Box(Modifier.testTag(tag)) {
        ListRow(icon, title, note, first = first, onClick = onClick) { RowChevron() }
    }
}

private val LogoShape = RoundedCornerShape(16.dp)
