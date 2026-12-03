package com.example.pocketssh

import org.junit.Assert.*
import org.junit.Test

class ReleaseVersionTest {
    @Test fun comparesNumericComponentsAndTags() {
        assertTrue(ReleaseVersion.compare("v0.3.10","0.3.9")!! > 0)
        assertEquals(0,ReleaseVersion.compare("0.3.6","0.3.6.0"))
        assertTrue(ReleaseVersion.compare("0.3.5","0.3.6")!! < 0)
        assertNull(ReleaseVersion.compare("v0.3.7-beta","0.3.6"))
        assertNull(ReleaseVersion.compare("0..3","0.3.6"))
        assertNull(ReleaseVersion.compare("invalid","0.3.6"))
    }
}
