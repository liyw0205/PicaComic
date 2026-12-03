package com.github.pacalini.pica_comic;

import android.app.Activity;
import android.content.Intent;
import android.content.res.AssetFileDescriptor;
import android.database.Cursor;
import android.net.Uri;
import android.os.CancellationSignal;
import android.os.OperationCanceledException;
import android.provider.DocumentsContract;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

public final class LocalLibraryDocuments {
    private static final int PICK_DIRECTORY = 0x5044;
    private static final int MAX_ENTRIES = 50000;
    private static final int MAX_BYTES = 64 * 1024 * 1024;
    private static final String ID = DocumentsContract.Document.COLUMN_DOCUMENT_ID;
    private static final String NAME = DocumentsContract.Document.COLUMN_DISPLAY_NAME;
    private static final String MIME = DocumentsContract.Document.COLUMN_MIME_TYPE;
    private final Activity activity;
    private final AtomicBoolean closed = new AtomicBoolean();
    private final ThreadPoolExecutor executor = new ThreadPoolExecutor(2, 2, 0L,
            TimeUnit.MILLISECONDS, new ArrayBlockingQueue<>(16));
    private final ConcurrentHashMap<String, CancellationSignal> requests = new ConcurrentHashMap<>();
    private MethodChannel.Result picker;

    public LocalLibraryDocuments(Activity activity) {
        this.activity = activity;
    }

    public void register(BinaryMessenger messenger) {
        new MethodChannel(messenger, "pica_comic/local_library")
                .setMethodCallHandler((call, result) -> {
                    if (closed.get()) {
                        result.error("closed", "目录访问已关闭", null);
                    } else if (call.method.equals("pickDirectory")) {
                        pickDirectory(result);
                    } else if (call.method.equals("cancel")) {
                        String id = call.argument("requestId");
                        CancellationSignal signal = id == null ? null : requests.get(id);
                        if (signal != null) signal.cancel();
                        result.success(null);
                    } else if (call.method.equals("listDirectory") || call.method.equals("readPage")) {
                        submit(call, result);
                    } else {
                        result.notImplemented();
                    }
                });
    }

