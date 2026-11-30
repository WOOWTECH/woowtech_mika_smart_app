package com.wangzan101.mika.ui

import com.wangzan101.mika.R
import androidx.compose.ui.res.stringResource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import com.wangzan101.mika.ui.theme.MikaIcons
import com.wangzan101.mika.ui.theme.MikaTheme
import com.wangzan101.mika.ui.theme.MikaType

/** 结果卡片下的小字:记住了什么、学会或停用了哪项技能,各带按钮。 */
internal fun LazyListScope.learningNotes(index: Int, ex: Exchange, vm: ChatViewModel) {
    val runId = ex.runId ?: return
    if (ex.memoryNotes.isEmpty() && ex.skillNotes.isEmpty()) return
    item("m$index") {
        // WOOWTECH fork (spec §2.10): in woowtechbot's look each note is a routine-style card (a 14 dp icon, the note, its
        // actions in 12/500 under it); the list spaces them.
        val site = botUiEnabled(LocalContext.current)
        Column(
            Modifier.fillMaxWidth().then(if (site) Modifier else Modifier.padding(start = 4.dp, end = 4.dp, bottom = 8.dp)).testTag("learning-notes"),
            verticalArrangement = Arrangement.spacedBy(if (site) 6.dp else 0.dp),
        ) {
            ex.memoryNotes.forEach { n ->
                NoteLine(vm.noteText(n), site, MikaIcons.Heart) {
                    if (n.pendingId != null) {
                        Link(stringResource(R.string.ok_yes), site, accent = true) { vm.approveNote(runId, n) }
                        Link(stringResource(R.string.no_thanks), site) { vm.rejectNote(runId, n) }
                    } else if (n.undoToken != null) Link(stringResource(R.string.undo), site, accent = true) { vm.undoNote(runId, n) }
                }
            }
            ex.skillNotes.forEach { n ->
                NoteLine(n.text, site, MikaIcons.Spark) {
                    if (n.draftId != null) Link(stringResource(R.string.take_a_look), site, accent = true) { vm.viewSkill(n) }
                    if (n.suspended != null) {
                        Link(stringResource(R.string.restore), site, accent = true) { vm.restoreSkill(runId, n) }
                        Link(stringResource(R.string.confirm_delete), site) { vm.deleteSkill(runId, n) }
                    }
                }
            }
        }
    }
}

@Composable
private fun NoteLine(text: String, site: Boolean, icon: ImageVector, buttons: @Composable () -> Unit) {
    if (site) {
        BotUiInfoCard(icon, MikaTheme.colors.accent, text, titleStyle = BotUiType.Body13) { buttons() }
        return
    }
    Row(Modifier.fillMaxWidth().padding(vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(text, Modifier.weight(1f), style = MikaType.Hint, color = MikaTheme.colors.ink3)
        buttons()
    }
}

/** A note's action: woowtechbot's 12/500 card action (the accent for the leading one) in its look, the plain link otherwise. */
@Composable
private fun Link(text: String, site: Boolean, accent: Boolean = false, onClick: () -> Unit) {
    if (site) BotUiInfoAction(text, onClick, accent = accent) else Link(text, onClick)
}
