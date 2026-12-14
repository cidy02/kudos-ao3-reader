package io.github.cidy02.kudos.library

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class LibrarySectionKindTest {
    /** LibrarySectionKindTests.historyAndFavoritesDefaultToLedgerRows. */
    @Test
    fun historyAndFavoritesDefaultToLedgerRows() {
        LibrarySectionKind.entries.forEach { kind ->
            assertEquals(kind == LibrarySectionKind.History || kind == LibrarySectionKind.Favorites, kind.defaultsToLedgerRows)
        }
    }

    @Test
    fun destinationNamesMatchIos() {
        assertEquals(
            listOf(
                "Reading Now",
                "Want to Read",
                "Finished",
                "Collections",
                "Downloaded",
                "Reading History",
                "Favorites",
                "All Works",
                "Imported"
            ),
            LibrarySectionKind.entries.map { it.title }
        )
    }

    @Test
    fun routeIdsRoundTrip() {
        LibrarySectionKind.entries.forEach { kind ->
            assertEquals(kind, LibrarySectionKind.fromId(kind.id))
        }
        assertNull(LibrarySectionKind.fromId("unknown"))
    }
}
