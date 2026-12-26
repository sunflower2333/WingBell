package life.kancy.wingbell

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.io.IOException
import java.math.BigInteger
import java.security.Key
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.SecureRandom
import java.util.Calendar
import java.util.Locale
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec
import javax.security.auth.x500.X500Principal

private const val KEYSTORE = "AndroidKeyStore"
private const val PREFIX = "VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg_"
private const val WRAPPED_KEY = "VGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK"
private const val IV_SIZE = 16

/**
 * Reads and writes the store of the 0.1.5 client, flutter_secure_storage with its default options.
 * An RSA key in the Android keystore wraps an AES key, which encrypts each value as IV + AES-CBC.
 * Changing a name or cipher here unpairs every existing install.
 */
internal class SecureStore(private val context: Context) {
    private val values by lazy { preferences("FlutterSecureStorage") }
    private val keys by lazy { preferences("FlutterSecureKeyStorage") }
    private val alias = "${context.packageName}.FlutterSecureStoragePluginKey"
    private val random = SecureRandom()
    private var secret: Key? = null

    private fun preferences(name: String) = context.getSharedPreferences(name, Context.MODE_PRIVATE)

    /** Returns null for a missing value and throws for one that cannot be decrypted. */
    @Synchronized
    fun read(name: String): String? {
        val data = Base64.decode(values.getString(PREFIX + name, null) ?: return null, Base64.DEFAULT)
        val key = secret ?: checkNotNull(savedKey()) { "No storage key" }.also { secret = it }
        return aes(Cipher.DECRYPT_MODE, key, data.copyOf(IV_SIZE))
            .doFinal(data, IV_SIZE, data.size - IV_SIZE).decodeToString()
    }

    /** Returns once the value is on disk. */
    @Synchronized
    fun write(name: String, value: String) {
        // Replace an unreadable key only here, so a failed read never destroys the saved session.
        val key = secret ?: (runCatching { savedKey() }.getOrNull() ?: newKey()).also { secret = it }
        val iv = ByteArray(IV_SIZE).also(random::nextBytes)
        val data = iv + aes(Cipher.ENCRYPT_MODE, key, iv).doFinal(value.encodeToByteArray())
        values.save(PREFIX + name, data)
    }

    private fun SharedPreferences.save(name: String, data: ByteArray) {
        if (!edit().putString(name, Base64.encodeToString(data, Base64.DEFAULT)).commit()) throw IOException("Cannot save $name")
    }

    private fun aes(mode: Int, key: Key, iv: ByteArray) =
        Cipher.getInstance("AES/CBC/PKCS7Padding").apply { init(mode, key, IvParameterSpec(iv)) }

    private fun rsa() = Cipher.getInstance("RSA/ECB/PKCS1Padding", "AndroidKeyStoreBCWorkaround")

    private fun keystore() = KeyStore.getInstance(KEYSTORE).apply { load(null) }

    private fun savedKey(): Key? {
        val wrapped = keys.getString(WRAPPED_KEY, null) ?: return null
        val private = checkNotNull(keystore().getKey(alias, null)) { "No keystore key" }
        return rsa().apply { init(Cipher.UNWRAP_MODE, private) }
            .unwrap(Base64.decode(wrapped, Base64.DEFAULT), "AES", Cipher.SECRET_KEY)
    }

    private fun newKey(): Key {
        if (keystore().getKey(alias, null) == null) createKeyPair()
        val key = SecretKeySpec(ByteArray(16).also(random::nextBytes), "AES")
        val public = keystore().getCertificate(alias).publicKey
        keys.save(WRAPPED_KEY, rsa().apply { init(Cipher.WRAP_MODE, public) }.wrap(key))
        return key
    }

    private fun createKeyPair() {
        val start = Calendar.getInstance()
        val end = Calendar.getInstance().apply { add(Calendar.YEAR, 25) }
        val spec = KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_DECRYPT or KeyProperties.PURPOSE_ENCRYPT)
            .setCertificateSubject(X500Principal("CN=$alias"))
            .setDigests(KeyProperties.DIGEST_SHA256)
            .setBlockModes(KeyProperties.BLOCK_MODE_ECB)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_RSA_PKCS1)
            .setCertificateSerialNumber(BigInteger.ONE)
            .setCertificateNotBefore(start.time)
            .setCertificateNotAfter(end.time)
            .build()
        // Older keystores cannot parse certificate dates written with non-Latin digits.
        val locale = Locale.getDefault()
        try {
            Locale.setDefault(Locale.ENGLISH)
            KeyPairGenerator.getInstance("RSA", KEYSTORE).apply { initialize(spec) }.generateKeyPair()
        } finally {
            Locale.setDefault(locale)
        }
    }
}
