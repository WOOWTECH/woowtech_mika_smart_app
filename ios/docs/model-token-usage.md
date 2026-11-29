# Model token usage: parsing, metering, the ledger and the chat

Matches the Android token usage (`playstore/woowtech-compliant-20261111` @
`465a17c9`, and woow.33 for the woowtechbot UI). Phase 1 parses and meters;
phase 2 (owner 11/29) keeps a ledger for Settings › 模型 › Token 用量 and saves
each turn's elapsed time and tokens with the conversation.

## Reading usage

`HTTPChatModelClient` reads the OpenAI Chat Completions `usage` object from a
complete reply, from a JSON reply to a stream request, and from SSE events,
where the last usable report wins. Each field is decoded on its own: a missing,
negative or malformed field is unknown (nil), never zero, and no usage value
can fail a reply. Like Android's `OpenAiCompatModel.parseUsage`:

- input is `prompt_tokens`, else cache hit plus miss (without overflow);
- a reply counts as reported only with an input count, so `total_tokens`
  alone is unreported; a missing output counts as 0;
- cached input is the larger of `prompt_tokens_details.cached_tokens` and
  `prompt_cache_hit_tokens`. Unlike Android, cached above input and reasoning
  above output are unknown instead of being capped. Input includes cache hits
  and output includes reasoning.

Providers are not estimated: no report means no number.

## Asking for usage while streaming

Stream requests ask with `stream_options: {"include_usage": true}`; complete
requests never do, and their bodies are unchanged. Some compatible endpoints
stream but refuse that option. A 400, 415 or 422 whose short body names
`stream_options` (as Android checks) becomes
`HTTPStreamFallbackError.usageOptionUnsupported`, and the client stops asking
that endpoint and model for the rest of the process. The client never resends.
`ChatSession` resends a plain request once, only before any text arrived;
`UserProfileChatFlow` falls back to one complete request, as it does for an
endpoint that refuses streaming. MCP runs use complete only.

## Metering

The transport records each request exactly once, so wrappers and runners never
count it again:

- `ModelUsageScope.tally` (task-local) receives fully validated replies only.
  Failed, cut, timed-out and cancelled requests never count toward a run; the
  record happens before the stream ends, so a consumer that sees the end sees it.
- An optional `ModelUsageSink` receives every request, failures included with
  nil usage, with endpoint, model, `ModelUsageScope.purpose` and whether the
  request reached URLSession. It never gets text, keys, headers or bodies.
- `ModelUsageScope.metered` is false for the connection test, which Android
  does not meter either.

Task-local values follow child tasks and `Task {}`, not `Task.detached`: a
model call moved into a detached task would silently miss the run's tally.

Run `python3 scripts/check_model_token_usage.py` (also run by
`scripts/test_model_token_usage.py`); its URLProtocol fixture intercepts every
request. The ChatSession resend is covered by the `usageOptionFallback` group
of `scripts/check_chat_streaming_app.py`. Neither is a live provider test.

## The ledger

`ModelUsageLedger` (AssistantModels; Android `core/usage/UsageLedger.kt`) is
the transport's `ModelUsageSink`, so every client that meters through
`ModelUsageMeter` lands there without further wiring. It adds each request to
its cell of UTC hour × provider × model × purpose: input (cache hits
included), output (reasoning included), cache hits, requests and requests
without a usable report. A request never handed to URLSession is not counted.
Nothing else is kept: no text, key, address or header; a request without a
`ModelUsageSource` is kept under its host.

`ChatSession` keeps it in Application Support/TokenUsage/<scope>/usage-v1.json
(the archive's scope: "personal" or a UI test namespace), in Android's JSON
layout, outside backups and readable from the first unlock. A record only adds
in memory; the file is written 2 s later and when the app goes to the
background. It keeps 400 days (owner 11/29) and at most 100 000 cells, the
oldest hours first; a file it cannot read starts an empty ledger. There is no
"clear usage" control, as on Android.

`ModelUsageQuery` turns a snapshot into one range's report in local time
(Android `UsageQuery`): 24 hours by the hour, 7, 30 or 90 days or custom days by
the day, by the week past 45 days; DST days split at local midnight. Providers
keep a fixed order (connected ones as connected, deleted ones after by first
record), which picks the first three charts' colours. `TokenAmount` writes the
numbers as Android's `UsageCopy.tokens` (1.23 萬, 1.5 億; 12.3K, 1.5M).

## A turn's line and the chat's total

`ChatSession.send` binds a fresh `ModelUsageTally` to the request Task, so
every validated reply of the turn counts, side calls included (vision, MCP,
web tasks; owner 11/29). `endTurn` seals it: memory extraction, skill learning
and the automatic title after the answer never change a saved turn. The elapsed
time (from sending to the end, waits included) and the tally become the
assistant entry's `ArchivedTurnMetrics`, saved with the turn. The archive needs
v7 for them (an older build refuses such an archive and leaves it as it is);
rows without metrics keep their encoding, and a branch copies them.

In the woowtechbot UI an ended turn shows 「✓ 12 秒 · 1.23 萬 Token」 above its
answer (no check for 沒有完成 or 已停止; the time alone when nothing was
reported), and the header shows 「正在處理」 while a reply runs, otherwise
「本對話共 …」, or 「本對話至少 …」 when a turn has no metrics or a reply reported
nothing. Turns saved before phase 2 have no line.

Covered by `ModelUsageLedgerTests`, `ModelUsageQueryTests`, `TokenAmountTests`,
`ArchivedTurnMetricsTests` and the `TokenUsageUITests` simulator tests
(`-UITestUsageFixture` seeds a synthetic ledger; the `[fixture:usage]` prompt
reports synthetic usage).
