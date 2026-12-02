package com.wangzan101.mika.woowbot;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.os.Bundle;
import android.view.ViewGroup;
import android.webkit.WebView;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;

/** Test APK process: plain Activity and WebView, with the same test asset as the product host. */
public final class VanillaWebFocusControlActivity extends Activity {
    private WebView web;

    @SuppressLint("SetJavaScriptEnabled")
    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        try (InputStream input = getAssets().open("web-focus-control/fixture.html");
             ByteArrayOutputStream output = new ByteArrayOutputStream()) {
            byte[] buffer = new byte[4096];
            int count;
            while ((count = input.read(buffer)) != -1) output.write(buffer, 0, count);
            web = new WebView(this);
            web.getSettings().setJavaScriptEnabled(true);
            setContentView(web);
            web.loadDataWithBaseURL("https://web-entry-fixture.invalid/", output.toString(StandardCharsets.UTF_8.name()), "text/html", "UTF-8", null);
        } catch (Exception error) {
            throw new IllegalStateException("Unable to load focus control fixture", error);
        }
    }

    @Override public void onDestroy() {
        if (web != null) {
            if (web.getParent() instanceof ViewGroup) ((ViewGroup) web.getParent()).removeView(web);
            web.destroy();
        }
        super.onDestroy();
    }
}
