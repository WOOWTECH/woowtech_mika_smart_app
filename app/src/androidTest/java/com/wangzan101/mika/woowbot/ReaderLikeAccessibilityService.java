package com.wangzan101.mika.woowbot;

import android.accessibilityservice.AccessibilityService;
import android.app.Application;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.Process;
import android.os.ResultReceiver;
import android.os.SystemClock;
import android.view.accessibility.AccessibilityEvent;
import android.view.accessibility.AccessibilityNodeInfo;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.UUID;

/** OS-bound test service, not TalkBack. Only explicit synthetic probes read aggregate counts. */
public final class ReaderLikeAccessibilityService extends AccessibilityService {
    public static final String QUERY = "com.wangzan101.mika.testing.READER_ROOT_COUNTS";
    private static final AtomicBoolean BUSY = new AtomicBoolean();
    private static final String PROCESS_LIFETIME = UUID.randomUUID().toString();
    private final String serviceLifetime = UUID.randomUUID().toString();
    private final Handler main = new Handler(Looper.getMainLooper());
    private volatile boolean connected;
    private volatile int generation;
    private boolean registered;

    @Override protected void onServiceConnected() {
        super.onServiceConnected();
        if (Build.VERSION.SDK_INT < 35 || !emulator()) return;
        String target = targetPackage();
        if (target == null) return;
        connected = true;
        generation++;
        if (!registered) {
            registerReceiver(query, new IntentFilter(QUERY), Context.RECEIVER_EXPORTED);
            registered = true;
        }
    }

    private static boolean emulator() {
        return "ranchu".equals(Build.HARDWARE) || "goldfish".equals(Build.HARDWARE);
    }

    private String targetPackage() {
        String pkg = getPackageName();
        if ("io.woowtech.agent.pocomediaqa.test".equals(pkg)) return "io.woowtech.agent.pocomediaqa";
        if ("io.woowtech.assistant.dev.test".equals(pkg)) return "io.woowtech.assistant.dev";
        return null;
    }

