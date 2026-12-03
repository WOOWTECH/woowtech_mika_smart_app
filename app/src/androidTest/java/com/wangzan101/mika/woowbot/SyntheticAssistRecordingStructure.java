package com.wangzan101.mika.woowbot;

import android.graphics.Matrix;
import android.os.Bundle;
import android.os.LocaleList;
import android.util.Pair;
import android.view.ViewStructure;
import android.view.autofill.AutofillId;
import android.view.autofill.AutofillValue;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

/** Bounded, write-only Assist receiver for the fixed synthetic fixture, never real pages. */
public final class SyntheticAssistRecordingStructure extends ViewStructure {
    private static final int MAX_NODES = 100;
    private static final int MAX_DEPTH = 20;
    private static final class Capture {
        final List<SyntheticAssistRecordingStructure> nodes = new ArrayList<>();
        final CountDownLatch done = new CountDownLatch(1);
        SyntheticAssistRecordingStructure sink;
        int pending;
        boolean returned, closed, truncated;
        void checkDone() { if (returned && pending == 0) done.countDown(); }
    }
    private final Capture capture;
    private final int index, parent, depth;
    private final Map<String, Object> fields = new LinkedHashMap<>();
    private final Map<Integer, SyntheticAssistRecordingStructure> children = new LinkedHashMap<>();
    private int childCount;
    private boolean asynchronous, committed;

    public SyntheticAssistRecordingStructure() {
        this(new Capture(), 0, -1, 0);
        capture.nodes.add(this);
        capture.sink = new SyntheticAssistRecordingStructure(capture, -1, -1, 0);
    }
    private SyntheticAssistRecordingStructure(Capture capture, int index, int parent, int depth) {
        this.capture = capture; this.index = index; this.parent = parent; this.depth = depth;
    }
    private void put(String key, Object value) {
        synchronized (capture) {
            if (!capture.closed && index >= 0) fields.put(key, value);
        }
    }
    private ViewStructure child(int position, boolean async) {
        synchronized (capture) {
            if (capture.closed || index < 0) return capture.sink;
            if (position < 0 || position >= childCount || depth >= MAX_DEPTH) {
                capture.truncated = true;
                return capture.sink;
            }
            SyntheticAssistRecordingStructure node = children.get(position);
            if (node == null) {
                if (capture.nodes.size() >= MAX_NODES) {
                    capture.truncated = true;
                    return capture.sink;
                }
                node = new SyntheticAssistRecordingStructure(capture, capture.nodes.size(), index, depth + 1);
                children.put(position, node);
                capture.nodes.add(node);
            }
            if (async && !node.asynchronous) { node.asynchronous = true; capture.pending++; }
            return node;
        }
    }
    @Override public ViewStructure newChild(int index) { return child(index, false); }
    @Override public ViewStructure asyncNewChild(int index) { return child(index, true); }
    @Override public void asyncCommit() {
        synchronized (capture) {
            if (capture.closed || index < 0) return;
            if (asynchronous && !committed) { committed = true; capture.pending--; }
            capture.checkDone();
        }
    }
    /** Called in finally after onProvideVirtualStructure returns; callbacks may finish earlier. */
    public void invocationReturned() {
        synchronized (capture) { if (!capture.closed) { capture.returned = true; capture.checkDone(); } }
    }
    /** Only the instrumentation/background thread waits, never the WebView's UI thread. */
    public boolean await(long timeoutMillis) throws InterruptedException {
        return capture.done.await(timeoutMillis, TimeUnit.MILLISECONDS);
    }
    /** Freeze even on timeout: late callbacks cannot mutate the emitted receipt. */
    public JSONObject snapshot(String status) throws JSONException {
        synchronized (capture) {
            capture.closed = true;
            JSONArray nodes = new JSONArray();
            int editableCount = 0, buttonCount = 0;
            Set<String> ids = new LinkedHashSet<>();
            for (SyntheticAssistRecordingStructure node : capture.nodes) {
                JSONObject item = new JSONObject().put("index", node.index).put("parent", node.parent)
                        .put("depth", node.depth).put("children", node.childCount)
                        .put("async", node.asynchronous).put("committed", node.committed);
                for (Map.Entry<String, Object> entry : node.fields.entrySet()) item.put(entry.getKey(), entry.getValue());
                boolean editable = "android.widget.EditText".equals(node.fields.get("class"))
                        || "textarea".equals(node.fields.get("htmlTag"))
                        || "textbox".equals(node.fields.get("htmlRole"))
                        || Boolean.TRUE.equals(node.fields.get("contentEditable"));
                boolean button = "android.widget.Button".equals(node.fields.get("class"))
                        || "button".equals(node.fields.get("htmlTag"))
                        || "button".equals(node.fields.get("htmlRole"));
                if (editable) editableCount++;
                if (button) buttonCount++;
                if (node.fields.get("htmlId") instanceof String) ids.add((String) node.fields.get("htmlId"));
                item.put("editableControl", editable).put("buttonControl", button);
                nodes.put(item);
            }
            return new JSONObject().put("status", status)
                    .put("completed", "completed".equals(status) && capture.returned && capture.pending == 0)
                    .put("invocationReturned", capture.returned).put("pendingAsync", capture.pending)
                    .put("truncated", capture.truncated).put("nodeCount", nodes.length())
                    .put("controls", new JSONObject().put("editable", editableCount).put("button", buttonCount))
                    .put("syntheticIds", new JSONArray(ids)).put("nodes", nodes);
        }
    }
    public void close() { synchronized (capture) { capture.closed = true; } }
    @Override public void setChildCount(int count) {
        synchronized (capture) {
            if (capture.closed || index < 0) return;
            if (count < 0 || count > MAX_NODES) capture.truncated = true;
            childCount = Math.max(0, Math.min(count, MAX_NODES));
        }
    }
    @Override public int addChildCount(int count) {
        synchronized (capture) {
            int old = childCount;
            setChildCount((int) Math.max(0L, Math.min((long) old + count, Integer.MAX_VALUE)));
            return old;
        }
    }
    @Override public int getChildCount() { synchronized (capture) { return childCount; } }