    @SuppressWarnings("deprecation")
    private void pickDirectory(MethodChannel.Result result) {
        if (picker != null) {
            result.error("busy", "已有目录选择器打开", null);
            return;
        }
        picker = result;
        try {
            activity.startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION
                            | Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                            | Intent.FLAG_GRANT_PREFIX_URI_PERMISSION), PICK_DIRECTORY);
        } catch (Exception error) {
            picker = null;
            result.error("picker_unavailable", "无法打开目录选择器", null);
        }
    }

    public void onResult(int requestCode, int resultCode, Intent data) {
        if (requestCode != PICK_DIRECTORY || picker == null) return;
        MethodChannel.Result result = picker;
        picker = null;
        if (resultCode != Activity.RESULT_OK || data == null || data.getData() == null) {
            result.success(null);
            return;
        }
        Uri tree = data.getData();
        try {
            requireTree(tree);
            if ((data.getFlags() & Intent.FLAG_GRANT_READ_URI_PERMISSION) == 0) {
                throw new SecurityException();
            }
            activity.getContentResolver().takePersistableUriPermission(tree,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION);
            executor.execute(() -> {
                try {
                    checkOpen();
                    requireGrant(tree);
                    Uri root = DocumentsContract.buildDocumentUriUsingTree(tree,
                            DocumentsContract.getTreeDocumentId(tree));
                    try (Cursor cursor = activity.getContentResolver().query(root,
                            new String[]{ID, NAME, MIME}, null, null, null)) {
                        if (cursor == null || !cursor.moveToFirst()
                                || !DocumentsContract.Document.MIME_TYPE_DIR.equals(cursor.getString(2))) {
                            throw new IOException();
                        }
                        Map<String, Object> value = new HashMap<>();
                        value.put("tree", tree.toString());
                        value.put("reference", root.toString());
                        value.put("name", cursor.getString(1));
                        checkOpen();
                        result.success(value);
                    }
                } catch (Exception error) {
                    fail(result, error);
                }
            });
        } catch (Exception error) {
            fail(result, error);
        }
    }

    private void submit(MethodCall call, MethodChannel.Result result) {
        String id = call.argument("requestId");
        if (id == null || id.isEmpty() || id.length() > 128) {
            result.error("invalid_request", "无效的目录请求", null);
            return;
        }
        CancellationSignal signal = new CancellationSignal();
        if (requests.putIfAbsent(id, signal) != null) {
            result.error("invalid_request", "目录请求已存在", null);
            return;
        }
        try {
            executor.execute(() -> {
                try {
                    checkOpen();
                    signal.throwIfCanceled();
                    Uri tree = Uri.parse(required(call, "tree"));
                    requireTree(tree);
                    requireGrant(tree);
                    Uri document = document(tree, required(call, "reference"));
                    Object value = call.method.equals("listDirectory")
                            ? list(tree, document, signal) : read(call, document, signal);
                    checkOpen();
                    signal.throwIfCanceled();
                    result.success(value);
                } catch (Exception error) {
                    fail(result, signal.isCanceled() ? new OperationCanceledException() : error);
                } finally {
                    requests.remove(id, signal);
                }
            });
        } catch (RejectedExecutionException error) {
            requests.remove(id, signal);
            fail(result, error);
        }
    }

    private List<Map<String, Object>> list(Uri tree, Uri document,
                                           CancellationSignal signal) throws IOException {
        Uri children = DocumentsContract.buildChildDocumentsUriUsingTree(tree,
                DocumentsContract.getDocumentId(document));
        List<Map<String, Object>> entries = new ArrayList<>();
        try (Cursor cursor = activity.getContentResolver().query(children,
                new String[]{ID, NAME, MIME}, null, null, null, signal)) {
            if (cursor == null) throw new IOException();
            while (cursor.moveToNext()) {
                signal.throwIfCanceled();
                checkOpen();
                if (entries.size() >= MAX_ENTRIES) {
                    throw new IllegalStateException("entry_limit");
                }
                String documentId = cursor.getString(0);
                if (documentId == null || documentId.isEmpty()) throw new IOException();
                Map<String, Object> entry = new HashMap<>();
                entry.put("reference", DocumentsContract.buildDocumentUriUsingTree(tree,
                        documentId).toString());
                entry.put("name", cursor.getString(1));
                entry.put("isDirectory", DocumentsContract.Document.MIME_TYPE_DIR.equals(cursor.getString(2)));
                entries.add(entry);
            }
            if (cursor.getExtras().getBoolean(DocumentsContract.EXTRA_LOADING, false)) {
                throw new IOException();
            }
        }
        return entries;
    }

    private byte[] read(MethodCall call, Uri document, CancellationSignal signal) throws IOException {
        Number requested = call.argument("maxBytes");
        long requestedLimit = requested == null ? 32 * 1024 * 1024 : requested.longValue();
        if (requestedLimit < 1 || requestedLimit > MAX_BYTES) throw new IllegalArgumentException();
        int limit = (int) requestedLimit;
        try (AssetFileDescriptor descriptor = activity.getContentResolver()
                .openAssetFileDescriptor(document, "r", signal)) {
            if (descriptor == null) throw new IOException();
            if (descriptor.getLength() > limit) throw new IllegalStateException("page_limit");
            signal.setOnCancelListener(() -> {
                try { descriptor.close(); } catch (IOException ignored) { }
            });
            try (InputStream input = descriptor.createInputStream();
                 ByteArrayOutputStream output = new ByteArrayOutputStream()) {
                byte[] buffer = new byte[64 * 1024];
                int count;
                while ((count = input.read(buffer)) != -1) {
                    signal.throwIfCanceled();
                    checkOpen();
                    if (count > limit - output.size()) throw new IllegalStateException("page_limit");
                    output.write(buffer, 0, count);
                }
                if (output.size() == 0) throw new IOException();
                return output.toByteArray();
            } finally {
                signal.setOnCancelListener(null);
            }
        }
    }

    private static String required(MethodCall call, String name) {
        String value = call.argument(name);
        if (value == null || value.isEmpty()) throw new IllegalArgumentException();
        return value;
    }

    private static void requireTree(Uri tree) {
        if (!"content".equals(tree.getScheme()) || !DocumentsContract.isTreeUri(tree)) {
            throw new IllegalArgumentException();
        }
    }

    private void requireGrant(Uri tree) {
        boolean granted = activity.getContentResolver().getPersistedUriPermissions().stream()
                .anyMatch(permission -> permission.isReadPermission() && tree.equals(permission.getUri()));
        if (!granted) throw new SecurityException();
    }

    private static Uri document(Uri tree, String reference) {
        Uri document = Uri.parse(reference);
        if (!"content".equals(document.getScheme())
                || !tree.getAuthority().equals(document.getAuthority())
                || !DocumentsContract.getTreeDocumentId(tree)
                .equals(DocumentsContract.getTreeDocumentId(document))) {
            throw new IllegalArgumentException();
        }
        // Building with the granted tree retains the provider's ancestry checks.
        return DocumentsContract.buildDocumentUriUsingTree(tree,
                DocumentsContract.getDocumentId(document));
    }

    private void checkOpen() {
        if (closed.get()) throw new OperationCanceledException();
    }

    private static void fail(MethodChannel.Result result, Exception error) {
        String code = error instanceof SecurityException ? "permission_lost"
                : error instanceof OperationCanceledException ? "cancelled"
                : error instanceof RejectedExecutionException ? "busy"
                : error instanceof IllegalArgumentException ? "invalid_reference"
                : error instanceof IllegalStateException && "entry_limit".equals(error.getMessage())
                ? "entry_limit" : error instanceof IllegalStateException && "page_limit".equals(error.getMessage())
                ? "page_limit" : "directory_io";
        result.error(code, "无法读取所选目录或图片，请重试或重新授权", null);
    }

    public void close() {
        if (!closed.compareAndSet(false, true)) return;
        if (picker != null) {
            picker.error("closed", "目录访问已关闭", null);
            picker = null;
        }
        for (CancellationSignal signal : requests.values()) signal.cancel();
        executor.shutdown();
    }
}
