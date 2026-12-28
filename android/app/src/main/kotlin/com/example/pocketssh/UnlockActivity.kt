package com.example.pocketssh

import android.app.Activity
import android.graphics.Typeface
import android.os.Bundle
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.widget.*
import java.util.concurrent.Executors

internal fun EditText.secretChars() = CharArray(length()).also { text.getChars(0, length(), it, 0) }

internal class UnlockActivity : Activity() {
    private val worker = Executors.newSingleThreadExecutor()
    private var lock: AppLock? = null
    private var generation = 0
    private var active = false
    private lateinit var password: EditText
    private lateinit var unlock: Button
    private lateinit var message: TextView
    private lateinit var biometric: Button

    override fun onCreate(state: Bundle?) {
        val prefs = getSharedPreferences("appearance", MODE_PRIVATE)
        val light = prefs.getString("appearance", "dark") == "light"
        setTheme(if (light) R.style.PocketSSHLightTheme else R.style.PocketSSHTheme)
        super.onCreate(state)
        Localization.language = prefs.getString("language", "system") ?: "system"
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        if (android.os.Build.VERSION.SDK_INT >= 33) {
            onBackInvokedDispatcher.registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT) {
                moveTaskToBack(true)
            }
        }
        lock = runCatching { AppLock(Vault(this)) }.getOrNull()
        fun dp(n: Int) = (n * resources.displayMetrics.density).toInt()
        val body = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(28), dp(48), dp(28), dp(48))
        }
        body.addView(ImageView(this).apply { setImageResource(R.drawable.ic_lock) }, dp(40), dp(40))
        body.addView(TextView(this).apply {
            text = L("解锁 PocketSSH")
            textSize = 23f
            setTypeface(null, Typeface.BOLD)
            setPadding(0, dp(16), 0, dp(24))
        })
        password = EditText(this).apply {
            isSingleLine = true
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            hint = L("统一加密密码")
            isSaveEnabled = false
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
            imeOptions = EditorInfo.IME_ACTION_DONE or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            setOnEditorActionListener { _, action, _ ->
                if (action == EditorInfo.IME_ACTION_DONE) submit()
                action == EditorInfo.IME_ACTION_DONE
            }
        }
        body.addView(password, -1, -2)
        message = TextView(this).apply {
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            setPadding(0, dp(8), 0, dp(12))
        }
        body.addView(message)
        unlock = Button(this).apply {
            text = L("解锁")
            setOnClickListener { submit() }
        }
        body.addView(unlock, -1, dp(52))
        biometric = Button(this, null, android.R.attr.borderlessButtonStyle).apply {
            text = L("生物识别解锁")
            isAllCaps = false
            visibility = if (lock?.biometric == true && lock?.needsMigration == false) View.VISIBLE else View.GONE
            setOnClickListener { identify() }
        }
        body.addView(biometric, -1, dp(52))
        if (lock?.needsMigration == true) {
            message.text = L("请先输入原应用主密码，验证后将用它作为统一加密密码。")
        }
        if (lock?.enabled != true) {
            message.text = L("安全存储读取失败，请重试")
            unlock.isEnabled = false
        }
        val centered = LinearLayout(this).apply {
            gravity = Gravity.CENTER
            addView(body, LinearLayout.LayoutParams(minOf(resources.displayMetrics.widthPixels, dp(440)), -2))
        }
        setContentView(ScrollView(this).apply { isFillViewport = true; addView(centered) })
    }

    private fun identify() {
        if (!active || !unlock.isEnabled) return
        lock?.authenticate(this, false) { success ->
            if (success) accept() else message.text = L("请使用统一加密密码解锁")
        }
    }

    private fun submit() {
        val gate = lock ?: return
        if (!active || !unlock.isEnabled || password.text.isEmpty()) return
        gate.cancel()
        val attempt = ++generation
        val candidate = password.secretChars()
        password.text.clear()
        unlock.isEnabled = false
        worker.execute {
            val valid = try { runCatching { gate.unlock(candidate) }.getOrDefault(false) }
                finally { candidate.fill(0.toChar()) }
            runOnUiThread {
                if (active && attempt == generation) {
                    unlock.isEnabled = true
                    if (valid) accept() else message.text = L("统一加密密码不正确")
                }
            }
        }
    }

    private fun accept() {
        if (!active || isFinishing) return
        setResult(RESULT_OK)
        finish()
    }

    override fun onStart() {
        super.onStart()
        active = true
        if (lock?.biometric == true && lock?.needsMigration == false) biometric.post { identify() }
    }

    override fun onStop() {
        active = false
        generation++
        lock?.cancel()
        password.text.clear()
        unlock.isEnabled = lock?.enabled == true
        super.onStop()
    }

    @Deprecated("Legacy back dispatch")
    override fun onBackPressed() { moveTaskToBack(true) }

    override fun onDestroy() {
        worker.shutdown()
        super.onDestroy()
    }
}
