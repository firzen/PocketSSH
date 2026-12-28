package com.example.pocketssh

// An explicit selection always wins, including a selection containing only whitespace.
// For ambiguous PostgreSQL syntax require a selection instead of guessing boundaries.
internal fun currentSql(source: String, anchor: Int, caret: Int): String? {
    if (anchor !in 0..source.length || caret !in 0..source.length) return null
    if (anchor != caret) return source.substring(minOf(anchor, caret), maxOf(anchor, caret))
        .trim().ifEmpty { null }
    var start = 0
    var i = 0
    var quote: Char? = null
    while (i < source.length) {
        val c = source[i]
        when {
            c == '\\' -> return null
            quote != null -> if (c == quote) {
                if (source.getOrNull(i + 1) == c) i++ else quote = null
            }
            c == '\'' || c == '"' -> quote = c
            source.startsWith("--", i) -> {
                while (i < source.length && source[i] != '\n' && source[i] != '\r') i++
            }
            c == '$' || source.startsWith("/*", i) -> return null
            c == ';' -> {
                if (i >= caret) return source.substring(start, i + 1).trim().takeUnless { it == ";" }
                start = i + 1
            }
        }
        i++
    }
    return if (quote == null) source.substring(start).trim().ifEmpty { null } else null
}
