// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

package app.bacchus.browser

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.view.WindowManager
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_STRONG
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Fingerprint (BIOMETRIC_STRONG) for the app lock and vault unlock
 * (PLAN.md 3.4, 3.6a), and FLAG_SECURE for screens that show secrets.
 *
 * For the vault, the vault's KEK is encrypted with a Keystore key that can
 * only be used right after a fingerprint match and is destroyed when a new
 * fingerprint is enrolled. Without that key, the file is useless.
 */
class Auth(private val activity: FragmentActivity) {
    private val file = File(activity.filesDir, "vault.bio")

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "available" -> result.success(
                BiometricManager.from(activity).canAuthenticate(BIOMETRIC_STRONG) == BiometricManager.BIOMETRIC_SUCCESS,
            )
            "authenticate" -> prompt(call.argument<String>("title") ?: "Unlock Bacchus", null, result) { _ -> true }
            "hasVaultKey" -> result.success(file.exists())
            "wrapVaultKey" -> {
                val kek = call.argument<String>("kek") ?: return result.error("bad_args", "kek", null)
                val cipher = try {
                    Cipher.getInstance(TRANSFORM).apply { init(Cipher.ENCRYPT_MODE, newKey()) }
                } catch (e: Exception) {
                    return result.error("keystore", e.message, null)
                }
                prompt("Use fingerprint for the vault", cipher, result) { c ->
                    val bytes = hexToBytes(kek)
                    val ct = c!!.doFinal(bytes)
                    bytes.fill(0)
                    file.writeBytes(c.iv + ct)
                    true
                }
            }
            "unwrapVaultKey" -> {
                if (!file.exists()) return result.success(null)
                val data = file.readBytes()
                val cipher = try {
                    Cipher.getInstance(TRANSFORM).apply {
                        init(Cipher.DECRYPT_MODE, existingKey(), GCMParameterSpec(128, data, 0, 12))
                    }
                } catch (e: KeyPermanentlyInvalidatedException) {
                    forget()
                    return result.error("invalidated", "fingerprints changed; unlock with the master password", null)
                } catch (e: Exception) {
                    return result.error("keystore", e.message, null)
                }
                prompt("Unlock the vault", cipher, result) { c ->
                    val plain = c!!.doFinal(data, 12, data.size - 12)
                    val hex = plain.joinToString("") { "%02x".format(it) }
                    plain.fill(0)
                    hex
                }
            }
            "forgetVaultKey" -> { forget(); result.success(null) }
            "isSecure" -> result.success(
                (activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0,
            )
            "setSecure" -> {
                if (call.argument<Boolean>("on") == true) {
                    activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                } else {
                    activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun forget() {
        file.delete()
        runCatching { KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.deleteEntry(ALIAS) }
    }

    private fun newKey(): SecretKey {
        runCatching { KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.deleteEntry(ALIAS) }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setUserAuthenticationRequired(true)
                .setInvalidatedByBiometricEnrollment(true)
                .build(),
        )
        return gen.generateKey()
    }

    private fun existingKey(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        return (ks.getEntry(ALIAS, null) as KeyStore.SecretKeyEntry).secretKey
    }

    private fun prompt(
        title: String,
        cipher: Cipher?,
        result: MethodChannel.Result,
        onSuccess: (Cipher?) -> Any?,
    ) {
        var done = false
        val callback = object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(r: BiometricPrompt.AuthenticationResult) {
                if (done) return
                done = true
                try {
                    result.success(onSuccess(r.cryptoObject?.cipher))
                } catch (e: Exception) {
                    result.error("crypto", e.message, null)
                }
            }

            override fun onAuthenticationError(code: Int, msg: CharSequence) {
                if (done) return
                done = true
                if (code == BiometricPrompt.ERROR_NEGATIVE_BUTTON || code == BiometricPrompt.ERROR_USER_CANCELED ||
                    code == BiometricPrompt.ERROR_CANCELED
                ) {
                    result.success(null)
                } else {
                    result.error("biometric_$code", msg.toString(), null)
                }
            }
        }
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle(title)
            .setNegativeButtonText("Use PIN or password")
            .setAllowedAuthenticators(BIOMETRIC_STRONG)
            .build()
        val p = BiometricPrompt(activity, ContextCompat.getMainExecutor(activity), callback)
        if (cipher != null) p.authenticate(info, BiometricPrompt.CryptoObject(cipher)) else p.authenticate(info)
    }

    companion object {
        private const val ALIAS = "bacchus_vault_bio_v1"
        private const val TRANSFORM = "AES/GCM/NoPadding"

        fun hexToBytes(h: String): ByteArray = ByteArray(h.length / 2) { i ->
            h.substring(i * 2, i * 2 + 2).toInt(16).toByte()
        }
    }
}
