package com.wangzan101.mika.woowbot;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.graphics.Insets;
import android.os.Bundle;
import android.util.Log;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.webkit.WebView;
import android.widget.FrameLayout;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;

/** Test APK process: plain Activity and WebView, with the same test asset as the product host. */
public final class VanillaWebFocusControlActivity extends Activity {
    private static final String TAG = "VanillaFocusControl";
    private WebView web;

    @SuppressLint("SetJavaScriptEnabled")
    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        Log.i(TAG, "onCreate savedState=" + (state != null) + " task=" + getTaskId());
        try (InputStream input = getAssets().open("web-focus-control/fixture.html");
             ByteArrayOutputStream output = new ByteArrayOutputStream()) {
            byte[] buffer = new byte[4096];
            int count;
            while ((count = input.read(buffer)) != -1) output.write(buffer, 0, count);
            web = new WebView(this);
            web.getSettings().setJavaScriptEnabled(true);
            // Keep fields out from under system bars on edge-to-edge Android 15+.
            FrameLayout container = new FrameLayout(this);
            container.setOnApplyWindowInsetsListener((view, insets) -> {
                Insets bars = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
                view.setPadding(bars.left, bars.top, bars.right, bars.bottom);
                Log.i(TAG, "systemInsets=" + bars);
                return insets;
            });
            container.addView(web, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
            setContentView(container);
            web.loadDataWithBaseURL("https://web-entry-fixture.invalid/", output.toString(StandardCharsets.UTF_8.name()), "text/html", "UTF-8", null);
            Log.i(TAG, "fixture load requested bytes=" + output.size());
        } catch (Exception error) {
            throw new IllegalStateException("Unable to load focus control fixture", error);
        }
    }

    @Override protected void onResume() { super.onResume(); Log.i(TAG, "onResume task=" + getTaskId()); }
    @Override protected void onPause() { Log.i(TAG, "onPause task=" + getTaskId()); super.onPause(); }
    @Override public void onWindowFocusChanged(boolean focused) {
        super.onWindowFocusChanged(focused);
        Log.i(TAG, "windowFocus=" + focused + " task=" + getTaskId());
    }
    @Override public void onDestroy() {
        Log.i(TAG, "onDestroy task=" + getTaskId());
        if (web != null) {
            if (web.getParent() instanceof ViewGroup) ((ViewGroup) web.getParent()).removeView(web);
            web.destroy();
        }
        super.onDestroy();
    }
}
