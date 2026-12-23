package io.github.cidy02.kudos.account

import io.github.cidy02.kudos.web.AO3WebUrlPolicy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The More on AO3 screen: every row must be an address the in-app browser will open. */
class MoreOnAO3Test {
    private val rows = MoreOnAO3.sections.flatMap { it.rows }

    private fun url(title: String, username: String? = "AO3_Reader") =
        MoreOnAO3.url(rows.single { it.title == title }.target, username)

    @Test fun everyRowIsAnAddressTheBrowserKeeps() {
        for (row in rows) {
            val url = MoreOnAO3.url(row.target, "AO3_Reader")
            assertTrue("${row.title}: $url", url != null && AO3WebUrlPolicy.isAllowedInApp(url))
        }
    }

    /** iOS `AccountMoreOnAO3Tests.siteWideURLsMatchExactArchiveRoutes`. */
    @Test fun archivePagesMatchExactArchiveRoutes() {
        val expected = mapOf(
            MoreOnAO3.ArchivePage.Support to "https://archiveofourown.org/support",
            MoreOnAO3.ArchivePage.ReportAbuse to "https://archiveofourown.org/abuse_reports/new",
            MoreOnAO3.ArchivePage.TermsOfService to "https://archiveofourown.org/tos",
            MoreOnAO3.ArchivePage.ContentPolicy to "https://archiveofourown.org/content",
            MoreOnAO3.ArchivePage.PrivacyPolicy to "https://archiveofourown.org/privacy",
            MoreOnAO3.ArchivePage.Faqs to "https://archiveofourown.org/faq",
            MoreOnAO3.ArchivePage.Donate to "https://archiveofourown.org/donate"
        )
        assertEquals(MoreOnAO3.ArchivePage.entries.toSet(), expected.keys)
        expected.forEach { (page, address) ->
            assertEquals(page.title, address, MoreOnAO3.url(MoreOnAO3.Target.Site(page.path), null))
            assertEquals(page.title, address, url(page.title, username = null))
        }
    }

    /** iOS `AccountMoreOnAO3Tests.siteWideURLNormalizesLeadingSlash` and `userScopedURLBuilding`. */
    @Test fun siteWidePathsGetOneSlashAndTheAccountRootNone() {
        assertEquals("https://archiveofourown.org/support", MoreOnAO3.url(MoreOnAO3.Target.Site("support"), null))
        assertEquals("https://archiveofourown.org/support", MoreOnAO3.url(MoreOnAO3.Target.Site("/support"), null))
        assertEquals("https://archiveofourown.org/users/testuser/works/drafts",
            MoreOnAO3.url(MoreOnAO3.Target.User("works/drafts"), "testuser"))
        assertEquals("https://archiveofourown.org/users/testuser", MoreOnAO3.url(MoreOnAO3.Target.User(""), "testuser"))
        assertNull(MoreOnAO3.url(MoreOnAO3.Target.User("works/drafts"), null))
    }

    /** iOS `AccountMoreOnAO3Tests.longTailRoutesMatchOtwarchive`: import is a query on /works/new. */
    @Test fun longTailRoutesMatchOtwarchive() {
        assertEquals("/works/new?import=true", MoreOnAO3.Route.IMPORT_WORK)
        assertEquals("https://archiveofourown.org/works/new?import=true", url("Import works"))
        assertEquals("https://archiveofourown.org/users/testuser/works/show_multiple",
            MoreOnAO3.url(MoreOnAO3.Target.User(MoreOnAO3.Route.EDIT_WORKS_IN_BULK), "testuser"))
        assertEquals("https://archiveofourown.org/users/testuser/collection_items",
            MoreOnAO3.url(MoreOnAO3.Target.User(MoreOnAO3.Route.COLLECTION_ITEMS), "testuser"))
        assertEquals("https://archiveofourown.org/users/testuser/invitations",
            MoreOnAO3.url(MoreOnAO3.Target.User(MoreOnAO3.Route.INVITATIONS), "testuser"))
        assertEquals("https://archiveofourown.org/users/AO3_Reader/works/show_multiple", url("Edit works in bulk"))
        assertEquals("https://archiveofourown.org/users/AO3_Reader/collection_items", url("Manage collection items"))
        assertEquals("https://archiveofourown.org/abuse_reports/new", url("Report abuse"))
        assertEquals("https://archiveofourown.org/works/new", url("Post new work"))
    }

    /**
     * iOS `AccountExternalNavCard.isDisabled` (a user page, signed out) and `nativeUserRow`
     * (Co-creator requests, Import works, Related works: disabled signed out).
     */
    @Test fun aRowThatNeedsTheAccountHasNoAddressWhenSignedOut() {
        val needsAccount = rows.filter { MoreOnAO3.requiresSignIn(it.target) }
        val public = rows.filterNot { MoreOnAO3.requiresSignIn(it.target) }
        assertEquals(15, needsAccount.size)
        assertEquals(8, public.size)
        assertTrue(needsAccount.any { it.title == "Import works" })
        assertTrue(needsAccount.any { it.title == "Co-creator requests" })
        assertTrue(needsAccount.any { it.title == "Related works" })
        assertFalse(public.any { it.title == "Import works" })
        needsAccount.forEach { assertNull(it.title, MoreOnAO3.url(it.target, null)) }
        needsAccount.forEach { assertNull(it.title, MoreOnAO3.url(it.target, "  ")) }
        public.forEach { assertTrue(it.title, MoreOnAO3.url(it.target, null) != null) }
    }

    /** iOS `AccountMoreOnAO3View.body` and its panels, top to bottom. */
    @Test fun sectionsAndRowsAreInIosSOrder() {
        assertEquals(listOf("Your account", "AO3", "Post and Manage", "Challenges"), MoreOnAO3.sections.map { it.title })
        assertEquals(
            listOf(
                "Gifts", "Claims", "Co-creator requests", "Invitations", "Import works",
                "Profile", "Skins and site styles", "Pseuds", "Statistics"
            ),
            MoreOnAO3.sections[0].rows.map { it.title }
        )
        assertEquals(
            listOf(
                "FAQ", "Terms of Service", "Content Policy", "Donate to the OTW",
                "Support and feedback", "Report abuse", "Privacy policy"
            ),
            MoreOnAO3.sections[1].rows.map { it.title }
        )
        assertEquals(
            listOf("Post new work", "Edit works in bulk", "Manage collection items", "Related works", "Drafts"),
            MoreOnAO3.sections[2].rows.map { it.title }
        )
        assertEquals(listOf("Sign-Ups", "Assignments"), MoreOnAO3.sections[3].rows.map { it.title })
    }

    @Test fun footnotesSitUnderTheArchiveAndCreatorPanels() {
        assertNull(MoreOnAO3.sections[0].footnote)
        assertEquals("These open AO3 in the in-app browser.", MoreOnAO3.sections[1].footnote)
        assertEquals(
            "These open your AO3 pages in Browse. You can find works, series, bookmarks, history and inbox " +
                "in the Reading, Writing and Activity sections of Account.",
            MoreOnAO3.sections[2].footnote
        )
        assertNull(MoreOnAO3.sections[3].footnote)
        assertEquals("Open AO3", MoreOnAO3.SCREEN_TITLE)
    }
}
