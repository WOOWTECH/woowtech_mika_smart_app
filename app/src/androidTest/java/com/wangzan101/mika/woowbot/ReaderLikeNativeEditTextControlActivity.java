package com.wangzan101.mika.woowbot;

import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.graphics.Insets;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.provider.Settings;
import android.text.Editable;
import android.text.InputType;
import android.text.SpanWatcher;
import android.text.Spannable;
import android.text.Spanned;
import android.text.TextWatcher;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.view.inputmethod.BaseInputConnection;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputConnection;
import android.view.inputmethod.InputConnectionWrapper;
import android.view.inputmethod.InputMethodManager;
import android.view.inputmethod.TextAttribute;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.TextView;
import org.json.JSONArray;
import org.json.JSONObject;
import java.util.ArrayList;
import java.util.List;

/** Test APK only, synthetic text. Framework EditText plus passive InputConnection observation.
 * Keeps the real configured IME; does not emulate an IME or alter its lifecycle callbacks.
 * External commands intentionally reuse one manually created IC, matching the WebView diagnostic.
 */
public final class ReaderLikeNativeEditTextControlActivity extends Activity {
    public static final String PROBE = "NATIVE_IME_PROBE:";
    public static final String COMMAND = "com.wangzan101.mika.woowbot.NATIVE_IME_COMMAND";
    public static final String LABEL = "原生輸入對照";
    private final Handler handler = new Handler(Looper.getMainLooper());
    private final List<JSONObject> trace = new ArrayList<>();
    private final ThreadLocal<String> commandOrigin = new ThreadLocal<>();
    private ObservedEditText editor;
    private TextView probe;
    private InputConnection external;
    private String nonce;
    private int sequence;
    private int connectionIds;
    private int externalId;
    private int droppedEvents;
    private boolean accepted;
    private String error = "";
    private boolean registered;
    private boolean destroyed;
    private String lastSpanState = "";
    private Boolean lastImeVisible;

    private JSONObject state() {
        JSONObject s = new JSONObject();
        try {
            if (editor == null) return s;
            Editable text = editor.getText();
            s.put("text", text.toString()).put("selectionStart", editor.getSelectionStart())
                .put("selectionEnd", editor.getSelectionEnd())
                .put("composingStart", BaseInputConnection.getComposingSpanStart(text))
                .put("composingEnd", BaseInputConnection.getComposingSpanEnd(text))
                .put("viewFocus", editor.hasFocus()).put("windowFocus", editor.hasWindowFocus())
                .put("imeVisible", editor.getRootWindowInsets() != null &&
                    editor.getRootWindowInsets().isVisible(WindowInsets.Type.ime()));
        } catch (Exception e) { throw new IllegalStateException(e); }
        return s;
    }

    private synchronized void event(String kind, int connection, String detail) {
        try {
            if (trace.size() >= 512) { droppedEvents++; return; }
            JSONObject e = new JSONObject().put("index", trace.size()).put("timeNs", SystemClock.elapsedRealtimeNanos())
                .put("kind", kind).put("connection", connection).put("detail", detail)
                .put("origin", commandOrigin.get() == null ? "framework-or-ime" : commandOrigin.get())
                .put("thread", Thread.currentThread().getName());
            // View state is only read on its UI thread. IC method logs retain timing off-thread.
            if (Looper.myLooper() == Looper.getMainLooper()) e.put("state", state());
            trace.add(e);
        } catch (Exception e) { throw new IllegalStateException(e); }
    }

    private void observeSpans() {
        JSONObject s = state();
        String signature = s.optInt("composingStart", -1) + ":" + s.optInt("composingEnd", -1);
        if (!signature.equals(lastSpanState)) {
            lastSpanState = signature;
            event("composingSpans", 0, signature);
        }
    }

