package com.wangzan101.mika.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import com.wangzan101.mika.ui.components.MikaDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.wangzan101.mika.R
import com.wangzan101.mika.settings.McpServerConfig
import com.wangzan101.mika.settings.McpServerStore
import com.wangzan101.mika.ui.components.GroupCard
import com.wangzan101.mika.ui.components.GroupLabel
import com.wangzan101.mika.ui.components.ListRow
import com.wangzan101.mika.ui.components.MikaSwitch
import com.wangzan101.mika.ui.components.PageScaffold
import com.wangzan101.mika.ui.components.SegmentedControl
import com.wangzan101.mika.ui.components.RowChevron
import com.wangzan101.mika.ui.components.MikaButton
import com.wangzan101.mika.ui.components.ButtonSize
import com.wangzan101.mika.ui.theme.MikaIcons
import android.content.Intent
import android.net.Uri
import kotlinx.coroutines.launch

/** 设置 › MCP 服务器:连接外部 MCP server(outbound),和「连接电脑」的 inbound 设置分开。 */
@Composable
fun McpServersScreen(store: McpServerStore, onBack: () -> Unit) {
    val servers by store.servers.collectAsState()
    val health by store.health.collectAsState()
    var editing by remember { mutableStateOf<McpServerConfig?>(null) }
    var adding by remember { mutableStateOf(false) }
    var refreshing by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val listContext = LocalContext.current

    PageScaffold(stringResource(R.string.mcp_servers_title), onBack) {
        if (servers.isEmpty()) {
            GroupCard {
                ListRow(MikaIcons.Link, stringResource(R.string.mcp_servers_empty), stringResource(R.string.mcp_servers_empty_sub), first = true)
            }
        } else {
            GroupCard {
                servers.forEachIndexed { i, server ->
                    val state = health[server.id]
                    val address = if (server.transport == "stdio") server.command else server.url
                    ListRow(
                        MikaIcons.Link, server.name,
                        subtitle = (state?.let {
                            if (it.ok) stringResource(R.string.mcp_servers_status_ok, it.tools.size)
                            else stringResource(R.string.mcp_servers_status_fail, mcpValidationMessage(it.message, listContext::getString).orEmpty())
                        } ?: address),
                        detail = state?.let { address },
                        // The full command remains available in the editor, not every list row.
                        subtitleMaxLines = if (state == null && server.transport == "stdio") 2 else Int.MAX_VALUE,
                        detailMaxLines = if (server.transport == "stdio") 2 else Int.MAX_VALUE,
                        first = i == 0,
                        onClick = { editing = server },
                    ) {
                        MikaSwitch(server.enabled, { on -> store.setEnabled(server.id, on) })
                    }
                }
            }
        }
        Row(Modifier.padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            MikaButton(stringResource(R.string.mcp_servers_add), { adding = true }, size = ButtonSize.Small)
            MikaButton(
                stringResource(if (refreshing) R.string.mcp_servers_testing else R.string.mcp_servers_refresh_all),
                {
                    refreshing = true
                    scope.launch {
                        store.testAll()
                        refreshing = false
                    }
                },
                size = ButtonSize.Small,
                enabled = !refreshing && servers.isNotEmpty(),
            )
        }
        GroupLabel(stringResource(R.string.mcp_servers_help))
        Text(
            stringResource(R.string.mcp_servers_help_text),
            Modifier.padding(horizontal = 16.dp),
        )
    }

    if (adding || editing != null) {
        McpServerDialog(
            store = store,
            initial = editing,
            onDismiss = { adding = false; editing = null },
            onChanged = { adding = false; editing = null },
        )
    }
}

