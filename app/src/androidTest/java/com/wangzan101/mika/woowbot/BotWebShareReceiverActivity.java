package com.wangzan101.mika.woowbot;

import android.app.Activity;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.util.ArrayList;

/** Test APK only, separate UID/process, no Kotlin runtime dependency or production receiver. */
public class BotWebShareReceiverActivity extends Activity {
    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        Intent result = new Intent("webshare.test.RECEIVED");
        result.setPackage(getPackageName().replaceFirst("\\.test$", ""));
        result.putExtra("receiverUid", android.os.Process.myUid());
        result.putExtra("receiverPackage", getPackageName());
        result.putExtra("flags", getIntent().getFlags());
        result.putExtra("text", getIntent().getStringExtra(Intent.EXTRA_TEXT));
        result.putExtra("action", getIntent().getAction());
        ArrayList<Uri> uris = new ArrayList<>();
        try {
            if (Intent.ACTION_SEND_MULTIPLE.equals(getIntent().getAction())) {
                ArrayList<Uri> streams = getIntent().getParcelableArrayListExtra(Intent.EXTRA_STREAM);
                if (streams != null) uris.addAll(streams);
            } else {
                Uri stream = getIntent().getParcelableExtra(Intent.EXTRA_STREAM);
                if (stream != null) uris.add(stream);
            }
            if (uris.size() > 4) throw new IllegalArgumentException("Too many test streams");
            result.putExtra("count", uris.size());
            for (int i = 0; i < uris.size(); i++) {
                Uri uri = uris.get(i);
                result.putExtra("uri" + i, uri.toString());
                result.putExtra("type" + i, getContentResolver().getType(uri));
                try (Cursor c = getContentResolver().query(uri, null, null, null, null)) {
                    if (c == null || !c.moveToFirst()) throw new IllegalStateException("Missing metadata");
                    result.putExtra("name" + i, c.getString(c.getColumnIndexOrThrow(OpenableColumns.DISPLAY_NAME)));
                }
                try (InputStream in = getContentResolver().openInputStream(uri); ByteArrayOutputStream out = new ByteArrayOutputStream()) {
                    byte[] buffer = new byte[4096]; int size;
                    while ((size = in.read(buffer)) != -1) {
                        out.write(buffer, 0, size);
                        if (out.size() > 150000) throw new IllegalArgumentException("Test sample too large");
                    }
                    result.putExtra("bytes" + i, out.toByteArray());
                }
                boolean denied = false;
                try (ParcelFileDescriptor ignored = getContentResolver().openFileDescriptor(uri, "rw")) {
                    // Opening successfully is already a failure: do not corrupt the received data.
                } catch (Exception expected) { denied = true; }
                result.putExtra("writeDenied" + i, denied);
            }
        } catch (Exception error) { result.putExtra("error", error.toString()); }
        sendBroadcast(result);
        finish();
    }
}