    public static String safeText(CharSequence value) {
        if (value == null) return null;
        for (String allowed : Arrays.asList("", "輸入測試", "訊息輸入", "富文字輸入", "傳送訊息", "尚未傳送", "控制按鈕")) {
            if (allowed.contentEquals(value)) return allowed;
        }
        return "[redacted]";
    }
    public static String safeClass(CharSequence value) {
        if (value == null) return null;
        for (String allowed : Arrays.asList("", "android.view.View", "android.view.ViewGroup", "android.webkit.WebView",
                "android.widget.FrameLayout", "android.widget.LinearLayout", "android.widget.TextView",
                "android.widget.EditText", "android.widget.Button", "android.widget.CheckBox",
                "androidx.compose.ui.platform.ComposeView", "androidx.compose.ui.viewinterop.ViewFactoryHolder")) {
            if (allowed.contentEquals(value)) return allowed;
        }
        return "other";
    }
    @Override public void setClassName(String value) { put("class", safeClass(value)); }
    @Override public void setText(CharSequence value) { put("text", safeText(value)); }
    @Override public void setText(CharSequence value, int start, int end) { setText(value); }
    @Override public void setHint(CharSequence value) { put("hint", safeText(value)); }
    @Override public void setContentDescription(CharSequence value) { put("description", safeText(value)); }
    @Override public CharSequence getText() { synchronized (capture) { return (String) fields.get("text"); } }
    @Override public CharSequence getHint() { synchronized (capture) { return (String) fields.get("hint"); } }
    @Override public int getTextSelectionStart() { return -1; }
    @Override public int getTextSelectionEnd() { return -1; }
    @Override public void setDimens(int left, int top, int scrollX, int scrollY, int width, int height) {
        put("bounds", new JSONArray(Arrays.asList(left, top, width, height)));
    }
    @Override public void setVisibility(int value) { put("visibility", value); }
    @Override public void setEnabled(boolean value) { put("enabled", value); }
    @Override public void setFocusable(boolean value) { put("focusable", value); }
    @Override public void setFocused(boolean value) { put("focused", value); }
    @Override public void setAccessibilityFocused(boolean value) { put("accessibilityFocused", value); }
    @Override public void setClickable(boolean value) { put("clickable", value); }
    @Override public void setInputType(int value) { put("inputType", value); }