    private final class ObservedEditText extends EditText {
        ObservedEditText(Context context) { super(context); }
        @Override public InputConnection onCreateInputConnection(EditorInfo info) {
            InputConnection base = super.onCreateInputConnection(info);
            final int id = ++connectionIds;
            if ("captureExternal".equals(commandOrigin.get())) externalId = id;
            event("onCreateInputConnection", id, "inputType=" + info.inputType + ",imeOptions=" + info.imeOptions +
                ",initialSelection=" + info.initialSelStart + ":" + info.initialSelEnd +
                ",target=" + (base == null ? "null" : base.getClass().getName()));
            if (base == null) return null;
            return new InputConnectionWrapper(base, false) {
                @Override public boolean finishComposingText() {
                    event("finishComposingText.before", id, "");
                    boolean result = super.finishComposingText();
                    event("finishComposingText.after", id, Boolean.toString(result));
                    return result;
                }
                @Override public boolean setComposingText(CharSequence text, int cursor) {
                    event("setComposingText.before", id, text + ";cursor=" + cursor);
                    boolean result = super.setComposingText(text, cursor);
                    event("setComposingText.after", id, Boolean.toString(result));
                    return result;
                }
                @Override public boolean setComposingText(CharSequence text, int cursor, TextAttribute attribute) {
                    event("setComposingTextWithAttribute.before", id, text + ";cursor=" + cursor);
                    boolean result = super.setComposingText(text, cursor, attribute);
                    event("setComposingTextWithAttribute.after", id, Boolean.toString(result));
                    return result;
                }
                @Override public boolean commitText(CharSequence text, int cursor) {
                    event("commitText.before", id, text + ";cursor=" + cursor);
                    boolean result = super.commitText(text, cursor);
                    event("commitText.after", id, Boolean.toString(result));
                    return result;
                }
                @Override public boolean commitText(CharSequence text, int cursor, TextAttribute attribute) {
                    event("commitTextWithAttribute.before", id, text + ";cursor=" + cursor);
                    boolean result = super.commitText(text, cursor, attribute);
                    event("commitTextWithAttribute.after", id, Boolean.toString(result));
                    return result;
                }
                @Override public void closeConnection() {
                    event("closeConnection.before", id, "");
                    super.closeConnection();
                    event("closeConnection.after", id, "");
                }
            };
        }
        @Override protected void onSelectionChanged(int start, int end) {
            super.onSelectionChanged(start, end);
            // TextView construction may call this before the outer editor is assigned.
            if (editor != null) event("selection", 0, start + ":" + end);
        }
    }

    private final class CompositionWatcher implements SpanWatcher {
        @Override public void onSpanAdded(Spannable text, Object what, int start, int end) { observeSpans(); }
        @Override public void onSpanRemoved(Spannable text, Object what, int start, int end) { observeSpans(); }
        @Override public void onSpanChanged(Spannable text, Object what, int oldStart, int oldEnd, int start, int end) { observeSpans(); }
    }

