// WOOWTECH fork: About as woowtechbot shows it (owner 2026-11-29, chat-settings-alignment-spec §3.5, the option closer to the
// site). Not part of upstream Mika; see docs-woowtech/FORK.md.
package com.wangzan101.mika.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import com.wangzan101.mika.R
import com.wangzan101.mika.about.MikaLinks
import com.wangzan101.mika.about.UpdateState
import com.wangzan101.mika.ui.components.FooterNote
import com.wangzan101.mika.ui.components.GroupCard
import com.wangzan101.mika.ui.components.GroupLabel
import com.wangzan101.mika.ui.components.ListRow
import com.wangzan101.mika.ui.components.RowChevron
import com.wangzan101.mika.ui.components.RowValue
import com.wangzan101.mika.ui.components.LocalSettingsLook
import com.wangzan101.mika.ui.components.fade
import com.wangzan101.mika.ui.theme.LocalMikaColors
import com.wangzan101.mika.ui.theme.WoowDarkColors
import com.wangzan101.mika.ui.theme.WoowLightColors
import com.wangzan101.mika.ui.theme.MikaIcons
import com.wangzan101.mika.ui.theme.MikaTheme
import com.wangzan101.mika.ui.theme.MikaType

/**
 * The settings home's 說明 section, where woowtechbot keeps 說明中心 ↗ and 關於 {app}: this app's update check, changelog,
 * feedback and guide rows, then 關於渥屋助理, which opens [BotUiAboutDialog]; the data note follows as the section's note.
 */
@Composable
internal fun BotUiHelpSection(
    update: UpdateState,
    versionName: String,
    build: String,
    beta: Boolean,
    issueUrl: String,
    onCheck: () -> Unit,
    onOpenUrl: (String) -> Unit,
    onOpenLicense: () -> Unit,
    diagnostics: () -> String,
) {
    var sheet by rememberSaveable { mutableStateOf<AboutSheet?>(null) }
    var about by rememberSaveable { mutableStateOf(false) }
    val check = rememberUpdateCheck(update, onCheck) { sheet = it }
    GroupLabel(stringResource(R.string.bot_ui_help))
    GroupCard {
        ListRow(MikaIcons.Refresh, AboutCopy.CHECK, if (update.hasUpdate) AboutCopy.CHECK_SUB_NEW else AboutCopy.CHECK_SUB, first = true, onClick = check) {
            TrailingValue(AboutCopy.checkValue(update))
            RowChevron()
        }
        ListRow(MikaIcons.Lines, AboutCopy.CHANGELOG, AboutCopy.CHANGELOG_SUB, onClick = { sheet = AboutSheet.Changelog }) { RowChevron() }
        ListRow(MikaIcons.Bug, AboutCopy.FEEDBACK, AboutCopy.FEEDBACK_SUB, onClick = { sheet = AboutSheet.Feedback }) { RowChevron() }
        ListRow(MikaIcons.Book, AboutCopy.GUIDE, AboutCopy.GUIDE_SUB, onClick = { onOpenUrl(MikaLinks.README) }) {
            Icon(MikaIcons.External, null, Modifier.size(12.dp), tint = MikaTheme.colors.ink3)
        }
        Box(Modifier.testTag("settings_about_row")) {
            ListRow(MikaIcons.Info, AboutCopy.TITLE, onClick = { about = true }) {
                RowValue(versionName)
                RowChevron()
            }
        }
    }
    FooterNote(AboutCopy.DATA_NOTE)
    AboutSheets(sheet, { sheet = it }, update, versionName, beta, issueUrl, onOpenUrl, diagnostics)
    if (about) BotUiAboutDialog(versionName, build, beta, onOpenUrl, onOpenLicense = { about = false; onOpenLicense() }) { about = false }
}

