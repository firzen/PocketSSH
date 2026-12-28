package com.example.pocketssh

import org.junit.Assert.*
import org.junit.Test

class SqlScopeTest {
    @Test fun selectionNeverExpands() {
        val sql = "select 1;   select 2;"
        assertEquals("select 2", currentSql(sql, 20, 12))
        assertNull(currentSql(sql, 9, 12))
        assertNull(currentSql(sql, -1, -1))
        assertNull(currentSql(sql, sql.length, sql.length))
    }
    @Test fun statementsRespectQuotesAndComments() {
        val sql = "select 'a;''b'; -- ;\nselect 2; select 3"
        assertEquals("select 'a;''b';", currentSql(sql, 4, 4))
        assertEquals("-- ;\nselect 2;", currentSql(sql, 25, 25))
        assertEquals("select 3", currentSql(sql, sql.length, sql.length))
        assertNull(currentSql("select /* ; */ 1;", 0, 0))
        assertNull(currentSql("select 'unfinished;", 0, 0))
    }
}
