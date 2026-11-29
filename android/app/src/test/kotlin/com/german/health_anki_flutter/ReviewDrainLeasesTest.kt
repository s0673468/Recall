package com.german.health_anki_flutter

import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class ReviewDrainLeasesTest {
    @Test
    fun renewedLiveLeaseCannotBeStolen() {
        var now = 0L
        val leases = ReviewDrainLeases<Any>({ now }, lifetimeMillis = 120_000)
        val owner = Any()
        val contender = Any()
        val token = checkNotNull(leases.acquire(owner))

        now = 119_999
        assertNull(leases.acquire(contender))
        assertFalse(leases.renew(contender, token))
        assertTrue(leases.renew(owner, token))

        now = 120_000
        assertNull(leases.acquire(contender))
        assertSame(owner, leases.owner)
    }

    @Test
    fun staleLeaseCanBeTakenOverAndOldTokenCannotReleaseReplacement() {
        var now = 0L
        val leases = ReviewDrainLeases<Any>({ now }, lifetimeMillis = 120_000)
        val first = Any()
        val second = Any()
        val stale = checkNotNull(leases.acquire(first))

        now = 120_000
        val replacement = checkNotNull(leases.acquire(second))
        assertNotEquals(stale, replacement)
        assertFalse(leases.renew(first, stale))
        leases.release(first, stale)
        assertSame(second, leases.owner)

        leases.release(second, replacement)
        val newToken = checkNotNull(leases.acquire(first))
        assertNotEquals(stale, newToken)
        leases.release(first, stale)
        assertSame(first, leases.owner)
    }
}