/**
 * woowtechbot's About dialog: centred, at most 360 wide, 22 / 16 corners, a 50 % hairline on the panel colour, 24 inside; the
 * 56 dp app icon, the name (17/600, 12 below), "版本 x" (13, secondary, 4 below), the line on what it is built on (13, 1.625
 * lines, secondary, 12 below), then the links 16 apart in the accent text (GitHub · 文件 · 版本發布 · 授權) and a full-width
 * 關閉 (18 / 12 corners on the raised colour, 13/500).
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun BotUiAboutDialog(
    versionName: String,
    build: String,
    beta: Boolean,
    onOpenUrl: (String) -> Unit,
    onOpenLicense: () -> Unit,
    onDismiss: () -> Unit,
) {
    // The site's own palette even over the settings sheet (whose settings palette would make the panel colour the sheet's).
    val palette = if (MikaTheme.colors.isDark) WoowDarkColors else WoowLightColors
    Dialog(onDismissRequest = onDismiss) {
        CompositionLocalProvider(LocalMikaColors provides palette, LocalSettingsLook provides false) { AboutDialogContent(versionName, build, beta, onOpenUrl, onOpenLicense, onDismiss) }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun AboutDialogContent(
    versionName: String,
    build: String,
    beta: Boolean,
    onOpenUrl: (String) -> Unit,
    onOpenLicense: () -> Unit,
    onDismiss: () -> Unit,
) {
    val c = MikaTheme.colors
    val shape = RoundedCornerShape(if (c.isDark) 22.dp else 16.dp)
    val body = TextStyle(fontSize = 13.sp, lineHeight = 21.sp, fontFamily = MikaType.font)
    Column(
        Modifier.widthIn(max = 360.dp).fillMaxWidth().clip(shape).background(c.panel).border(1.dp, c.hair.fade(.5f), shape)
            .padding(24.dp).testTag("bot_ui_about"),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Image(painterResource(R.drawable.mika_launcher_art), null, Modifier.size(56.dp).clip(RoundedCornerShape(14.dp)))
        Text(
            stringResource(R.string.app_name), Modifier.padding(top = 12.dp),
            style = TextStyle(fontSize = 17.sp, lineHeight = 24.sp, fontWeight = FontWeight.SemiBold, fontFamily = MikaType.font), color = c.ink,
        )
        Text(
            AboutCopy.version(versionName) + (if (beta) " ${AboutCopy.BETA}" else "") + " · " + AboutCopy.buildLabel(build),
            Modifier.padding(top = 4.dp), style = body.copy(lineHeight = 18.sp), color = c.ink2, textAlign = TextAlign.Center,
        )
        Text(AboutCopy.TAGLINE, Modifier.padding(top = 12.dp), style = body, color = c.ink2, textAlign = TextAlign.Center)
        Text(AboutCopy.AUTHOR, Modifier.padding(top = 4.dp), style = body, color = c.ink2, textAlign = TextAlign.Center)
        FlowRow(
            Modifier.padding(top = 16.dp).fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(16.dp, Alignment.CenterHorizontally),
        ) {
            AboutLink("GitHub") { onOpenUrl(MikaLinks.REPO) }
            AboutLink(stringResource(R.string.bot_ui_about_docs)) { onOpenUrl(MikaLinks.README) }
            AboutLink(stringResource(R.string.bot_ui_about_releases)) { onOpenUrl(MikaLinks.RELEASES) }
            AboutLink(stringResource(R.string.bot_ui_about_license), onOpenLicense)
        }
        Box(
            Modifier.padding(top = 20.dp).fillMaxWidth().clip(RoundedCornerShape(if (c.isDark) 18.dp else 12.dp)).background(c.fill)
                .clickable(role = Role.Button, onClick = onDismiss).padding(vertical = 8.dp).testTag("bot_ui_about_close"),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                stringResource(R.string.bot_ui_close), color = c.ink,
                style = TextStyle(fontSize = 13.sp, lineHeight = 20.sp, fontWeight = FontWeight.Medium, fontFamily = MikaType.font),
            )
        }
    }
}

@Composable
private fun AboutLink(text: String, onClick: () -> Unit) {
    Text(
        text, Modifier.clip(RoundedCornerShape(6.dp)).clickable(role = Role.Button, onClick = onClick).padding(horizontal = 2.dp, vertical = 2.dp),
        style = TextStyle(fontSize = 13.sp, lineHeight = 20.sp, fontFamily = MikaType.font), color = MikaTheme.colors.accent,
    )
}