    private final BroadcastReceiver receiver = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            if (!COMMAND.equals(intent.getAction()) || !nonce.equals(intent.getStringExtra("nonce"))) return;
            int incoming = intent.getIntExtra("sequence", -1);
            if (incoming <= sequence) return;
            sequence = incoming;
            String operation = intent.getStringExtra("operation");
            commandOrigin.set(operation);
            accepted = false; error = "";
            try {
                event("command.before", externalId, operation);
                InputMethodManager imm = getSystemService(InputMethodManager.class);
                String text = intent.getStringExtra("text");
                if ("captureExternal".equals(operation)) {
                    if (external != null) throw new IllegalStateException("External connection already captured");
                    external = editor.onCreateInputConnection(new EditorInfo());
                    accepted = external != null;
                } else if ("hide".equals(operation)) accepted = imm.hideSoftInputFromWindow(editor.getWindowToken(), 0);
                else if ("show".equals(operation)) accepted = imm.showSoftInput(editor, 0);
                else if ("checkpoint".equals(operation)) accepted = true;
                else if ("close".equals(operation)) { accepted = true; finish(); }
                else {
                    if (external == null) throw new IllegalStateException("No external connection captured");
                    if (!"ㄋ".equals(text) && !"你好".equals(text) && !"草稿".equals(text) && !"finish".equals(operation))
                        throw new IllegalArgumentException("Synthetic text only");
                    if ("compose".equals(operation)) accepted = external.setComposingText(text, 1);
                    else if ("commit".equals(operation)) accepted = external.commitText(text, 1);
                    else if ("finish".equals(operation)) accepted = external.finishComposingText();
                    else throw new IllegalArgumentException("Unknown operation");
                }
            } catch (Exception failure) { error = failure.toString(); }
            finally {
                event("command.after", externalId, operation + ";accepted=" + accepted + ";error=" + error);
                commandOrigin.remove();
                publish();
            }
        }
    };

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        nonce = getIntent().getStringExtra("nonce");
        if (nonce == null || nonce.isEmpty()) throw new IllegalArgumentException("Missing nonce");
        LinearLayout layout = new LinearLayout(this);
        layout.setOrientation(LinearLayout.VERTICAL);
        layout.setFocusableInTouchMode(true);
        layout.setOnApplyWindowInsetsListener((view, insets) -> {
            Insets bars = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
            view.setPadding(bars.left, bars.top, bars.right, bars.bottom);
            boolean visible = insets.isVisible(WindowInsets.Type.ime());
            if (lastImeVisible == null || lastImeVisible != visible) {
                lastImeVisible = visible;
                event("imeInsets", 0, Boolean.toString(visible));
            }
            return insets;
        });
        editor = new ObservedEditText(this);
        editor.setContentDescription(LABEL);
        editor.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_MULTI_LINE | InputType.TYPE_TEXT_FLAG_CAP_SENTENCES);
        editor.setMinLines(3);
        editor.setOnFocusChangeListener((view, focused) -> event("viewFocus", 0, Boolean.toString(focused)));
        editor.addTextChangedListener(new TextWatcher() {
            @Override public void beforeTextChanged(CharSequence s, int start, int count, int after) { }
            @Override public void onTextChanged(CharSequence s, int start, int before, int count) { event("textChanged", 0, ""); }
            @Override public void afterTextChanged(Editable text) { observeSpans(); }
        });
        editor.getText().setSpan(new CompositionWatcher(), 0, 0, Spanned.SPAN_INCLUSIVE_INCLUSIVE);
        layout.addView(editor, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        probe = new TextView(this);
        probe.setFocusable(false); probe.setTextSize(5);
        layout.addView(probe, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 72));
        setContentView(layout);
        layout.requestFocus();
        registerReceiver(receiver, new IntentFilter(COMMAND), Context.RECEIVER_EXPORTED);
        registered = true;
        event("activityCreate", 0, "native EditText; no WebView");
        handler.post(sample);
    }

    private synchronized void publish() {
        if (probe == null || destroyed) return;
        try {
            JSONObject s = state().put("nonce", nonce).put("sequence", sequence).put("accepted", accepted)
                .put("error", error).put("externalConnectionId", externalId).put("connectionCount", connectionIds)
                .put("defaultIme", Settings.Secure.getString(getContentResolver(), Settings.Secure.DEFAULT_INPUT_METHOD))
                .put("traceDropped", droppedEvents).put("trace", new JSONArray(trace));
            String value = PROBE + s;
            if (!value.contentEquals(probe.getText())) probe.setText(value);
        } catch (Exception failure) { throw new IllegalStateException(failure); }
    }
    private final Runnable sample = new Runnable() {
        @Override public void run() {
            if (destroyed) return;
            observeSpans(); publish(); handler.postDelayed(this, 100);
        }
    };
    @Override public void onWindowFocusChanged(boolean focused) {
        super.onWindowFocusChanged(focused); event("windowFocus", 0, Boolean.toString(focused));
    }
    @Override public void onDestroy() {
        destroyed = true; handler.removeCallbacksAndMessages(null);
        if (registered) unregisterReceiver(receiver);
        super.onDestroy();
    }
}
