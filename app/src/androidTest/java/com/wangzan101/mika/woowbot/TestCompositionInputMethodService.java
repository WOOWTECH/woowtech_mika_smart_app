package com.wangzan101.mika.woowbot;

import android.Manifest;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.inputmethodservice.InputMethodService;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Base64;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.widget.TextView;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;

/**
 * Test APK only, registered normally but not automatically enabled/selected as an IME.
 * No Kotlin/app runtime is needed. The GH runner owns IME enable/select/restore;
 * this service never changes IME or AX settings.
 *
 * Shell protocol (ordered broadcast, no --async):
 * am broadcast -p io.woowtech.agent.pocomediaqa.test
 *   -a io.woowtech.testing.COMPOSITION_IME_CONTROL --es operation status
 * Add --ei generation N for compose/commit. Result code 0 means ok, 1 means rejected/error;
 * result data is Base64.NO_WRAP UTF-8 JSON. Absence of data is NOT a successful response.
 * DUMP is a permission required of the SENDER, not a permission requested by this APK.
 * It admits shell and other privileged DUMP holders, not exclusively shell/root.
 *
 * Commands run on the IME main thread, using its current OS-bound connection each time.
 * At most one compose and one terminal commit attempt are allowed per generation. Commit
 * also supports the external-IC arm (it need not be preceded by this service's compose).
 * Command acceptance does not prove that the renderer processed it; the fixture must still
 * assert DOM composition/value. No text, editor identifiers or exception messages are read.
 */
public final class TestCompositionInputMethodService extends InputMethodService {
    public static final String CONTROL = "io.woowtech.testing.COMPOSITION_IME_CONTROL";
    private static final String QA = "io.woowtech.agent.pocomediaqa";
    private static final String TEST_APK = QA + ".test";
    private static final int TRACE_LIMIT = 64;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final ArrayDeque<JSONObject> trace = new ArrayDeque<>();
    private boolean eligible;
    private boolean registered;
    private boolean destroyed;
    private boolean bound;
    private boolean started;
    private boolean viewStarted;
    private boolean ready;
    private boolean composeAttempted;
    private boolean commitAttempted;
    private int generation;
    private int bindCount;
    private int startCount;
    private int startViewCount;
    private int finishViewCount;
    private int finishCount;
    private int unbindCount;
    private int composeCount;
    private int commitCount;
    private int terminalFinishCount;
    private int traceDropped;
    private Runnable readiness;
    private final long createdAt = SystemClock.elapsedRealtime();

    @Override public void onCreate() {
        super.onCreate();
        eligible = Build.VERSION.SDK_INT >= 35 && TEST_APK.equals(getPackageName()) &&
                ("ranchu".equals(Build.HARDWARE) || "goldfish".equals(Build.HARDWARE));
        record("create");
        if (eligible) {
            registerReceiver(control, new IntentFilter(CONTROL), Manifest.permission.DUMP,
                    main, Context.RECEIVER_EXPORTED);
            registered = true;
        }
    }

