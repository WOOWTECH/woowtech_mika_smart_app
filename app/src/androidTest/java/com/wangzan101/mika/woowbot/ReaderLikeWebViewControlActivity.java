package com.wangzan101.mika.woowbot;

import android.accessibilityservice.AccessibilityServiceInfo;
import android.annotation.SuppressLint;
import android.app.Activity;
import android.app.Application;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.ApplicationInfo;
import android.graphics.Insets;
import android.os.Bundle;
import android.os.Binder;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.ResultReceiver;
import android.os.Process;
import android.os.SystemClock;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.view.accessibility.AccessibilityManager;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputMethodManager;
import android.webkit.WebView;
import android.widget.LinearLayout;
import android.widget.TextView;
import org.json.JSONArray;
import org.json.JSONObject;
import org.json.JSONTokener;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.UUID;

/** Plain WebView in the test APK process: no Kotlin or product subclass dependencies.
 * The nonce-scoped bridge only drives real InputConnection operations after external AX focus.
 * evaluateJavascript is read-only; no focus/click/text injection or activation fallback.
 */
public final class ReaderLikeWebViewControlActivity extends Activity {
    public static final String PROBE = "READER_LIKE_PROBE:";
    public static final String COMMAND = "com.wangzan101.mika.woowbot.READER_LIKE_IME_COMMAND";
    private static final String PROCESS_LIFETIME = UUID.randomUUID().toString();
    private static final Binder PROCESS_BINDER = new Binder();
    private final Handler handler = new Handler(Looper.getMainLooper());
    private WebView web;
    private TextView probe;
    private InputConnection connection;
    private String nonce;
    private String fixtureHash;
    private int sequence;
    private boolean accepted;
    private String error = "";
    private boolean registered;
    private boolean destroyed;
    private ResultReceiver closedReply;
    private final String instance = UUID.randomUUID().toString();
    private String closeRequestId;
    private boolean processLifetimeExperiment;
    private boolean exitAfterClose;
    private boolean savedStateNull;
    // Separate opt-in protocol. No dynamic sampling fields are written to the visible probe.
    private boolean axQueryHistoryExperiment;
    private String latestObservation;
    private long observationAt;
    private int observationNumber;
    private int lastSnapshotRequest;

