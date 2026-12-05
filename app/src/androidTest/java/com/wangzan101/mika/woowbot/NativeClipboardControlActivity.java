package com.wangzan101.mika.woowbot;

import android.app.Activity;
import android.content.pm.ApplicationInfo;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.Parcel;
import android.os.Process;
import android.os.ResultReceiver;
import android.os.SystemClock;
import android.text.Editable;
import android.text.TextWatcher;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowManager;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.inputmethod.InputMethodManager;
import android.widget.EditText;
import android.widget.LinearLayout;
import org.json.JSONObject;
import java.util.UUID;

/** Synthetic EditText only, in the test APK's process, without Kotlin/product/WebView.
 * The returned Binder capability accepts no text. Nonce+instance+request IDs bind all replies.
 */
public final class NativeClipboardControlActivity extends Activity {
    public static final String ACTION = "io.woowtech.testing.NATIVE_CLIPBOARD_CONTROL";
    public static final String LABEL = "Synthetic clipboard field";
    private final Handler main = new Handler(Looper.getMainLooper());
    private final String instance = UUID.randomUUID().toString();
    private String nonce;
    private EditText field;
    private int inputs, focusouts;
    private boolean detached, destroying;
    private ResultReceiver closeReply;
    private String closeId;
    private final ResultReceiver commands = new ResultReceiver(main) {
        @Override protected void onReceiveResult(int code, Bundle data) {
            ResultReceiver reply = data == null ? null : data.getParcelable("reply", ResultReceiver.class);
            if (reply == null || reply.getClass() != ResultReceiver.class) return;
            String request = data.getString("request");
            if (!nonce.equals(data.getString("nonce")) || !instance.equals(data.getString("instance")) ||
                request == null || request.length() != 36 || destroying ||
                data.getLong("deadline", 0) <= SystemClock.elapsedRealtime()) return;
            try {
                if (code == 3) { closeReply = reply; closeId = request; finish(); return; }
                if (code >= 4 && code <= 6) { NativeClipboardControlActivity.this.send(reply, code, request, clipboard(code)); return; }
                if (code == 2) getSystemService(InputMethodManager.class).hideSoftInputFromWindow(field.getWindowToken(), 0);
                else if (code != 1) throw new IllegalArgumentException();
                NativeClipboardControlActivity.this.send(reply, code, request, snapshot());
            } catch (Throwable failure) { NativeClipboardControlActivity.this.send(reply, -1, request, error(failure)); }
        }
    };
    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        if (state != null || Build.VERSION.SDK_INT != 35 ||
            !(Build.HARDWARE.equals("ranchu") || Build.HARDWARE.equals("goldfish")) ||
            !getPackageName().equals("io.woowtech.assistant.dev.test") ||
            (getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) == 0 ||
            !ACTION.equals(getIntent().getAction())) { finish(); return; }
        ResultReceiver reply = getIntent().getParcelableExtra("created", ResultReceiver.class);
        nonce = getIntent().getStringExtra("nonce");
        if (reply == null || reply.getClass() != ResultReceiver.class || nonce == null || nonce.length() != 36) { finish(); return; }
        getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE | WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_HIDDEN);
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setFocusableInTouchMode(true);
        field = new EditText(this);
        field.setContentDescription(LABEL);
        field.setInputType(android.text.InputType.TYPE_CLASS_TEXT | android.text.InputType.TYPE_TEXT_FLAG_MULTI_LINE);
        field.setMinLines(3);
        field.addTextChangedListener(new TextWatcher() {
            @Override public void beforeTextChanged(CharSequence s,int start,int count,int after) {}
            @Override public void onTextChanged(CharSequence s,int start,int before,int count) { inputs++; }
            @Override public void afterTextChanged(Editable e) {}
        });
        field.setOnFocusChangeListener((v, focused) -> { if (!focused) focusouts++; });
        field.addOnAttachStateChangeListener(new View.OnAttachStateChangeListener() {
            @Override public void onViewAttachedToWindow(View v) { detached=false; }
            @Override public void onViewDetachedFromWindow(View v) { detached=true; }
        });
        root.addView(field, new LinearLayout.LayoutParams(-1,-2));
        setContentView(root);
        Bundle out = base("created");
        out.putParcelable("commands", frameworkReceiver(commands));
        out.putBoolean("savedStateNull", true);
        reply.send(0,out);
    }
    /** Preserve the receiver Binder but never marshal a test-only anonymous class name.
     * The typed roundtrip uses the framework loader, like the remote Bundle reader.
     * This checks serialization before IPC; it sends no callback or UI action.
     */
    public static ResultReceiver frameworkReceiver(ResultReceiver receiver) {
        Parcel binderParcel = Parcel.obtain();
        Parcel typedParcel = Parcel.obtain();
        try {
            receiver.writeToParcel(binderParcel, 0);
            binderParcel.setDataPosition(0);
            ResultReceiver base = ResultReceiver.CREATOR.createFromParcel(binderParcel);
            if (base.getClass() != ResultReceiver.class) throw new IllegalStateException("Receiver is not framework base");
            typedParcel.writeParcelable(base, 0);
            typedParcel.setDataPosition(0);
            ResultReceiver checked = typedParcel.readParcelable(null, ResultReceiver.class);
            if (checked == null || checked.getClass() != ResultReceiver.class)
                throw new IllegalStateException("Framework receiver typed roundtrip failed");
            return checked;
        } finally {
            typedParcel.recycle();
            binderParcel.recycle();
        }
    }
    private Bundle base(String request) {
        Bundle b = new Bundle(); b.putString("nonce",nonce); b.putString("instance",instance);
        b.putString("request",request); b.putInt("pid",Process.myPid()); b.putInt("uid",Process.myUid()); return b;
    }
    private void send(ResultReceiver reply,int code,String request,JSONObject value) {
        Bundle out=base(request);out.putString("state",value.toString());reply.send(code,out);
    }
    private JSONObject error(Throwable failure) {
        try { return new JSONObject().put("status","unavailable").put("errorType",failure.getClass().getSimpleName()); }
        catch (Exception ignored) { return new JSONObject(); }
    }
    private JSONObject clipboard(int operation) throws Exception {
        // Read/write in the actual foreground host UID, not the background instrumentation UID.
        // The Binder protocol never accepts caller-provided text or clipboard labels.
        if (!field.isAttachedToWindow() || !field.isShown() || !field.hasWindowFocus())
            throw new IllegalStateException("Native clipboard host not foreground");
        android.content.ClipboardManager manager = getSystemService(android.content.ClipboardManager.class);
        JSONObject out = new JSONObject().put("status", "observed");
        if (operation == 4) return out.put("clipboardInitiallyEmpty", !manager.hasPrimaryClip());
        if (operation == 5) {
            if (manager.hasPrimaryClip()) throw new IllegalStateException("Clipboard no longer empty");
            manager.setPrimaryClip(android.content.ClipData.newPlainText("WOOW synthetic panel", "面板測試🙂"));
            return out.put("clipboardWritten", true);
        }
        android.content.ClipData clip = manager.getPrimaryClip();
        if (clip != null && (clip.getItemCount() != 1 ||
            !"WOOW synthetic panel".contentEquals(clip.getDescription().getLabel()) ||
            !"面板測試🙂".contentEquals(clip.getItemAt(0).getText())))
            throw new IllegalStateException("Clipboard ownership changed");
        manager.clearPrimaryClip();
        return out.put("clipboardCleared", true).put("clipboardEmptyAfter", !manager.hasPrimaryClip());
    }
    private JSONObject snapshot() throws Exception {
        String text=field.getText().toString();
        // Never export arbitrary input. Only this test's empty/fixed draft is permitted.
        String safe=text.isEmpty()?"":text.equals("面板測試🙂")?text:"unexpected";
        AccessibilityNodeInfo n = new AccessibilityNodeInfo(field);
        int window; try { window=n.getWindowId(); } finally { n.recycle(); }
        WindowInsets insets=field.getRootWindowInsets();
        return new JSONObject().put("status","observed").put("value",safe).put("valueLength",text.length())
            .put("unexpectedText",!text.isEmpty()&&!text.equals("面板測試🙂"))
            .put("valueEmpty",text.isEmpty()).put("inputs",inputs).put("focusout",focusouts)
            .put("selectionStart",field.getSelectionStart()).put("selectionEnd",field.getSelectionEnd())
            .put("viewFocus",field.hasFocus()).put("windowFocus",field.hasWindowFocus())
            .put("attached",field.isAttachedToWindow()).put("shown",field.isShown()).put("windowId",window)
            .put("imeKnown",insets!=null).put("imeVisible",insets!=null&&insets.isVisible(WindowInsets.Type.ime()))
            .put("capturedElapsedRealtimeMs",SystemClock.elapsedRealtime());
    }
    @Override protected void onDestroy() {
        destroying=true;
        boolean cleared=false, superDone=false;
        String failureType=null;
        try { field.setOnFocusChangeListener(null); ((android.view.ViewGroup)field.getParent()).removeView(field); cleared=true; }
        catch (Throwable failure) { failureType=failure.getClass().getSimpleName(); }
        try { super.onDestroy(); superDone=true; }
        catch (Throwable failure) { if(failureType==null)failureType=failure.getClass().getSimpleName(); }
        if (closeReply!=null) {
            final Bundle out=base(closeId);out.putBoolean("destroyed",true);out.putBoolean("detached",detached);
            out.putBoolean("cleared",cleared);out.putBoolean("superDone",superDone);
            if(failureType!=null)out.putString("errorType",failureType);
            final ResultReceiver reply=closeReply;closeReply=null;
            main.post(() -> reply.send(3,out));
        }
    }
}
