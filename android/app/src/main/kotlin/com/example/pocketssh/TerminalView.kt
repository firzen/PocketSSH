package com.example.pocketssh

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.text.InputType
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.ScaleGestureDetector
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
    private var scalingGesture=false
    private var lastRows=0
    private var lastCols=0
    var fontSizeChanged: (Float) -> Unit = {}
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = TerminalFonts.face(context,TerminalFonts.DEFAULT)
        val fontSp = if (resources.configuration.smallestScreenWidthDp < 600) 11f else 14f
        textSize = android.util.TypedValue.applyDimension(android.util.TypedValue.COMPLEX_UNIT_SP,fontSp,resources.displayMetrics)
    }
    var fontSizeSp = if (resources.configuration.smallestScreenWidthDp < 600) 11f else 14f
        set(value) {
            if(!value.isFinite()) return
            val next=value.coerceIn(7f,28f)
            if(next==field) return
            field=next
            paint.textSize=android.util.TypedValue.applyDimension(android.util.TypedValue.COMPLEX_UNIT_SP,next,resources.displayMetrics)
            updateTerminalSize(width,height);invalidate();fontSizeChanged(next)
        }
    private var regularTypeface=TerminalFonts.face(context,TerminalFonts.DEFAULT)
    private var boldTypeface=TerminalFonts.face(context,TerminalFonts.DEFAULT,true)
    private var themeBackground=0x121920
    private var themeForeground=0xe5e5e5
    fun configureStyle(family:String,light:Boolean=false) {
        themeBackground=if(light) 0xfafbf7 else 0x121920
        themeForeground=if(light) 0x202326 else 0xe5e5e5
        regularTypeface=TerminalFonts.face(context,family)
        boldTypeface=TerminalFonts.face(context,family,true)
        paint.typeface=regularTypeface
        setBackgroundColor(Color.BLACK or themeBackground);updateTerminalSize(width,height);invalidate()
    }
    private fun themedColor(value:Int) = Color.BLACK or when(value) { 0x12151c -> themeBackground;0xe5e5e5 -> themeForeground;else -> value }
    private val scaleDetector=ScaleGestureDetector(context,object:ScaleGestureDetector.SimpleOnScaleGestureListener() {
        override fun onScale(detector:ScaleGestureDetector):Boolean {
            fontSizeSp *= detector.scaleFactor
            return true
        }
    }).apply { isQuickScaleEnabled=false }
    // Grid metrics must not depend on the bold/underline state of the last cell.
    private val metricsPaint = Paint(paint)
    private var cellWidth = metricsPaint.measureText("M")
    private var cellHeight = metricsPaint.fontSpacing
    private fun updateGridMetrics() {
        metricsPaint.set(paint)
        metricsPaint.typeface=regularTypeface
        metricsPaint.isFakeBoldText=false
        metricsPaint.isUnderlineText=false
        cellWidth=metricsPaint.measureText("M")
        cellHeight=metricsPaint.fontSpacing
    }
    private var composing = ""
    init {
        isFocusable = true; isFocusableInTouchMode = true
        setBackgroundColor(Color.rgb(17,20,24))
        setOnClickListener { requestFocus(); (context.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager).showSoftInput(this,InputMethodManager.SHOW_IMPLICIT) }
        setOnLongClickListener {
            PopupMenu(context,this).apply {
                menu.add(L("复制当前屏幕")); menu.add(L("粘贴"))
                setOnMenuItemClickListener {
                    val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                    if (it.title == L("复制当前屏幕")) clipboard.setPrimaryClip(ClipData.newPlainText("Terminal",snapshot.optString("text")))
                    else clipboard.primaryClip?.getItemAt(0)?.coerceToText(context)?.toString()?.let { text -> input(text,false,true) }
                    true
                }; show()
            }; true
        }
    }
    override fun performClick():Boolean = super.performClick()
    private fun cancelTouch(event:MotionEvent) {
        val cancel=MotionEvent.obtain(event)
        cancel.action=MotionEvent.ACTION_CANCEL
        super.onTouchEvent(cancel);cancel.recycle();isPressed=false;cancelLongPress()
    }
    override fun onTouchEvent(event:MotionEvent):Boolean {
        if(event.actionMasked==MotionEvent.ACTION_DOWN) {
            startY=event.y;dragging=false;scalingGesture=false
        }
        scaleDetector.onTouchEvent(event)
        if(event.pointerCount>1 && !scalingGesture) {
            scalingGesture=true;cancelTouch(event)
            parent?.requestDisallowInterceptTouchEvent(true)
        }
        // Consume through the last finger lifting, so zoom cannot scroll or open the keyboard.
        if(scalingGesture) {
            if(event.actionMasked==MotionEvent.ACTION_UP || event.actionMasked==MotionEvent.ACTION_CANCEL) parent?.requestDisallowInterceptTouchEvent(false)
            return true
        }
        when(event.actionMasked) {
            MotionEvent.ACTION_MOVE -> {
                val lines=((event.y-startY)/cellHeight).toInt()
                if(lines!=0) {
                    if(!dragging) cancelTouch(event)
                    dragging=true;startY=event.y;scroll(lines)
                }
                if(dragging) return true
            }
            MotionEvent.ACTION_UP,MotionEvent.ACTION_CANCEL -> if(dragging) return true
        }
        return super.onTouchEvent(event)
    }
    private fun updateTerminalSize(w:Int,h:Int) {
        updateGridMetrics()
        if(w<=0 || h<=0) return
        val rows=(h/cellHeight).toInt().coerceIn(2,120)
        val cols=(w/cellWidth).toInt().coerceIn(10,300)
        if(rows!=lastRows || cols!=lastCols) { lastRows=rows;lastCols=cols;resize(rows,cols) }
    }
    override fun onSizeChanged(w:Int,h:Int,oldw:Int,oldh:Int) {
        updateTerminalSize(w,h)
    }
    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val cells = snapshot.optJSONArray("cells")
        if (cells != null) for (i in 0 until cells.length()) {
            val cell = cells.getJSONArray(i); val x = cell.getInt(1)*cellWidth; val y = cell.getInt(0)*cellHeight
            val width = cellWidth * if (cell.optBoolean(7)) 2 else 1
            paint.color = themedColor(cell.getInt(4)); canvas.drawRect(x,y,x+width,y+cellHeight,paint)
            paint.color = themedColor(cell.getInt(3)); paint.typeface=if(cell.optBoolean(5)) boldTypeface else regularTypeface
            paint.isFakeBoldText = false; paint.isUnderlineText = cell.optBoolean(6)
            canvas.drawText(cell.getString(2),x,y-metricsPaint.fontMetrics.ascent,paint)
        }
        paint.typeface=regularTypeface;paint.isFakeBoldText = false; paint.isUnderlineText = false
        val cursor = snapshot.optJSONArray("cursor")
        if (!snapshot.optBoolean("hideCursor") && cursor != null) {
            val x = cursor.getInt(1)*cellWidth; val y = cursor.getInt(0)*cellHeight
            paint.color = Color.BLACK or (if(themeBackground==0xfafbf7) 0x4d7d2d else 0x78d9b8);paint.style = Paint.Style.STROKE
            canvas.drawRect(x,y,x+cellWidth,y+cellHeight,paint);paint.style = Paint.Style.FILL
            if (composing.isNotEmpty()) canvas.drawText(composing,x,y-metricsPaint.fontMetrics.ascent,paint)
        }
    }
    override fun onCheckIsTextEditor() = true
    override fun onCreateInputConnection(info: EditorInfo): InputConnection {
        info.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS or InputType.TYPE_TEXT_FLAG_MULTI_LINE
        info.imeOptions = EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING or EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_FULLSCREEN or EditorInfo.IME_ACTION_NONE
        return object: BaseInputConnection(this,true) {
            // Some keyboards commit each Latin letter and then commit the whole
            // candidate again when the user confirms it with a space.
            private val committedLetters = StringBuilder()

            override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean {
                val value = text?.toString().orEmpty()
                val word = value.trimEnd(' ')
                val repeatedCandidate = composing.isEmpty() && word.length > 1 &&
                    word == committedLetters.toString()
                composing = ""
                val outgoing = if (repeatedCandidate) value.substring(word.length) else value
                if (outgoing.isNotEmpty()) input(outgoing, false, false)
                if (value.length == 1 && value[0] in 'a'..'z' && committedLetters.length < 64) {
                    committedLetters.append(value)
                } else {
                    committedLetters.clear()
                }
                invalidate()
                return true
            }

            override fun setComposingText(text: CharSequence?, newCursorPosition: Int): Boolean {
                committedLetters.clear()
                composing = text?.toString().orEmpty()
                invalidate()
                return true
            }
            override fun finishComposingText():Boolean { composing = "";invalidate();return true }
            override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean =
                deleteBeforeCursor(beforeLength, afterLength, false)

            override fun deleteSurroundingTextInCodePoints(beforeLength: Int, afterLength: Int): Boolean =
                deleteBeforeCursor(beforeLength, afterLength, true)

            private fun deleteBeforeCursor(beforeLength: Int, afterLength: Int, codePoints: Boolean): Boolean {
                if (beforeLength < 0 || afterLength < 0) return false
                committedLetters.clear()
                val pending = composing
                val length = if (codePoints) pending.codePointCount(0, pending.length) else pending.length
                val removed = beforeLength.coerceAtMost(length)
                val end = if (codePoints) pending.offsetByCodePoints(pending.length, -removed)
                    else pending.length - removed
                composing = pending.substring(0, end)
                if (removed > 0) invalidate()
                repeat((beforeLength - removed).coerceAtMost(100)) { input("\u007f", false, false) }
                if (composing.isEmpty()) {
                    repeat(afterLength.coerceAtMost(100)) { input("delete", true, false) }
                }
                return true
            }
            override fun sendKeyEvent(event: KeyEvent): Boolean {
                if (event.action != KeyEvent.ACTION_DOWN) return true
                committedLetters.clear()
                return handleKey(event.keyCode, event)
            }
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
