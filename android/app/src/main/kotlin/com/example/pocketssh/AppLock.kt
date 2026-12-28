package com.example.pocketssh

import android.app.Activity
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import org.json.JSONObject
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey

/** Local authentication only. This record never enters the workspace or sync payload. */
internal class AppLock(private val vault: Vault) {
    private val account = "app-lock.v1"
    private val alias = "pocketssh.unlock.v1"
    private var signal: CancellationSignal? = null
    private var record = vault.read(account)?.let { JSONObject(it) }

    init {
        if (record?.has("verifier") == true && vault.unifiedPassword().isNotEmpty()) {
            save(JSONObject().put("biometric", biometric))
        }
    }

    val needsMigration get() = record?.has("verifier") == true
    val enabled get() = record != null && record?.optBoolean("disabled") != true
    val biometric get() = enabled && record?.optBoolean("biometric") == true

    fun canChangeLocally(): Boolean = runCatching {
        when (vault.read("sync-provider.v1")) {
            "none" -> true
            null -> vault.read("autosync.v1") == null && vault.read("onedrive-auto.v1") == null
            else -> false
        }
    }.getOrDefault(false)

    fun matches(candidate: CharSequence): Boolean {
        val password = vault.unifiedPassword()
        return password.isNotEmpty() && password.contentEquals(candidate)
    }

    fun unlock(candidate: CharArray): Boolean {
        val password = vault.unifiedPassword()
        if (password.isNotEmpty()) return password.contentEquals(java.nio.CharBuffer.wrap(candidate))

        // Upgrade a standalone app lock only after the previous password authenticates.
        val verifier = record?.optString("verifier").orEmpty()
        if (verifier.isEmpty()) return false
        val entered = String(candidate)
        val request = JSONObject().put("op", "vault_decrypt").put("password", entered).put("bytes", verifier)
        if (runCatching { MainActivity.invokeCore(request) }.isFailure) return false
        enable(entered, false)
        return true
    }

    fun enable(newPassword: String?, changing: Boolean) {
        val existing = vault.unifiedPassword()
        if (changing) check(canChangeLocally() && existing.isNotEmpty())
        else check(existing.isEmpty() == (newPassword != null))
        val next = JSONObject().put("biometric", biometric)
        val updates = mutableMapOf(account to next.toString())
        if (newPassword != null) updates["sync-password.v1"] = newPassword
        vault.writeAll(updates)
        record = next
    }

    private fun save(next: JSONObject) {
        vault.write(account, next.toString())
        record = next
        if (!biometric) runCatching { keyStore().deleteEntry(alias) }
    }

    fun disable() = save(JSONObject().put("disabled", true))

    fun setBiometric(enabled: Boolean) {
        check(this.enabled)
        save(JSONObject(requireNotNull(record).toString()).put("biometric", enabled))
    }

    private fun keyStore() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    private fun biometricCipher(enroll: Boolean): Cipher {
        val key = if (enroll) {
            val builder = KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setUserAuthenticationRequired(true)
                .setInvalidatedByBiometricEnrollment(true)
            if (Build.VERSION.SDK_INT >= 30) {
                builder.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
            }
            KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
                init(builder.build())
                generateKey()
            }
        } else keyStore().getKey(alias, null) as SecretKey
        return Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key) }
    }

    fun cancel() {
        val current = signal
        signal = null
        current?.cancel()
    }

    fun authenticate(activity: Activity, enroll: Boolean, done: (Boolean) -> Unit) {
        if (Build.VERSION.SDK_INT < 28) return done(false)
        cancel()
        val attempt = CancellationSignal()
        signal = attempt
        fun complete(success: Boolean) {
            if (signal !== attempt) return
            signal = null
            done(success)
        }
        try {
            val cipher = biometricCipher(enroll)
            val prompt = BiometricPrompt.Builder(activity)
                .setTitle(L(if (enroll) "启用生物识别" else "解锁 PocketSSH"))
                .setNegativeButton(L("取消"), activity.mainExecutor) { _, _ -> complete(false) }
                .build()
            prompt.authenticate(BiometricPrompt.CryptoObject(cipher), attempt, activity.mainExecutor,
                object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationError(code: Int, message: CharSequence) = complete(false)
                    override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                        if (signal !== attempt) return
                        val authorized = runCatching {
                            check(result.cryptoObject?.cipher === cipher)
                            cipher.doFinal(ByteArray(16))
                        }.isSuccess
                        complete(authorized)
                    }
                })
        } catch (_: Exception) { complete(false) }
    }
}
