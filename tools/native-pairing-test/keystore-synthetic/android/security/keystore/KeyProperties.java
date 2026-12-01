package android.security.keystore;

/** Compile-only Android constants for a synthetic JVM provider. */
public final class KeyProperties {
    public static final String KEY_ALGORITHM_AES = "AES";
    public static final int PURPOSE_ENCRYPT = 1, PURPOSE_DECRYPT = 2;
    public static final String BLOCK_MODE_GCM = "GCM", ENCRYPTION_PADDING_NONE = "NoPadding";
}
