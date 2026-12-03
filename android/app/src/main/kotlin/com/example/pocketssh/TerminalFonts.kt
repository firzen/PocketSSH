package com.example.pocketssh

import android.content.Context
import android.graphics.Typeface

/** Bundled terminal families with separate real bold faces. */
object TerminalFonts {
    const val SOURCE_CODE_PRO="source-code-pro"
    const val NOTO_CJK_MONO="noto-cjk-mono"
    const val DEFAULT=SOURCE_CODE_PRO
    private var sourceRegular:Typeface?=null
    private var sourceBold:Typeface?=null
    private var regular:Typeface?=null
    private var bold:Typeface?=null
    @Synchronized fun face(context:Context,family:String,boldFace:Boolean=false):Typeface {
        if(family=="system-monospace") return Typeface.create(Typeface.MONOSPACE,if(boldFace) Typeface.BOLD else Typeface.NORMAL)
        if(family==SOURCE_CODE_PRO) {
            if(boldFace) {
                if(sourceBold==null) sourceBold=Typeface.createFromAsset(context.assets,"fonts/SourceCodePro-Bold.ttf")
                return sourceBold!!
            }
            if(sourceRegular==null) sourceRegular=Typeface.createFromAsset(context.assets,"fonts/SourceCodePro-Regular.ttf")
            return sourceRegular!!
        }
        // Legacy system/serif defaults migrate to the unified family.
        if(boldFace) {
            if(bold==null) bold=Typeface.createFromAsset(context.assets,"fonts/NotoSansMonoCJKsc-Bold.otf")
            return bold!!
        }
        if(regular==null) regular=Typeface.createFromAsset(context.assets,"fonts/NotoSansMonoCJKsc-Regular.otf")
        return regular!!
    }
}