    @Override public View onCreateInputView() {
        TextView panel = new TextView(this);
        panel.setText("Synthetic composition test IME");
        panel.setGravity(Gravity.CENTER);
        panel.setFocusable(false);
        panel.setClickable(false);
        panel.setMinHeight(Math.round(120 * getResources().getDisplayMetrics().density));
        panel.setLayoutParams(new ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT));
        record("create_input_view");
        return panel;
    }

    @Override public boolean onEvaluateFullscreenMode() { return false; }

    @Override public void onBindInput() {
        invalidate();
        bindCount++;
        bound = true;
        record("bind_enter");
        try { super.onBindInput(); } finally { record("bind_exit"); }
    }

    @Override public void onStartInput(EditorInfo info, boolean restarting) {
        invalidate();
        startCount++;
        started = true;
        viewStarted = false;
        record(restarting ? "start_restarting_enter" : "start_enter");
        try { super.onStartInput(info, restarting); } finally { record("start_exit"); }
    }

    @Override public void onStartInputView(EditorInfo info, boolean restarting) {
        cancelReadiness();
        startViewCount++;
        viewStarted = true;
        record(restarting ? "start_view_restarting_enter" : "start_view_enter");
        try { super.onStartInputView(info, restarting); } finally { record("start_view_exit"); }
        final int ticket = generation;
        readiness = () -> {
            readiness = null;
            // Posted AFTER this override returns; this is not a claim of renderer/IME drain.
            if (generation == ticket && canUseConnection()) {
                ready = true;
                record("ready_posted");
            }
        };
        if (!main.post(readiness)) { readiness = null; record("ready_post_rejected"); }
    }

    @Override public void onFinishInputView(boolean finishingInput) {
        invalidate();
        finishViewCount++;
        viewStarted = false;
        record(finishingInput ? "finish_view_finishing_enter" : "finish_view_enter");
        // Preserve the framework's finishComposingText behavior; never suppress it to pass.
        try { super.onFinishInputView(finishingInput); } finally { record("finish_view_exit"); }
    }

    @Override public void onFinishInput() {
        invalidate();
        finishCount++;
        started = false;
        viewStarted = false;
        record("finish_enter");
        try { super.onFinishInput(); } finally { record("finish_exit"); }
    }

    @Override public void onUnbindInput() {
        invalidate();
        unbindCount++;
        bound = false;
        started = false;
        viewStarted = false;
        record("unbind_enter");
        try { super.onUnbindInput(); } finally { record("unbind_exit"); }
    }

    private void cancelReadiness() {
        ready = false;
        if (readiness != null) { main.removeCallbacks(readiness); readiness = null; }
    }

    private void invalidate() {
        cancelReadiness();
        generation++;
        composeAttempted = false;
        commitAttempted = false;
    }

    private boolean matchesQa() {
        EditorInfo info = getCurrentInputEditorInfo();
        return info != null && QA.equals(info.packageName);
    }

    private boolean canUseConnection() {
        return eligible && !destroyed && bound && started && viewStarted &&
                getCurrentInputStarted() && matchesQa() && getCurrentInputConnection() != null;
    }

    private final BroadcastReceiver control = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            if (!eligible || destroyed || intent == null || !CONTROL.equals(intent.getAction()) ||
                    !TEST_APK.equals(intent.getPackage()) || !isOrderedBroadcast()) return;
            String operation = "invalid";
            JSONObject response;
            try {
                String requested = intent.getStringExtra("operation");
                if ("status".equals(requested) || "compose".equals(requested) || "commit".equals(requested)) {
                    operation = requested;
                }
                response = execute(operation, intent);
            } catch (RuntimeException failure) {
                response = state(false, operation, "exception");
                put(response, "errorType", failure.getClass().getSimpleName());
            }
            setResultCode(response.optBoolean("ok") ? 0 : 1);
            setResultData(Base64.encodeToString(response.toString().getBytes(StandardCharsets.UTF_8), Base64.NO_WRAP));
        }
    };

    private JSONObject execute(String operation, Intent intent) {
        if ("status".equals(operation)) return state(true, operation, "observed");
        if (!"compose".equals(operation) && !"commit".equals(operation)) {
            return state(false, "invalid", "unsupported_operation");
        }
        if (!intent.hasExtra("generation") || intent.getIntExtra("generation", -1) != generation) {
            return state(false, operation, "stale_generation");
        }
        if (!ready || !canUseConnection()) return state(false, operation, "not_ready");
        InputConnection connection = getCurrentInputConnection();
        if (connection == null) return state(false, operation, "no_connection");
        if (commitAttempted || ("compose".equals(operation) && composeAttempted)) {
            return state(false, operation, "already_attempted");
        }
        if ("compose".equals(operation)) {
            composeAttempted = true; // Mark BEFORE calling across processes; failures are not retried.
            composeCount++;
            record("compose_call");
            boolean accepted = connection.setComposingText("\u310b", 1);
            record(accepted ? "compose_accepted" : "compose_rejected");
            JSONObject out = state(accepted, operation, accepted ? "accepted" : "connection_rejected");
            put(out, "composeAccepted", accepted);
            return out;
        }
        commitAttempted = true;
        commitCount++;
        record("commit_call");
        boolean committed = connection.commitText("\u4f60\u597d", 1);
        record(committed ? "commit_accepted" : "commit_rejected");
        terminalFinishCount++;
        record("terminal_finish_call");
        boolean finished = connection.finishComposingText();
        record(finished ? "terminal_finish_accepted" : "terminal_finish_rejected");
        JSONObject out = state(committed && finished, operation,
                committed && finished ? "accepted" : "connection_rejected");
        put(out, "commitAccepted", committed);
        put(out, "finishAccepted", finished);
        return out;
    }

    private JSONObject state(boolean ok, String operation, String reason) {
        JSONObject out = new JSONObject();
        put(out, "schema", 1);
        put(out, "ok", ok);
        put(out, "operation", operation);
        put(out, "reason", reason);
        put(out, "generation", generation);
        put(out, "createdAtElapsedMs", createdAt);
        put(out, "sampledAtElapsedMs", SystemClock.elapsedRealtime());
        put(out, "ready", ready && canUseConnection());
        put(out, "started", started && getCurrentInputStarted());
        put(out, "viewStarted", viewStarted);
        put(out, "bound", bound);
        put(out, "matchesQa", matchesQa());
        put(out, "bindCount", bindCount);
        put(out, "startCount", startCount);
        put(out, "startViewCount", startViewCount);
        put(out, "finishViewCount", finishViewCount);
        put(out, "finishCount", finishCount);
        put(out, "unbindCount", unbindCount);
        put(out, "composeCount", composeCount);
        put(out, "commitCount", commitCount);
        put(out, "terminalFinishCount", terminalFinishCount);
        put(out, "composeAttempted", composeAttempted);
        put(out, "commitAttempted", commitAttempted);
        put(out, "traceDropped", traceDropped);
        put(out, "lifecycleTrace", new JSONArray(trace));
        return out;
    }

    private void record(String event) {
        JSONObject item = new JSONObject();
        put(item, "event", event); // Callers supply fixed tokens only.
        put(item, "atElapsedMs", SystemClock.elapsedRealtime());
        put(item, "generation", generation);
        if (trace.size() == TRACE_LIMIT) { trace.removeFirst(); traceDropped++; }
        trace.addLast(item);
    }

    private static void put(JSONObject object, String key, Object value) {
        try { object.put(key, value); } catch (JSONException impossible) {
            throw new IllegalStateException("fixed JSON schema", impossible);
        }
    }

    @Override public void onDestroy() {
        destroyed = true;
        invalidate();
        record("destroy");
        try {
            if (registered) {
                registered = false;
                unregisterReceiver(control);
            }
        } finally { super.onDestroy(); }
    }
}