    // Chromium writes URL/provider extras into this sink. Never inspect, retain or serialize them.
    @Override public Bundle getExtras() { return new Bundle(); }
    @Override public boolean hasExtras() { return false; }
    @Override public void setWebDomain(String value) {}
    @Override public void setId(int id, String packageName, String typeName, String entryName) {}
    private static final class SafeHtmlInfo extends HtmlInfo {
        final String tag;
        final Map<String, String> attributes;
        SafeHtmlInfo(String tag, Map<String, String> attributes) {
            this.tag = tag; this.attributes = new LinkedHashMap<>(attributes);
        }
        @Override public String getTag() { return tag; }
        @Override public List<Pair<String, String>> getAttributes() {
            List<Pair<String, String>> result = new ArrayList<>();
            for (Map.Entry<String, String> item : attributes.entrySet()) result.add(Pair.create(item.getKey(), item.getValue()));
            return result;
        }
    }
    @Override public void setHtmlInfo(HtmlInfo value) {
        // Only inspect our own allowlisted builder's result, never arbitrary provider metadata.
        if (!(value instanceof SafeHtmlInfo)) return;
        SafeHtmlInfo safe = (SafeHtmlInfo) value;
        put("htmlTag", safe.tag);
        if (safe.attributes.containsKey("id")) put("htmlId", safe.attributes.get("id"));
        if (safe.attributes.containsKey("role")) put("htmlRole", safe.attributes.get("role"));
        if (safe.attributes.containsKey("contenteditable")) put("contentEditable", true);
    }
    @Override public HtmlInfo.Builder newHtmlInfoBuilder(String tagName) {
        final String tag = Arrays.asList("html", "body", "div", "span", "label", "textarea", "input", "button").contains(tagName)
                ? tagName : "other";
        return new HtmlInfo.Builder() {
            private final Map<String, String> safe = new LinkedHashMap<>();
            @Override public HtmlInfo.Builder addAttribute(String name, String value) {
                if ("id".equals(name) && Arrays.asList("composer", "editor", "plainButton", "send", "status").contains(value)) safe.put(name, value);
                if ("role".equals(name) && Arrays.asList("textbox", "button", "status").contains(value)) safe.put(name, value);
                if ("contenteditable".equals(name) && ("true".equals(value) || "".equals(value))) safe.put(name, "true");
                return this;
            }
            @Override public HtmlInfo build() { return new SafeHtmlInfo(tag, safe); }
        };
    }
    @Override public AutofillId getAutofillId() { return null; }
    @Override public void setAutofillId(AutofillId value) {}
    @Override public void setAutofillId(AutofillId parent, int virtualId) {}
    @Override public void setAutofillType(int value) {}
    @Override public void setAutofillHints(String[] values) {}
    @Override public void setAutofillValue(AutofillValue value) {}
    @Override public void setAutofillOptions(CharSequence[] values) {}
    @Override public void setDataIsSensitive(boolean value) {}
    @Override public void setTextStyle(float size, int foreground, int background, int style) {}
    @Override public void setTextLines(int[] offsets, int[] baselines) {}
    @Override public void setTransformation(Matrix value) {}
    @Override public void setElevation(float value) {}
    @Override public void setAlpha(float value) {}
    @Override public void setCheckable(boolean value) {}
    @Override public void setChecked(boolean value) {}
    @Override public void setSelected(boolean value) {}
    @Override public void setActivated(boolean value) {}
    @Override public void setLongClickable(boolean value) {}
    @Override public void setContextClickable(boolean value) {}
    @Override public void setOpaque(boolean value) {}
    @Override public void setLocaleList(LocaleList value) {}
}
