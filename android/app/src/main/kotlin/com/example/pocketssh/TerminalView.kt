package com.example.pocketssh

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.text.InputType
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import android.widget.PopupMenu
import org.json.JSONObject

class TerminalView(context: Context) : View(context) {
    var snapshot = JSONObject(); set(value) { field = value; invalidate() }
    var input: (String,Boolean,Boolean) -> Unit = { _,_,_ -> }
    var resize: (Int,Int) -> Unit = { _,_ -> }
    var scroll: (Int) -> Unit = {}
    private var startY=0f
    private var dragging=false
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { typeface = Typeface.MONOSPACE; textSize = 14 * resources.displayMetrics.scaledDensity }
    private val cellWidth get() = paint.measureText("M")
    private val cellHeight get() = paint.fontSpacing
    private var composing = ""
    init {
        isFocusable = true; isFocusableInTouchMode = true
        setBackgroundColor(Color.rgb(18,21,28))
        setOnClickListener { requestFocus(); (context.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager).showSoftInput(this,InputMethodManager.SHOW_IMPLICIT) }
        setOnLongClickListener {
            PopupMenu(context,this).apply {
                menu.add("复制当前屏幕"); menu.add("粘贴")
                setOnMenuItemClickListener {
                    val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                    if (it.title == "复制当前屏幕") clipboard.setPrimaryClip(ClipData.newPlainText("Terminal",snapshot.optString("text")))
                    else clipboard.primaryClip?.getItemAt(0)?.coerceToText(context)?.toString()?.let { text -> input(text,false,true) }
                    true
                }; show()
            }; true
        }
    }
    override fun onTouchEvent(event:android.view.MotionEvent):Boolean {
        when(event.actionMasked) {
            android.view.MotionEvent.ACTION_DOWN -> { startY=event.y;dragging=false }
            android.view.MotionEvent.ACTION_MOVE -> {
                val lines=((event.y-startY)/cellHeight).toInt()
                if(lines!=0) { dragging=true;isPressed=false;cancelLongPress();startY=event.y;scroll(lines) }
            }
            android.view.MotionEvent.ACTION_UP -> if(dragging) { isPressed=false;return true }
        }
        return super.onTouchEvent(event)
    }
    override fun onSizeChanged(w:Int,h:Int,oldw:Int,oldh:Int) {
        resize((h/cellHeight).toInt().coerceIn(2,120),(w/cellWidth).toInt().coerceIn(10,300))
    }
    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val cells = snapshot.optJSONArray("cells")
        if (cells != null) for (i in 0 until cells.length()) {
            val cell = cells.getJSONArray(i); val x = cell.getInt(1)*cellWidth; val y = cell.getInt(0)*cellHeight
            val width = cellWidth * if (cell.optBoolean(7)) 2 else 1
            paint.color = Color.BLACK or cell.getInt(4); canvas.drawRect(x,y,x+width,y+cellHeight,paint)
            paint.color = Color.BLACK or cell.getInt(3); paint.isFakeBoldText = cell.optBoolean(5); paint.isUnderlineText = cell.optBoolean(6)
            canvas.drawText(cell.getString(2),x,y-paint.fontMetrics.ascent,paint)
        }
        paint.isFakeBoldText = false; paint.isUnderlineText = false
        val cursor = snapshot.optJSONArray("cursor")
        if (!snapshot.optBoolean("hideCursor") && cursor != null) {
            val x = cursor.getInt(1)*cellWidth; val y = cursor.getInt(0)*cellHeight
            paint.color = Color.rgb(120,230,190);paint.style = Paint.Style.STROKE
            canvas.drawRect(x,y,x+cellWidth,y+cellHeight,paint);paint.style = Paint.Style.FILL
            if (composing.isNotEmpty()) canvas.drawText(composing,x,y-paint.fontMetrics.ascent,paint)
        }
    }
    override fun onCheckIsTextEditor() = true
    override fun onCreateInputConnection(info: EditorInfo): InputConnection {
        info.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        info.imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_FULLSCREEN or EditorInfo.IME_ACTION_NONE
        return object: BaseInputConnection(this,true) {
            override fun commitText(text:CharSequence?,newCursorPosition:Int):Boolean { composing = "";text?.let { input(it.toString(),false,false) };invalidate();return true }
            override fun setComposingText(text:CharSequence?,newCursorPosition:Int):Boolean { composing = text?.toString() ?: "";invalidate();return true }
            override fun finishComposingText():Boolean { composing = "";invalidate();return true }
            override fun deleteSurroundingText(beforeLength:Int,afterLength:Int):Boolean { repeat(beforeLength.coerceIn(0,100)) { input("\u007f",false,false) };repeat(afterLength.coerceIn(0,100)) { input("delete",true,false) };return true }
            override fun sendKeyEvent(event:KeyEvent):Boolean { return if (event.action == KeyEvent.ACTION_DOWN) handleKey(event.keyCode,event) else true }
        }
    }
    private fun handleKey(code:Int,event:KeyEvent):Boolean {
        val special = mapOf(KeyEvent.KEYCODE_DPAD_UP to "up",KeyEvent.KEYCODE_DPAD_DOWN to "down",KeyEvent.KEYCODE_DPAD_LEFT to "left",KeyEvent.KEYCODE_DPAD_RIGHT to "right",KeyEvent.KEYCODE_MOVE_HOME to "home",KeyEvent.KEYCODE_MOVE_END to "end",KeyEvent.KEYCODE_FORWARD_DEL to "delete",KeyEvent.KEYCODE_PAGE_UP to "pageup",KeyEvent.KEYCODE_PAGE_DOWN to "pagedown")
        special[code]?.let { input(it,true,false);return true }
        val text = when(code) { KeyEvent.KEYCODE_ENTER -> "\r";KeyEvent.KEYCODE_DEL -> "\u007f";KeyEvent.KEYCODE_TAB -> "\t";KeyEvent.KEYCODE_ESCAPE -> "\u001b";else -> {
            val value = event.getUnicodeChar(event.metaState and KeyEvent.META_CTRL_MASK.inv() and KeyEvent.META_ALT_MASK.inv())
            if (value == 0) return false
            if (event.isCtrlPressed && value in 64..127) (value and 31).toChar().toString() else String(Character.toChars(value))
        }}
        input((if(event.isAltPressed) "\u001b" else "")+text,false,false);return true
    }
    override fun onKeyDown(code:Int,event:KeyEvent) = handleKey(code,event) || super.onKeyDown(code,event)
}
