package com.wangzan101.mika.woowbot;

import android.accessibilityservice.AccessibilityServiceInfo;
import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.graphics.Insets;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.view.accessibility.AccessibilityManager;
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

/** Plain WebView in the test APK process: no Kotlin or product subclass dependencies.
 * The nonce-scoped bridge only drives real InputConnection operations after external AX focus.
 * evaluateJavascript is read-only; no focus/click/text injection or activation fallback.
 */
public final class ReaderLikeWebViewControlActivity extends Activity {
    public static final String PROBE = "READER_LIKE_PROBE:";
    public static final String COMMAND = "com.wangzan101.mika.woowbot.READER_LIKE_IME_COMMAND";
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

    private final BroadcastReceiver receiver = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            if (!COMMAND.equals(intent.getAction()) || !nonce.equals(intent.getStringExtra("nonce"))) return;
            String operation = intent.getStringExtra("operation");
            if ("close".equals(operation)) { finish(); return; }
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
        if (nonce == null || nonce.isEmpty()) throw new IllegalArgumentException("Missing test nonce");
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
        } catch (Exception failure) { throw new IllegalStateException("Unable to create reader-like control", failure); }
    }

    private final Runnable sample = new Runnable() {
        @Override public void run() {
            if (destroyed) return;
            web.evaluateJavascript("JSON.stringify({ready:document.title==='輸入測試'," +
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
                            .put("nonce", nonce).put("sequence", sequence).put("accepted", accepted).put("error", error)
                            .put("webViewClass", web.getClass().getName()).put("fixtureSha256", fixtureHash)
                            .put("windowFocus", web.hasWindowFocus()).put("viewFocus", web.hasFocus())
                            .put("managerEnabled", manager.isEnabled()).put("enabledServicesVisibleToApp", services)
                            .put("imeVisible", web.getRootWindowInsets() != null && web.getRootWindowInsets().isVisible(WindowInsets.Type.ime()))
                            .put("webviewPackage", WebView.getCurrentWebViewPackage().packageName)
                            .put("webviewVersion", WebView.getCurrentWebViewPackage().versionName);
                    String text = PROBE + observation;
                    if (!text.contentEquals(probe.getText())) probe.setText(text);
                } catch (Exception failure) { probe.setText(PROBE + "{\"probeError\":\"" + failure.getClass().getSimpleName() + "\"}"); }
                finally { if (!destroyed) handler.postDelayed(this, 150); }
            });
        }
    };

    @Override public void onDestroy() {
        destroyed = true;
        handler.removeCallbacksAndMessages(null);
        if (registered) unregisterReceiver(receiver);
        if (web != null) {
            if (web.getParent() instanceof ViewGroup) ((ViewGroup) web.getParent()).removeView(web);
            web.destroy();
        }
        super.onDestroy();
    }
}
