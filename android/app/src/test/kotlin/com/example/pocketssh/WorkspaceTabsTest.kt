package com.example.pocketssh

import org.junit.Assert.*
import org.junit.Test

class WorkspaceTabsTest {
    private data class Tab(val name: String)
    private val tabs = WorkspaceTabs<Tab>()
    private val ssh = Tab("ssh")
    private val db = Tab("db")
    private val note = Tab("note")

    @Test fun switchingDoesNotReorderOrDuplicate() {
        listOf(ssh, db, note, db).forEach(tabs::select)
        assertSame(db, tabs.current)
        assertEquals(listOf(ssh, db, note), tabs.items)
    }

    @Test fun closeSelectsRightThenLeftAndFinallyEmpty() {
        listOf(ssh, db, note, db).forEach(tabs::select)
        tabs.remove(db)
        assertSame(note, tabs.current)
        tabs.remove(note)
        assertSame(ssh, tabs.current)
        tabs.remove(ssh)
        assertNull(tabs.current)
    }

    @Test fun sessionsWithTheSameNameRemainIndependent() {
        val other = Tab("ssh")
        listOf(ssh, db, other).forEach(tabs::select)
        tabs.remove(ssh)
        tabs.remove(ssh)
        assertSame(other, tabs.current)
        assertSame(other, tabs.items.last())
        assertEquals(2, tabs.items.size)
    }
}
