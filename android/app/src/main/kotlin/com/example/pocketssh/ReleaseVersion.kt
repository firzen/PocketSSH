package com.example.pocketssh

internal object ReleaseVersion {
    fun compare(left:String,right:String):Int? {
        fun parse(value:String):List<Int>? {
            val text=value.removePrefix("v")
            if(!Regex("[0-9]+(\\.[0-9]+)*").matches(text)) return null
            return text.split('.').map {it.toIntOrNull() ?: return null}
        }
        val a=parse(left) ?: return null;val b=parse(right) ?: return null
        for(i in 0 until maxOf(a.size,b.size)) {
            val result=(a.getOrNull(i) ?: 0).compareTo(b.getOrNull(i) ?: 0)
            if(result!=0) return result
        }
        return 0
    }
}