    private final BroadcastReceiver query = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            if (!connected || Build.VERSION.SDK_INT < 35 || !QUERY.equals(intent.getAction())) return;
            String target = targetPackage();
            if (target == null || !target.equals(getSentFromPackage())) return;
            try {
                if (getSentFromUid() != getPackageManager().getApplicationInfo(target, 0).uid) return;
                if (!intent.getBooleanExtra("syntheticOptIn", false)) return;
                long deadline = intent.getLongExtra("deadline", 0);
                long now = SystemClock.elapsedRealtime();
                int window = intent.getIntExtra("window", -1);
                String nonce = intent.getStringExtra("nonce");
                ResultReceiver reply = intent.getParcelableExtra("reply", ResultReceiver.class);
                if (deadline <= now || deadline > now + 2_000 || reply == null ||
                    nonce == null || !nonce.matches("[0-9a-f-]{36}")) return;
                // Identity only: same sender/fixture/deadline guards, no root query or service mutation.
                if ("identity".equals(intent.getStringExtra("operation"))) {
                    if (!intent.getBooleanExtra("processLifetimeOptIn", false)) return;
                    Bundle identity = new Bundle();
                    identity.putInt("schema", 1);
                    identity.putInt("pid", Process.myPid());
                    identity.putString("processToken", PROCESS_LIFETIME);
                    identity.putString("serviceToken", serviceLifetime);
                    identity.putInt("generation", generation);
                    identity.putBoolean("connected", connected);
                    identity.putBoolean("readerProcess", (getPackageName() + ":reader_like").equals(Application.getProcessName()));
                    send(reply, nonce, "identity", -1, identity);
                    return;
                }
                if (window < 0) return;
                if (!BUSY.compareAndSet(false, true)) {
                    send(reply, nonce, "busy", window, null); return;
                }
                final int ticket = generation;
                AtomicBoolean settled = new AtomicBoolean();
                Runnable timeout = () -> {
                    if (settled.compareAndSet(false, true)) send(reply, nonce, "timeout", window, null);
                };
                main.postDelayed(timeout, Math.max(1, deadline - now));
                Thread worker = new Thread(() -> {
                    Bundle counts = null;
                    String outcome = "unavailable";
                    try {
                        if (connected && generation == ticket && SystemClock.elapsedRealtime() < deadline) {
                            AccessibilityNodeInfo root = getRootInActiveWindow();
                            if (root != null) {
                                try {
                                    if (root.getWindowId() != window || !target.contentEquals(root.getPackageName() == null ? "" : root.getPackageName())) {
                                        outcome = "window_or_package_mismatch";
                                    } else {
                                        Counts state = new Counts(deadline, window, target);
                                        state.visit(root, 0, false);
                                        counts = state.bundle();
                                        outcome = state.truncated ? "bounded_incomplete" : "observed";
                                    }
                                } finally { root.recycle(); }
                            }
                        }
                    } catch (Throwable ignored) {
                        outcome = "query_error";
                    } finally {
                        if (!connected || generation != ticket) { outcome = "service_invalidated"; counts = null; }
                        if (SystemClock.elapsedRealtime() >= deadline) { outcome = "timeout"; counts = null; }
                        if (settled.compareAndSet(false, true)) send(reply, nonce, outcome, window, counts);
                        main.removeCallbacks(timeout);
                        // A timed-out Binder query holds this slot until it actually returns.
                        BUSY.set(false);
                    }
                }, "synthetic-reader-root");
                worker.setDaemon(true);
                try { worker.start(); } catch (Throwable ignored) {
                    main.removeCallbacks(timeout); BUSY.set(false);
                    if (settled.compareAndSet(false, true)) send(reply, nonce, "worker_unavailable", window, null);
                }
            } catch (Exception ignored) { /* Malformed/unknown callers never query a root. */ }
        }
    };

    private static void send(ResultReceiver reply, String nonce, String status, int window, Bundle counts) {
        Bundle result = counts == null ? new Bundle() : counts;
        result.putString("nonce", nonce);
        result.putString("status", status);
        result.putInt("window", window);
        result.putLong("sampledAtElapsedRealtimeMs", SystemClock.elapsedRealtime());
        try { reply.send(0, result); } catch (RuntimeException ignored) {
            // A dead test client must not retain the single query slot.
        }
    }

    private static final class Counts {
        final long deadline;
        final int window;
        final String target;
        int nodes, webNodes, webEditables, webButtons;
        boolean truncated;
        Counts(long deadline, int window, String target) {
            this.deadline = deadline; this.window = window; this.target = target;
        }
        void visit(AccessibilityNodeInfo node, int depth, boolean insideWeb) {
            if (nodes >= 100 || depth > 20 || SystemClock.elapsedRealtime() >= deadline) { truncated = true; return; }
            if (node.getWindowId() != window || !target.contentEquals(node.getPackageName() == null ? "" : node.getPackageName())) { truncated = true; return; }
            nodes++;
            CharSequence klass = node.getClassName();
            boolean web = insideWeb || "android.webkit.WebView".contentEquals(klass == null ? "" : klass);
            if (web) {
                webNodes++;
                if (node.isVisibleToUser() && node.isEditable()) webEditables++;
                if (node.isVisibleToUser() && "android.widget.Button".contentEquals(klass == null ? "" : klass)) webButtons++;
            }
            int children = node.getChildCount();
            for (int i = 0; i < children; i++) {
                if (nodes >= 100 || SystemClock.elapsedRealtime() >= deadline) { truncated = true; break; }
                AccessibilityNodeInfo child = node.getChild(i);
                if (child == null) { truncated = true; continue; }
                try { visit(child, depth + 1, web); } finally { child.recycle(); }
            }
        }
        Bundle bundle() {
            Bundle b = new Bundle();
            b.putInt("nodes", nodes); b.putInt("webNodes", webNodes);
            b.putInt("webEditables", webEditables); b.putInt("webButtons", webButtons);
            b.putBoolean("truncated", truncated);
            return b;
        }
    }

    private void disconnectProbe() {
        if (!connected && !registered) return;
        connected = false;
        generation++;
        if (registered) {
            registered = false;
            try { unregisterReceiver(query); } catch (IllegalArgumentException ignored) { }
        }
    }

    @Override public boolean onUnbind(Intent intent) {
        disconnectProbe();
        return super.onUnbind(intent);
    }

    @Override public void onDestroy() {
        disconnectProbe();
        super.onDestroy();
    }
    @Override public void onAccessibilityEvent(AccessibilityEvent event) { }
    @Override public void onInterrupt() { }
}