@Composable
private fun McpServerDialog(
    store: McpServerStore,
    initial: McpServerConfig?,
    onDismiss: () -> Unit,
    onChanged: () -> Unit,
) {
    var name by remember { mutableStateOf(initial?.name.orEmpty()) }
    var url by remember { mutableStateOf(initial?.url.orEmpty()) }
    var token by remember { mutableStateOf("") }
    var allowLocal by remember { mutableStateOf(initial?.allowLocalHttp == true) }
    var trustAnnotations by remember { mutableStateOf(initial?.trust == "trust-annotations") }
    var oauth by remember { mutableStateOf(initial?.auth == "oauth") }
    var transport by remember { mutableStateOf(initial?.transport ?: "streamable-http") }
    var command by remember { mutableStateOf(initial?.command.orEmpty()) }
    var allowlist by remember { mutableStateOf(initial?.allowedTools?.joinToString(", ").orEmpty()) }
    val feedback = remember { McpEditorFeedback() }
    var testing by remember { mutableStateOf(false) }
    var signingIn by remember { mutableStateOf(false) }
    var savedId by remember { mutableStateOf(initial?.id) }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val signInLabel = stringResource(R.string.mcp_servers_sign_in)
    val signInOk = stringResource(R.string.mcp_servers_sign_in_ok)
    val transportIds = listOf("streamable-http", "http-sse", "stdio")
    val transportLabels = listOf(
        stringResource(R.string.mcp_servers_transport_http),
        stringResource(R.string.mcp_servers_transport_sse),
        stringResource(R.string.mcp_servers_transport_stdio),
    )

    fun config() = McpServerConfig(
        id = savedId ?: initial?.id ?: java.util.UUID.randomUUID().toString(),
        name = name.trim(),
        url = if (transport == "stdio") "" else url.trim(),
        allowLocalHttp = allowLocal,
        trust = if (trustAnnotations) "trust-annotations" else "restricted",
        auth = if (oauth && transport != "stdio") "oauth" else "token",
        transport = transport,
        command = if (transport == "stdio") command.trim() else "",
        allowedTools = allowlist.split(',').map { it.trim() }.filter { it.isNotEmpty() }.takeIf { it.isNotEmpty() },
    )

    fun persist(): McpServerConfig? {
        val cfg = config()
        val result = if (savedId == null) {
            store.add(cfg, token.ifBlank { null }).onSuccess { savedId = it.id }
        } else {
            store.update(cfg).also {
                if (it.isSuccess && token.isNotBlank()) store.setToken(cfg.id, token)
                if (it.isSuccess && !oauth && initial?.auth == "oauth") store.clearOAuth(cfg.id)
            }
        }
        result.exceptionOrNull()?.let {
            feedback.publish(feedback.revision, mcpValidationMessage(it.message, context::getString))
            return null
        }
        feedback.publish(feedback.revision, null)
        return cfg
    }

    // upstream 838736b2a: 凭据读不到时 store 抛 IOException、不改任何东西;这里只说「没能储存」,不展示异常原文
    fun save(): McpServerConfig? = try {
        persist()
    } catch (_: java.io.IOException) {
        feedback.publish(feedback.revision, context.getString(R.string.device_access_save_failed))
        null
    }

    MikaDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(if (initial == null) R.string.mcp_servers_add else R.string.mcp_servers_edit)) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                McpEditorField(name, { feedback.edited(); name = it }, stringResource(R.string.mcp_servers_name))
                SegmentedControl(
                    options = transportLabels,
                    selected = transportIds.indexOf(transport).coerceAtLeast(0),
                    onSelect = { feedback.edited(); transport = transportIds[it] },
                    modifier = Modifier.padding(top = 8.dp),
                    wrapLabels = true,
                )
                if (transport == "stdio") {
                    McpEditorField(command, { feedback.edited(); command = it }, stringResource(R.string.mcp_servers_command))
                    Text(stringResource(R.string.mcp_servers_stdio_help), Modifier.padding(top = 4.dp))
                } else {
                    McpEditorField(url, { feedback.edited(); url = it }, stringResource(R.string.mcp_servers_url))
                    if (!oauth) {
                        McpEditorField(token, { feedback.edited(); token = it }, stringResource(R.string.mcp_servers_token), secret = true)
                    }
                }
                McpEditorField(allowlist, { feedback.edited(); allowlist = it }, stringResource(R.string.mcp_servers_allowlist))
                if (transport != "stdio") ToggleRow(stringResource(R.string.mcp_servers_use_oauth), oauth) { feedback.edited(); oauth = it }
                if (oauth && transport != "stdio") {
                    TextButton({
                        val saved = save() ?: return@TextButton
                        val revision = feedback.revision
                        signingIn = true
                        scope.launch {
                            val result = store.authorize(saved) { link ->
                                context.startActivity(
                                    Intent(Intent.ACTION_VIEW, Uri.parse(link))
                                        .addCategory(Intent.CATEGORY_BROWSABLE)
                                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                                )
                            }
                            signingIn = false
                            result.fold(
                                onSuccess = { feedback.publish(revision, signInOk) },
                                onFailure = {
                                    feedback.publish(revision, context.getString(
                                        R.string.mcp_servers_sign_in_failed,
                                        mcpValidationMessage(it.message, context::getString) ?: it.javaClass.simpleName,
                                    ))
                                },
                            )
                        }
                    }) { Text(signInLabel) }
                }
                if (transport != "stdio") ToggleRow(stringResource(R.string.mcp_servers_allow_local_http), allowLocal) { feedback.edited(); allowLocal = it }
                ToggleRow(stringResource(R.string.mcp_servers_trust_annotations), trustAnnotations) { feedback.edited(); trustAnnotations = it }
                feedback.message?.let { Text(it, Modifier.padding(top = 6.dp)) }
                if (testing) Text(stringResource(R.string.mcp_servers_testing), Modifier.padding(top = 6.dp))
                if (signingIn) Text(stringResource(R.string.mcp_servers_signing_in), Modifier.padding(top = 6.dp))
                if (initial != null) TextButton({
                    try {
                        store.remove(initial.id)
                        onChanged()
                    } catch (_: java.io.IOException) {
                        feedback.publish(feedback.revision, context.getString(R.string.device_access_save_failed))
                    }
                }) { Text(stringResource(R.string.mcp_servers_delete)) }
            }
        },
        confirmButton = {
            TextButton({
                if (save() != null) onChanged()
            }) { Text(stringResource(R.string.mcp_servers_save)) }
        },
        dismissButton = {
            TextButton({
                val saved = save() ?: return@TextButton
                val revision = feedback.revision
                testing = true
                scope.launch {
                    val result = store.test(saved)
                    testing = false
                    result.fold(
                        onSuccess = { feedback.publish(revision, "OK: ${it.serverName ?: ""} · ${it.tools.size}") },
                        onFailure = { feedback.publish(revision, mcpValidationMessage(it.message, context::getString) ?: it.javaClass.simpleName) },
                    )
                }
            }) { Text(stringResource(R.string.mcp_servers_save_test)) }
        },
    )
}

@Composable
private fun ToggleRow(title: String, checked: Boolean, onChecked: (Boolean) -> Unit) {
    androidx.compose.foundation.layout.Row(Modifier.fillMaxWidth().padding(top = 6.dp)) {
        Checkbox(checked, onCheckedChange = onChecked)
        Text(title, Modifier.padding(start = 4.dp))
    }
}

/** Keep long localized labels outside the outline so focus cannot move them over adjacent controls. */
@Composable
private fun McpEditorField(value: String, onChange: (String) -> Unit, label: String, secret: Boolean = false) {
    Column(Modifier.fillMaxWidth().padding(top = 8.dp)) {
        Text(label, Modifier.padding(bottom = 4.dp))
        OutlinedTextField(
            value, onChange,
            modifier = Modifier.fillMaxWidth().semantics { contentDescription = label },
            singleLine = true,
            visualTransformation = if (secret) PasswordVisualTransformation() else VisualTransformation.None,
        )
    }
}
