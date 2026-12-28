package com.example.pocketssh

/** Ordered by opening time. Updating a connection in place keeps its position. */
internal class WorkspaceTabs<T : Any> {
    private val entries = mutableListOf<T>()
    val items: List<T> get() = entries
    var current: T? = null
        private set

    fun select(item: T) {
        if (entries.none { it === item }) entries.add(item)
        current = item
    }

    fun remove(item: T) {
        val index = entries.indexOfFirst { it === item }
        if (index < 0) return
        entries.removeAt(index)
        if (current === item) current = entries.getOrNull(index) ?: entries.lastOrNull()
    }
}
