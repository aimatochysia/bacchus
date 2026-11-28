// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.security.KeyStore
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * The key for the encrypted history/bookmarks/settings store (PLAN.md 3.7).
 *
 * A random 256-bit data key is generated once and kept on disk only wrapped
 * (AES-GCM) by a non-exportable Android Keystore key, so the store can't be
 * read off the device or out of a backup. The Rust core does the actual
 * encryption with the unwrapped data key.
 */
object DeviceKeys {
    private const val ALIAS = "bacchus_store_wrap_v1"
    private const val FILE = "store.key"

    private fun wrappingKey(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getEntry(ALIAS, null) as? KeyStore.SecretKeyEntry)?.let { return it.secretKey }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return gen.generateKey()
    }

    /** Returns the store data key, creating and wrapping it on first use. */
    fun storeKey(context: Context): ByteArray {
        val file = File(context.filesDir, FILE)
        val key = wrappingKey()
        if (file.exists()) {
            val bytes = file.readBytes()
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, bytes, 0, 12))
            return cipher.doFinal(bytes, 12, bytes.size - 12)
        }
        val data = ByteArray(32).also { SecureRandom().nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        val tmp = File(context.filesDir, "$FILE.tmp")
        tmp.writeBytes(cipher.iv + cipher.doFinal(data))
        tmp.renameTo(file)
        return data
    }

    /** Forgets the data key (used when the store itself is wiped). */
    fun forgetStoreKey(context: Context) {
        File(context.filesDir, FILE).delete()
    }
}
