package com.example.pocketssh

import android.content.Context
import android.graphics.Typeface

/** Same bundled CJK/Latin family on every device; separate real bold face. */
object TerminalFonts {
    const val DEFAULT="noto-cjk-mono"
    private var regular:Typeface?=null
    private var bold:Typeface?=null
    @Synchronized fun face(context:Context,family:String,boldFace:Boolean=false):Typeface {
        if(family=="system-monospace") return Typeface.create(Typeface.MONOSPACE,if(boldFace) Typeface.BOLD else Typeface.NORMAL)
        // Legacy system/serif defaults migrate to the unified family.
        if(boldFace) {
            if(bold==null) bold=Typeface.createFromAsset(context.assets,"fonts/NotoSansMonoCJKsc-Bold.otf")
            return bold!!
        }
        if(regular==null) regular=Typeface.createFromAsset(context.assets,"fonts/NotoSansMonoCJKsc-Regular.otf")
        return regular!!
    }
}