    private final BroadcastReceiver receiver = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            if (!COMMAND.equals(intent.getAction()) || !nonce.equals(intent.getStringExtra("nonce"))) return;
            if (processLifetimeExperiment) {
                // New process-lifetime mode cannot accept an IME command or an unverified close sender.
                try {
                    String target = "io.woowtech.agent.pocomediaqa";
                    if (!target.equals(getSentFromPackage()) ||
                        getSentFromUid() != getPackageManager().getApplicationInfo(target, 0).uid) return;
                } catch (Exception ignored) { return; }
                if (axQueryHistoryExperiment && "snapshot".equals(intent.getStringExtra("operation"))) {
                    replySnapshot(intent);
                    return;
                }
                if (!"close".equals(intent.getStringExtra("operation"))) return;
            }
            String operation = intent.getStringExtra("operation");
            if ("close".equals(operation)) {
                String requestId = intent.getStringExtra("closeRequestId");
                if (!instance.equals(intent.getStringExtra("instance")) || requestId == null || requestId.isEmpty()) return;
                if (closeRequestId == null) { closeRequestId = requestId; finish(); }
                return;
            }
            sequence = intent.getIntExtra("sequence", -1);
            accepted = false;
            error = "";
            try {
                if ("hideIme".equals(operation)) {
                    accepted = getSystemService(InputMethodManager.class).hideSoftInputFromWindow(web.getWindowToken(), 0);
                    return; // Keep the current InputConnection and DOM focus untouched.
                }
                if (connection == null) connection = web.onCreateInputConnection(new EditorInfo());
                if (connection == null) throw new IllegalStateException("No input connection after AX click");
                String text = intent.getStringExtra("text");
                if ("compose".equals(operation)) accepted = connection.setComposingText(text, 1);
                else if ("commit".equals(operation)) accepted = connection.commitText(text, 1);
                else if ("finish".equals(operation)) accepted = connection.finishComposingText();
                else throw new IllegalArgumentException("Unknown IME operation");
            } catch (Exception failure) { error = failure.toString(); }
        }
    };

    @SuppressLint("SetJavaScriptEnabled")
    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        nonce = getIntent().getStringExtra("nonce");
        closedReply = getIntent().getParcelableExtra("closedReply", ResultReceiver.class);
        if (nonce == null || nonce.isEmpty()) throw new IllegalArgumentException("Missing test nonce");
        savedStateNull = state == null;
        processLifetimeExperiment = getIntent().getBooleanExtra("processLifetimeOptIn", false);
        if (processLifetimeExperiment) {
            int instrumentationPid = getIntent().getIntExtra("instrumentationPid", -1);
            int readerPid = getIntent().getIntExtra("readerPid", -1);
            if (Build.VERSION.SDK_INT != 35 || !("ranchu".equals(Build.HARDWARE) || "goldfish".equals(Build.HARDWARE)) ||
                (getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) == 0 ||
                !"io.woowtech.agent.pocomediaqa.test".equals(getPackageName()) ||
                !getPackageName().equals(Application.getProcessName()) ||
                instrumentationPid <= 0 || readerPid <= 0 || instrumentationPid == readerPid ||
                Process.myPid() == instrumentationPid || Process.myPid() == readerPid ||
                !nonce.matches("[0-9a-f-]{36}")) throw new IllegalArgumentException("Process fixture gate rejected");
            exitAfterClose = getIntent().getBooleanExtra("exitAfterClose", false);
        }
        axQueryHistoryExperiment = getIntent().getBooleanExtra("axQueryHistoryOptIn", false);
        if (axQueryHistoryExperiment && (!processLifetimeExperiment || exitAfterClose))
            throw new IllegalArgumentException("Query-history fixture gate rejected");
        try (InputStream input = getAssets().open("web-focus-control/reader-like-ime.html");
             ByteArrayOutputStream output = new ByteArrayOutputStream()) {
            byte[] buffer = new byte[4096];
            int count;
            while ((count = input.read(buffer)) != -1) output.write(buffer, 0, count);
            byte[] bytes = output.toByteArray();
            StringBuilder hash = new StringBuilder();
            for (byte value : MessageDigest.getInstance("SHA-256").digest(bytes)) hash.append(String.format("%02x", value & 255));
            fixtureHash = hash.toString();
            web = new WebView(this);
            web.getSettings().setJavaScriptEnabled(true);
            LinearLayout layout = new LinearLayout(this);
            layout.setOrientation(LinearLayout.VERTICAL);
            layout.setOnApplyWindowInsetsListener((view, insets) -> {
                Insets bars = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
                view.setPadding(bars.left, bars.top, bars.right, bars.bottom);
                return insets;
            });
            layout.addView(web, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
            probe = new TextView(this);
            probe.setTextSize(6);
            probe.setFocusable(false);
            layout.addView(probe, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,
                    (int) (48 * getResources().getDisplayMetrics().density)));
            setContentView(layout);
            registerReceiver(receiver, new IntentFilter(COMMAND), Context.RECEIVER_EXPORTED);
            registered = true;
            web.loadDataWithBaseURL("https://web-entry-fixture.invalid/", new String(bytes, StandardCharsets.UTF_8), "text/html", "UTF-8", null);
            handler.post(sample);
            if (processLifetimeExperiment) {
                ResultReceiver created = getIntent().getParcelableExtra("createdReply", ResultReceiver.class);
                if (created == null) throw new IllegalArgumentException("Missing creation reply");
                handler.post(() -> created.send(0, processIdentity()));
            }
        } catch (Exception failure) { throw new IllegalStateException("Unable to create reader-like control", failure); }
    }

    private final Runnable sample = new Runnable() {
        @Override public void run() {
            if (destroyed) return;
            web.evaluateJavascript("JSON.stringify({ready:document.title==='輸入測試'," +
                    (processLifetimeExperiment ? "documentReadyState:document.readyState," +
                    "fixtureInitialized:typeof window.events!=='undefined'&&typeof window.focusTrace!=='undefined'&&" +
                    "typeof window.submitCount!=='undefined'&&typeof window.buttonCount!=='undefined'," : "") +
                    "active:document.activeElement&&(document.activeElement.id||document.activeElement.tagName)," +
                    "hasFocus:document.hasFocus(),trace:window.focusTrace||[],events:window.events||[]," +
                    "composer:document.getElementById('composer')?.value,editor:document.getElementById('editor')?.textContent," +
                    "buttonCount:window.buttonCount,submitCount:window.submitCount,sendDisabled:document.getElementById('send')?.disabled," +
                    "status:document.getElementById('status')?.textContent})", result -> {
                if (destroyed) return;
                try {
                    Object decoded = new JSONTokener(result).nextValue();
                    if (!(decoded instanceof String)) return;
                    AccessibilityManager manager = getSystemService(AccessibilityManager.class);
                    JSONArray services = new JSONArray();
                    for (AccessibilityServiceInfo info : manager.getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK)) {
                        services.put(new JSONObject().put("id", info.getId()).put("eventTypes", info.eventTypes)
                                .put("feedbackType", info.feedbackType).put("capabilities", info.getCapabilities()));
                    }
                    JSONObject observation = new JSONObject().put("dom", new JSONObject((String) decoded))
                            .put("nonce", nonce).put("instance", instance).put("sequence", sequence).put("accepted", accepted).put("error", error)
                            .put("webViewClass", web.getClass().getName()).put("fixtureSha256", fixtureHash)
                            .put("windowFocus", web.hasWindowFocus()).put("viewFocus", web.hasFocus())
                            .put("managerEnabled", manager.isEnabled()).put("enabledServicesVisibleToApp", services)
                            .put("imeVisible", web.getRootWindowInsets() != null && web.getRootWindowInsets().isVisible(WindowInsets.Type.ime()))
                            .put("webviewPackage", WebView.getCurrentWebViewPackage().packageName)
                            .put("webviewVersion", WebView.getCurrentWebViewPackage().versionName);
                    if (processLifetimeExperiment) {
                        AccessibilityNodeInfo nativeNode = new AccessibilityNodeInfo(web);
                        int window;
                        try { window = nativeNode.getWindowId(); } finally { nativeNode.recycle(); }
                        observation.put("processLifetime", new JSONObject().put("pid", Process.myPid())
                                .put("token", PROCESS_LIFETIME).put("savedStateNull", savedStateNull)
                                .put("windowId", window).put("attached", web.isAttachedToWindow()).put("shown", web.isShown())
                                .put("width", web.getWidth()).put("height", web.getHeight())
                                .put("imeKnown", web.getRootWindowInsets() != null));
                    }
                    String text = PROBE + observation;
                    if (axQueryHistoryExperiment) {
                        latestObservation = observation.toString();
                        observationAt = SystemClock.elapsedRealtime();
                        observationNumber++;
                    }
                    if (!text.contentEquals(probe.getText())) probe.setText(text);
                } catch (Exception failure) {
                    if (axQueryHistoryExperiment) latestObservation = null;
                    probe.setText(PROBE + "{\"probeError\":\"" + failure.getClass().getSimpleName() + "\"}");
                }
                finally { if (!destroyed) handler.postDelayed(this, 150); }
            });
        }
    };

    /** Read the existing periodic sample only: no additional JS, AX query, action or focus. */
    private void replySnapshot(Intent intent) {
        long now = SystemClock.elapsedRealtime();
        long deadline = intent.getLongExtra("deadline", -1);
        int request = intent.getIntExtra("requestNumber", -1);
        String requestId = intent.getStringExtra("requestId");
        ResultReceiver reply = intent.getParcelableExtra("reply", ResultReceiver.class);
        if (destroyed || closeRequestId != null || !instance.equals(intent.getStringExtra("instance")) ||
            reply == null || requestId == null || !requestId.matches("[0-9a-f-]{36}") ||
            request != lastSnapshotRequest + 1 || request > 1024 || deadline <= now || deadline - now > 1500) return;
        lastSnapshotRequest = request;
        Bundle result = processIdentity();
        result.putString("requestId", requestId);
        result.putInt("requestNumber", request);
        result.putLong("replyAtElapsedRealtimeMs", now);
        result.putLong("sampleAtElapsedRealtimeMs", observationAt);
        result.putInt("sampleNumber", observationNumber);
        boolean fresh = latestObservation != null && now >= observationAt && now - observationAt <= 500;
        result.putString("status", fresh ? "observed" : "loading");
        if (fresh && latestObservation.getBytes(StandardCharsets.UTF_8).length <= 8192)
            result.putString("snapshot", latestObservation);
        else if (fresh) result.putString("status", "oversize");
        reply.send(0, result);
    }

    private Bundle processIdentity() {
        Bundle identity = new Bundle();
        identity.putInt("schema", 1);
        identity.putString("nonce", nonce);
        identity.putString("instance", instance);
        identity.putInt("pid", Process.myPid());
        identity.putString("processToken", PROCESS_LIFETIME);
        identity.putBinder("processBinder", PROCESS_BINDER);
        identity.putBoolean("savedStateNull", savedStateNull);
        identity.putBoolean("exitAfterClose", exitAfterClose);
        return identity;
    }

    @Override public void onDestroy() {
        destroyed = true;
        Bundle closed = processLifetimeExperiment ? processIdentity() : new Bundle();
        closed.putString("nonce", nonce);
        closed.putString("instance", instance);
        closed.putString("closeRequestId", closeRequestId);
        // Do not let an earlier cleanup failure prevent later resources being released.
        // This is a test-only Activity: return the exact failed stage instead of crashing
        // its main looper before the instrumentation receives a failure acknowledgement.
        try {
            handler.removeCallbacksAndMessages(null);
            closed.putBoolean("callbacksRemoved", true);
        } catch (RuntimeException failure) { closed.putString("callbacksError", failure.getClass().getName()); }
        try {
            if (registered) unregisterReceiver(receiver);
            registered = false;
            closed.putBoolean("receiverRemoved", true);
        } catch (RuntimeException failure) { closed.putString("receiverError", failure.getClass().getName()); }
        try {
            if (web != null && web.getParent() instanceof ViewGroup) ((ViewGroup) web.getParent()).removeView(web);
            closed.putBoolean("viewDetached", true);
        } catch (RuntimeException failure) { closed.putString("detachError", failure.getClass().getName()); }
        try {
            if (web != null) web.destroy();
            web = null;
            connection = null;
            closed.putBoolean("webDestroyed", true);
        } catch (RuntimeException failure) { closed.putString("webError", failure.getClass().getName()); }
        try {
            super.onDestroy();
            closed.putBoolean("superDestroyed", true);
        } catch (RuntimeException failure) { closed.putString("superError", failure.getClass().getName()); }
        ResultReceiver reply = closedReply;
        closedReply = null;
        boolean complete = closed.getBoolean("callbacksRemoved") && closed.getBoolean("receiverRemoved")
                && closed.getBoolean("viewDetached") && closed.getBoolean("webDestroyed") && closed.getBoolean("superDestroyed");
        // Post after destruction returns to the main looper. A queued close broadcast
        // or an empty accessibility root is not proof that the preceding host is gone.
        if (reply != null) handler.post(() -> {
            reply.send(complete ? 0 : 1, closed);
            // Only the opted-in test host kills ITSELF, after every destruction step and ACK.
            // The instrumentation and :reader_like processes were required to have distinct PIDs.
            if (complete && processLifetimeExperiment && exitAfterClose) Process.killProcess(Process.myPid());
        });
    }
}
