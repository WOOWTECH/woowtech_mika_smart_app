package com.wangzan101.mika.settings;

import android.security.keystore.KeyGenParameterSpec;
import java.io.InputStream;
import java.io.OutputStream;
import java.security.Key;
import java.security.KeyStore;
import java.security.KeyStoreException;
import java.security.KeyStoreSpi;
import java.security.Provider;
import java.security.SecureRandom;
import java.security.UnrecoverableKeyException;
import java.security.cert.Certificate;
import java.security.spec.AlgorithmParameterSpec;
import java.util.Collections;
import java.util.Date;
import java.util.Enumeration;
import java.util.HashMap;
import java.util.Map;
import javax.crypto.KeyGeneratorSpi;
import javax.crypto.SecretKey;
import javax.crypto.spec.SecretKeySpec;

/** In-memory test provider: never accesses the host's real keys or Android Keystore. */
public final class SyntheticAndroidKeyStore extends Provider {
    public static final int UNREADABLE = 2, WRONG_TYPE = 3, THROWS = 4;
    private static final Map<String, Key> keys = new HashMap<>();
    private static final Map<String, Integer> modes = new HashMap<>();
    public static int generations;
    public SyntheticAndroidKeyStore() {
        super("AndroidKeyStore", "1.0", "synthetic fixture only");
        put("KeyStore.AndroidKeyStore", Store.class.getName());
        put("KeyGenerator.AES", Generator.class.getName());
    }
    public static void reset() { keys.clear(); modes.clear(); generations = 0; }
    public static void mode(String alias, int mode) { modes.put(alias, mode); }
    public static void remove(String alias) { keys.remove(alias); modes.remove(alias); }

    public static final class Store extends KeyStoreSpi {
        @Override public Key engineGetKey(String alias, char[] password) throws UnrecoverableKeyException {
            int mode = modes.getOrDefault(alias, 0);
            if (mode == THROWS) throw new UnrecoverableKeyException("synthetic unavailable");
            if (mode == UNREADABLE) return null;
            if (mode == WRONG_TYPE) return new Key() {
                public String getAlgorithm() { return "synthetic"; }
                public String getFormat() { return "synthetic"; }
                public byte[] getEncoded() { return new byte[0]; }
            };
            return keys.get(alias);
        }
        @Override public boolean engineContainsAlias(String alias) { return keys.containsKey(alias) || modes.containsKey(alias); }
        @Override public void engineLoad(InputStream input, char[] password) { }
        @Override public void engineStore(OutputStream output, char[] password) { }
        @Override public Enumeration<String> engineAliases() { return Collections.enumeration(keys.keySet()); }
        @Override public int engineSize() { return keys.size() + modes.size(); }
        @Override public boolean engineIsKeyEntry(String alias) { return engineContainsAlias(alias); }
        @Override public boolean engineIsCertificateEntry(String alias) { return false; }
        @Override public Date engineGetCreationDate(String alias) { return null; }
        @Override public Certificate engineGetCertificate(String alias) { return null; }
        @Override public Certificate[] engineGetCertificateChain(String alias) { return null; }
        @Override public String engineGetCertificateAlias(Certificate cert) { return null; }
        @Override public void engineDeleteEntry(String alias) throws KeyStoreException { throw new KeyStoreException("not supported"); }
        @Override public void engineSetCertificateEntry(String alias, Certificate cert) throws KeyStoreException { throw new KeyStoreException("not supported"); }
        @Override public void engineSetKeyEntry(String alias, Key key, char[] password, Certificate[] chain) throws KeyStoreException { throw new KeyStoreException("not supported"); }
        @Override public void engineSetKeyEntry(String alias, byte[] key, Certificate[] chain) throws KeyStoreException { throw new KeyStoreException("not supported"); }
    }

    public static final class Generator extends KeyGeneratorSpi {
        private String alias;
        @Override protected void engineInit(SecureRandom random) { throw new IllegalArgumentException("synthetic spec required"); }
        @Override protected void engineInit(int size, SecureRandom random) { throw new IllegalArgumentException("synthetic spec required"); }
        @Override protected void engineInit(AlgorithmParameterSpec spec, SecureRandom random) {
            alias = ((KeyGenParameterSpec) spec).alias;
        }
        @Override protected SecretKey engineGenerateKey() {
            SecretKey key = new SecretKeySpec(new byte[32], "AES");
            keys.put(alias, key); modes.remove(alias); generations++;
            return key;
        }
    }
}
