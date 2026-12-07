package com.wangzan101.mika.woowbot;

import android.app.Activity;
import android.content.pm.ApplicationInfo;
import android.graphics.Point;
import android.graphics.Rect;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.Parcel;
import android.os.Process;
import android.os.ResultReceiver;
import android.os.SystemClock;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.accessibility.AccessibilityNodeInfo;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;
import org.json.JSONArray;
import org.json.JSONObject;
import java.util.ArrayList;
import java.util.UUID;

/** Disposable test-APK process. Binder capability exposes only snapshot/close. */
public final class NativeTalkBackGestureActivity extends Activity {
    public static final String ACTION = "io.woowtech.testing.TALKBACK_HARDWARE_GESTURE";
    public static final String LABEL = "Synthetic hardware gesture button";
    private final Handler main = new Handler(Looper.getMainLooper());
    private final String instance = UUID.randomUUID().toString();
    private String nonce;
    private Button button;
    private int clicks;
    private boolean detached, destroying;
    private ResultReceiver closeReply;
    private String closeRequest;
    private static final int MOTION_CAP = 32;
    private final ArrayList<MotionObservation> motionEvents = new ArrayList<>(MOTION_CAP);
    private int touchDispatchCount, genericDispatchCount, motionDropped, motionErrors;
    private static int increment(int count) { return count == Integer.MAX_VALUE ? count : count + 1; }
    private static final class MotionObservation {
        final boolean generic, pressurePositive;
        final long eventUptimeMs, receivedUptimeMs;
        final int action, source, tool, pointers;
        MotionObservation(MotionEvent event, boolean generic) {
            this.generic = generic; receivedUptimeMs = SystemClock.uptimeMillis();
            eventUptimeMs = event.getEventTime(); action = event.getActionMasked(); source = event.getSource();
            pointers = event.getPointerCount(); tool = pointers > 0 ? event.getToolType(0) : -1;
            pressurePositive = pointers > 0 && event.getPressure(0) > 0;
        }
        JSONObject json() throws Exception {
            return new JSONObject().put("dispatch", generic ? "generic" : "touch")
                .put("eventUptimeMs", eventUptimeMs).put("receivedUptimeMs", receivedUptimeMs)
                .put("actionMasked", action).put("source", source).put("toolType", tool)
                .put("pointerCount", pointers).put("pressurePositive", pressurePositive);
        }
    }
    private void observeMotion(MotionEvent event, boolean generic) {
        if (nonce == null || destroying) return;
        // Main-thread metadata only. Do not retain, change or redispatch the event.
        try {
            if (generic) genericDispatchCount = increment(genericDispatchCount);
            else touchDispatchCount = increment(touchDispatchCount);
            if (motionEvents.size() == MOTION_CAP) { motionDropped = increment(motionDropped); return; }
            motionEvents.add(new MotionObservation(event, generic));
        } catch (Throwable ignored) { motionErrors = increment(motionErrors); }
    }
    @Override public boolean dispatchTouchEvent(MotionEvent event) {
        observeMotion(event, false);
        return super.dispatchTouchEvent(event);
    }
    @Override public boolean dispatchGenericMotionEvent(MotionEvent event) {
        observeMotion(event, true);
        return super.dispatchGenericMotionEvent(event);
    }
    private JSONObject motionSnapshot() throws Exception {
        JSONArray events = new JSONArray();
        for (MotionObservation event : motionEvents) events.put(event.json());
        return new JSONObject().put("status", motionErrors == 0 ? "observed" : "partial")
            .put("generation", 1).put("cap", MOTION_CAP).put("events", events)
            .put("touchDispatchCount", touchDispatchCount).put("genericDispatchCount", genericDispatchCount)
            .put("dropped", motionDropped).put("errors", motionErrors).put("truncated", motionDropped > 0)
            .put("sampledUptimeMs", SystemClock.uptimeMillis());
    }
    private final ResultReceiver commands = new ResultReceiver(main) {
        @Override protected void onReceiveResult(int code, Bundle data) {
            try {
                if (destroying || nonce == null || data == null) return;
                ResultReceiver reply = data.getParcelable("reply", ResultReceiver.class);
                String request = data.getString("request");
                long remaining = data.getLong("deadline", 0) - SystemClock.elapsedRealtime();
                if (reply == null || reply.getClass() != ResultReceiver.class ||
                    !nonce.equals(data.getString("nonce")) || !instance.equals(data.getString("instance")) ||
                    request == null || !request.matches("[0-9a-f-]{36}") || remaining <= 0 || remaining > (code == 2 ? 10_000 : 3000)) return;
                if (code == 2) { closeReply = reply; closeRequest = request; finish(); }
                else if (code == 1) {
                    try { NativeTalkBackGestureActivity.this.respond(reply, code, request, snapshot()); }
                    catch (Throwable failure) { NativeTalkBackGestureActivity.this.respond(reply, -1, request, new JSONObject()); }
                }
            } catch (Throwable ignored) { /* Malformed IPC never escapes into the host main loop. */ }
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
        if (reply == null || reply.getClass() != ResultReceiver.class || nonce == null ||
            !nonce.matches("[0-9a-f-]{36}")) { finish(); return; }
        button = new Button(this);
        button.setText(LABEL);
        button.setContentDescription(LABEL);
        button.setOnClickListener(v -> clicks++);
        button.addOnAttachStateChangeListener(new View.OnAttachStateChangeListener() {
            @Override public void onViewAttachedToWindow(View v) { detached = false; }
            @Override public void onViewDetachedFromWindow(View v) { detached = true; }
        });
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setGravity(android.view.Gravity.CENTER);
        TextView heading = new TextView(this);
        heading.setText("Synthetic gesture heading");
        heading.setAccessibilityHeading(true);
        root.addView(heading, new LinearLayout.LayoutParams(-1, -2));
        LinearLayout.LayoutParams layout = new LinearLayout.LayoutParams(-1, -2);
        int margin = Math.round(24 * getResources().getDisplayMetrics().density);
        layout.setMargins(margin, margin, margin, margin);
        root.addView(button, layout);
        setContentView(root);
        Bundle out = base("created");
        out.putParcelable("commands", frameworkReceiver(commands));
        out.putBoolean("savedStateNull", true);
        reply.send(0, out);
    }

    public static ResultReceiver frameworkReceiver(ResultReceiver receiver) {
        Parcel parcel = Parcel.obtain();
        try {
            receiver.writeToParcel(parcel, 0); parcel.setDataPosition(0);
            ResultReceiver value = ResultReceiver.CREATOR.createFromParcel(parcel);
            if (value.getClass() != ResultReceiver.class) throw new IllegalStateException("Receiver class");
            return value;
        } finally { parcel.recycle(); }
    }

    private Bundle base(String request) {
        Bundle out = new Bundle(); out.putString("nonce", nonce); out.putString("instance", instance);
        out.putString("request", request); out.putInt("pid", Process.myPid()); out.putInt("uid", Process.myUid());
        out.putInt("generation", 1); return out;
    }
    private void respond(ResultReceiver reply, int code, String request, JSONObject state) {
        Bundle out = base(request); out.putString("state", state.toString()); reply.send(code, out);
    }
    public static int readScaledTouchSlop(View target) {
        if (Looper.myLooper() != Looper.getMainLooper()) throw new IllegalStateException("Slop read requires main thread");
        android.view.Display display = target.getDisplay();
        android.view.Display contextDisplay = target.getContext().getDisplay();
        if (!target.isAttachedToWindow() || display == null || contextDisplay == null ||
            display.getDisplayId() != 0 || contextDisplay.getDisplayId() != display.getDisplayId())
            throw new IllegalStateException("Unknown target/context display");
        // General ViewConfiguration touch slop, not a TalkBack exploration threshold.
        int value = ViewConfiguration.get(target.getContext()).getScaledTouchSlop();
        if (value <= 0) throw new IllegalStateException("Unknown touch slop");
        return value;
    }
    private JSONObject snapshot() throws Exception {
        if (!button.isAttachedToWindow()) return new JSONObject().put("status", "notReady")
            .put("generation", 1).put("attached", false);
        Rect bounds = new Rect(); boolean visible = button.getGlobalVisibleRect(bounds);
        Point display = new Point(); getDisplay().getRealSize(display);
        AccessibilityNodeInfo info = new AccessibilityNodeInfo(button);
        int window; try { window = info.getWindowId(); } finally { info.recycle(); }
        return new JSONObject().put("status", "observed").put("generation", 1).put("clickCount", clicks)
            .put("attached", button.isAttachedToWindow()).put("shown", button.isShown())
            .put("windowFocus", button.hasWindowFocus()).put("visible", visible)
            .put("windowId", window).put("displayId", getDisplay().getDisplayId())
            .put("scaledTouchSlopPx", readScaledTouchSlop(button))
            .put("width", display.x).put("height", display.y)
            .put("bounds", new JSONArray(new int[]{bounds.left, bounds.top, bounds.right, bounds.bottom}))
            .put("sampledUptimeMs", SystemClock.uptimeMillis());
    }
    @Override protected void onDestroy() {
        destroying = true; boolean cleared = button == null, superDone = false;
        try {
            if (button != null) {
                button.setOnClickListener(null);
                ((android.view.ViewGroup) button.getParent()).removeView(button); cleared = true;
            }
        } catch (Throwable ignored) { }
        try { super.onDestroy(); superDone = true; } catch (Throwable ignored) { }
        if (closeReply != null) {
            Bundle out = base(closeRequest); out.putBoolean("destroyed", true);
            out.putBoolean("detached", detached); out.putBoolean("cleared", cleared); out.putBoolean("superDone", superDone);
            // Reuse the existing close ACK; no extra snapshot request or timing loop.
            try { out.putString("motionObservation", motionSnapshot().toString()); }
            catch (Throwable ignored) { out.putString("motionObservation", "{\"status\":\"unknown\",\"reason\":\"snapshot_failed\"}"); }
            ResultReceiver reply = closeReply; closeReply = null;
            main.post(() -> { try { reply.send(2, out); } catch (Throwable ignored) { } });
        }
    }
}
