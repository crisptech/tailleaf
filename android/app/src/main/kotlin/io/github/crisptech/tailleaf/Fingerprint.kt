package io.github.crisptech.tailleaf

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.hardware.fingerprint.FingerprintManager
import android.os.Build
import android.os.CancellationSignal
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import androidx.annotation.RequiresApi
import java.security.GeneralSecurityException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Keeps the key of encrypted notes behind a fingerprint.
 *
 * What is kept is encrypted with a second key, which never leaves the Keystore of
 * Android and works once for each accepted fingerprint. So the question itself
 * protects nothing that could be skipped: without it there is no key. A new
 * fingerprint on the phone makes the second key useless.
 */
object Fingerprint {
    private const val STORE = "AndroidKeyStore"

    /** Different notes have different keys. */
    private fun alias(name: String) = "tailleaf-$name"

    private const val NONCE = 12

    /** Why there is no answer. Dart knows these words. */
    const val CANCELLED = "cancelled"
    const val BLOCKED = "blocked"
    const val GONE = "gone"
    const val FAILED = "failed"

    /** Bytes, or null and one of the words above. */
    fun interface Answer {
        fun give(bytes: ByteArray?, why: String?)
    }

    private var question: CancellationSignal? = null

    /** The phone can do it and knows a fingerprint. */
    @SuppressLint("MissingPermission")
    fun isReady(context: Context): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            return context.getSystemService(BiometricManager::class.java)
                ?.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) ==
                BiometricManager.BIOMETRIC_SUCCESS
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return false
        @Suppress("DEPRECATION")
        val reader = context.getSystemService(FingerprintManager::class.java) ?: return false
        @Suppress("DEPRECATION")
        return reader.isHardwareDetected && reader.hasEnrolledFingerprints()
    }

    /** Asks for a finger and gives [secret] back encrypted, with a new key. */
    fun keep(activity: Activity, name: String, secret: ByteArray, answer: Answer) =
        ask(activity, name, "Unlock with fingerprint", "Cancel", answer, { it.iv + it.doFinal(secret) }) {
            forget(name)
            val make = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE)
            val use = KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            make.init(
                KeyGenParameterSpec.Builder(alias(name), use)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .setUserAuthenticationRequired(true)
                    .setInvalidatedByBiometricEnrollment(true)
                    .apply {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
                        }
                    }
                    .build(),
            )
            cipher().apply { init(Cipher.ENCRYPT_MODE, make.generateKey()) }
        }

    /** Asks for a finger and gives back what [keep] was given. */
    fun open(activity: Activity, name: String, kept: ByteArray, answer: Answer) =
        ask(activity, name, "Unlock your notes", "Use passphrase", answer, { it.doFinal(kept, NONCE, kept.size - NONCE) }) {
            val key = store().getKey(alias(name), null) as SecretKey?
                ?: throw KeyPermanentlyInvalidatedException()
            cipher().apply { init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, kept, 0, NONCE)) }
        }

    fun forget(name: String) {
        try {
            store().deleteEntry(alias(name))
        } catch (_: GeneralSecurityException) {
            // Without what was kept it opens nothing.
        }
    }

    /** Takes the question away, for example because the notes were opened otherwise. */
    fun cancel() {
        question?.cancel()
        question = null
    }

    private fun store() = KeyStore.getInstance(STORE).apply { load(null) }

    private fun cipher() = Cipher.getInstance("AES/GCM/NoPadding")

    private fun ask(
        activity: Activity, name: String, title: String, button: String, answer: Answer,
        work: (Cipher) -> ByteArray,
        prepare: () -> Cipher,
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return answer.give(null, FAILED)
        val cipher = try {
            prepare()
        } catch (_: KeyPermanentlyInvalidatedException) {
            forget(name)
            return answer.give(null, GONE)
        } catch (_: GeneralSecurityException) {
            return answer.give(null, FAILED)
        } catch (_: RuntimeException) {
            // How some phones say that the Keystore did not work, or that the last
            // fingerprint was removed.
            return answer.give(null, FAILED)
        }
        show(activity, title, button, cipher, answer, work)
    }

    @RequiresApi(Build.VERSION_CODES.P)
    private fun show(
        activity: Activity, title: String, button: String, cipher: Cipher, answer: Answer,
        work: (Cipher) -> ByteArray,
    ) {
        cancel()
        val signal = CancellationSignal().also { question = it }
        var answered = false
        fun give(result: ByteArray?, why: String?) {
            if (answered) return
            answered = true
            if (question === signal) question = null
            answer.give(result, why)
        }
        val prompt = BiometricPrompt.Builder(activity)
            .setTitle(title)
            .setNegativeButton(button, activity.mainExecutor) { _, _ -> give(null, CANCELLED) }
            .apply {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) setConfirmationRequired(false)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
                }
            }
            .build()
        prompt.authenticate(
            BiometricPrompt.CryptoObject(cipher), signal, activity.mainExecutor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    try {
                        give(result.cryptoObject?.cipher?.let(work), FAILED)
                    } catch (_: GeneralSecurityException) {
                        give(null, FAILED)
                    }
                }

                override fun onAuthenticationError(code: Int, message: CharSequence?) = give(
                    null,
                    when (code) {
                        BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT,
                        BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT -> BLOCKED
                        BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS -> GONE
                        BiometricPrompt.BIOMETRIC_ERROR_CANCELED,
                        BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED,
                        BiometricPrompt.BIOMETRIC_ERROR_TIMEOUT -> CANCELLED
                        else -> FAILED
                    },
                )
            },
        )
    }
}
