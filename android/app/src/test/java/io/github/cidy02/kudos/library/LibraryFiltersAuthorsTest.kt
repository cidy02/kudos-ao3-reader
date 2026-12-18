package io.github.cidy02.kudos.library

import io.github.cidy02.kudos.app.PrivacyRevealState
import io.github.cidy02.kudos.core.model.MatureContentMode
import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorIdentities
import io.github.cidy02.kudos.network.ao3.search.AO3Rating
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * LIB-3: the Library filter's Authors facet. Named after the authors cases in iOS
 * KudosTests/LibraryFiltersTests.swift; every name and work here is invented.
 */
class LibraryFiltersAuthorsTest {
    private fun work(title: String, author: String) = SavedWork(id = title, title = title, author = author)

    private fun item(work: SavedWork, visibility: LibraryPrivacyVisibility = LibraryPrivacyVisibility.Visible) =
        LibraryDisplayItem(LibraryWorkListItem(work), visibility)

    private fun matches(filters: LibraryFilterState, work: SavedWork): Boolean =
        LibraryQuery.filterOnly(listOf(item(work)), filters = filters).isNotEmpty()

    /** iOS `authorsAndRatingsMatchAndDropWhenTheWorkIsCovered`. */
    @Test fun authorsAndRatingsMatchAndDropWhenTheWorkIsCovered() {
        val covered = work("Covered", "ZZQ Concealed Author 7735").copy(rating = "Explicit")
        val visible = work("Visible", "Public author").copy(rating = "General Audiences")
        val items = listOf(item(covered, LibraryPrivacyVisibility.Obscured), item(visible))
        val uncovered = items.filter { it.privacyVisibility == LibraryPrivacyVisibility.Visible }.map { it.item.work }

        assertEquals(listOf("Public author"), LibraryAuthorNames.distinct(uncovered))

        val both = LibraryFilterState(authors = setOf(covered.author, visible.author), rating = AO3Rating.GENERAL)
        val kept = both.keepingUncoveredWorkFacets(items, hideMature = true)
        assertEquals(setOf(visible.author), kept.authors)
        assertEquals(AO3Rating.GENERAL, kept.rating)

        val onlyCovered = LibraryFilterState(authors = setOf(covered.author), rating = AO3Rating.EXPLICIT)
        val dropped = onlyCovered.keepingUncoveredWorkFacets(items, hideMature = true)
        assertTrue(dropped.authors.isEmpty())
        assertEquals(AO3Rating.ANY, dropped.rating)
        assertFalse(dropped.hasWorkFacets)

        assertEquals(listOf("Visible"), LibraryQuery.filterOnly(items, filters = kept).map { it.item.work.title })

        // Without Hide Mature nothing is covered, so nothing is pruned (iOS guards on hideMature).
        assertSame(onlyCovered, onlyCovered.keepingUncoveredWorkFacets(items, hideMature = false))
        val revealed = items.map { it.copy(privacyVisibility = LibraryPrivacyVisibility.Visible) }.map { it.item.work }
        assertEquals(setOf(covered.author, visible.author), LibraryAuthorNames.distinct(revealed).toSet())
    }

    /** iOS `authorNamesPreferVerifiedIdentitiesAndRatingsMatchAnySelected` (author half; Android's rating is single). */
    @Test fun authorNamesPreferVerifiedIdentitiesAndSeveralAuthorsMustAllMatch() {
        val verified = work("Verified", "Stored, Name").copy(
            authorIdentitiesJSON = """[{"username":"verified_account","displayName":"Verified Name","kind":"registered"}]"""
        )
        assertEquals(listOf("Verified Name"), LibraryAuthorNames.on(verified))

        val pair = work("Pair", "Ada Lovelace, Bob").copy(ao3WorkID = 1234, rating = "Teen And Up Audiences")
        val general = work("General", "Ada Lovelace").copy(rating = "General Audiences")
        assertEquals(listOf("Ada Lovelace", "Bob"), LibraryAuthorNames.on(pair))

        assertTrue(matches(LibraryFilterState(authors = setOf("Ada Lovelace", "Bob")), pair))
        assertFalse(matches(LibraryFilterState(authors = setOf("Ada Lovelace", "Bob")), general))
        assertFalse(matches(LibraryFilterState(authors = setOf("Ada Lovelace", "Cara")), pair))
        // Exact names, as the picker offers them.
        assertFalse(matches(LibraryFilterState(authors = setOf("ada lovelace")), general))

        val filters = LibraryFilterState(authors = setOf("Ada Lovelace"), rating = AO3Rating.TEEN)
        assertTrue(matches(filters, pair))
        assertFalse(matches(filters, general))
        val members = filters.activeMembers(emptyMap(), emptyMap())
        val withoutTeen = members.single { it.facet == "rating" }.clear(filters)
        assertEquals(AO3Rating.ANY, withoutTeen.rating)
        assertEquals(setOf("Ada Lovelace"), withoutTeen.authors)
        val withoutAda = members.single { it.id == "author:Ada Lovelace" }.clear(filters)
        assertTrue(withoutAda.authors.isEmpty())
        assertEquals(AO3Rating.TEEN, withoutAda.rating)
        assertEquals(2, filters.activeCount)
    }

    /** iOS `importedCreatorWithACommaMatchesOneAuthor`. */
    @Test fun importedCreatorWithACommaMatchesOneAuthor() {
        val imported = work("Imported", " Le Guin, Ursula K. ")
        assertEquals(listOf("Le Guin, Ursula K."), LibraryAuthorNames.on(imported))
        assertTrue(matches(LibraryFilterState(authors = setOf("Le Guin, Ursula K.")), imported))

        // An AO3 address is enough to read the byline as AO3's comma list, as iOS
        // `WorkTags.ao3WorkID(from:)` reads the path component after "works".
        val linked = imported.copy(sourceUrl = "https://archiveofourown.org/works/77/chapters/3?view_adult=true")
        assertEquals(listOf("Le Guin", "Ursula K."), LibraryAuthorNames.on(linked))
        // A component that is not a whole number is no id, unlike WorkTags.ao3WorkIdFromUrl.
        assertNull(LibraryAuthorNames.ao3WorkIdFromPath("https://example.org/works/12abc"))
        assertEquals(listOf("Le Guin, Ursula K."), LibraryAuthorNames.on(imported.copy(sourceUrl = "https://example.org/works/12abc")))
        assertEquals(12L, LibraryAuthorNames.ao3WorkIdFromPath("works/12"))
        assertNull(LibraryAuthorNames.ao3WorkIdFromPath("https://example.org/works"))
        assertNull(LibraryAuthorNames.ao3WorkIdFromPath("not a url"))

        assertTrue(LibraryAuthorNames.on(work("Nobody", "  ")).isEmpty())
        assertEquals(listOf("A", "B"), LibraryAuthorNames.on(work("Gaps", "A, , B,").copy(ao3WorkID = 5)))
    }

    /** iOS `AO3AuthorIdentityCodec.decode`: the array decodes whole or not at all. */
    @Test fun identitiesDecodeWholeOrFallBackToTheByline() {
        val byline = work("Byline", "First, Second").copy(ao3WorkID = 9)
        fun names(json: String) = LibraryAuthorNames.on(byline.copy(authorIdentitiesJSON = json))

        assertEquals(listOf("Anon"), names("""[{"displayName":"Anon","kind":"anonymous","userURL":null}]"""))
        assertEquals(listOf("One", "Two"), names(
            """[{"displayName":"One","kind":"registered","username":"one","userID":12},{"displayName":"Two","kind":"orphaned"}]"""
        ))
        // One bad entry spoils the array: unknown kind, missing kind, wrong types.
        assertEquals(listOf("First", "Second"), names("""[{"displayName":"One","kind":"registered"},{"displayName":"Two","kind":"other"}]"""))
        assertEquals(listOf("First", "Second"), names("""[{"displayName":"One"}]"""))
        assertEquals(listOf("First", "Second"), names("""[{"displayName":"One","kind":"registered","username":7}]"""))
        assertEquals(listOf("First", "Second"), names("""[{"displayName":"One","kind":"registered","userID":"7"}]"""))
        assertEquals(listOf("First", "Second"), names("""[{"displayName":5,"kind":"registered"}]"""))
        assertEquals(listOf("First", "Second"), names("not json"))
        assertEquals(listOf("First", "Second"), names("[]"))
        // A decoded name that trims to nothing is dropped; with none left the byline is used.
        assertEquals(listOf("First", "Second"), names("""[{"displayName":"  ","kind":"deleted"}]"""))
        assertEquals(listOf("Kept"), names("""[{"displayName":" Kept ","kind":"registered"},{"displayName":"","kind":"deleted"}]"""))
        assertTrue(AO3AuthorIdentities.displayNames("").isEmpty())
    }

    /** iOS `activeMembers`: authors follow excluded tags; equal labels name their facet. */
    @Test fun authorMembersSitAfterExcludedTagsAndCollisionsNameThem() {
        val filters = LibraryFilterState(
            authors = setOf("Angst"), freeforms = setOf("Angst"), excludeTags = setOf("Fluff"), rating = AO3Rating.TEEN
        )
        val members = filters.activeMembers(emptyMap(), emptyMap())
        assertEquals(listOf("tag", "excluded tag", "author", "rating"), members.map { it.facet })
        assertEquals(listOf("Angst (tag)", "−Fluff", "Angst (author)", AO3Rating.TEEN.title), members.map { it.label })

        val byAda = work("By Ada", "Ada")
        val byBea = work("By Bea", "Bea")
        val items = listOf(item(byAda), item(byBea))
        val nobody = LibraryFilterState(authors = setOf("Ada", "Bea"))
        assertEquals(listOf("Ada", "Bea"), nobody.collidingFilterLabels(items))
        val drops = nobody.droppingEachActiveFilter(items)
        assertEquals(listOf("author:Ada", "author:Bea"), drops.map { it.id })
        assertEquals(listOf(1, 1), drops.map { it.remainingCount })
        assertEquals(setOf("Bea"), drops.first().remainingFilters.authors)
    }

    /** iOS `keepingWorkFacets(from:)` for every work facet Android has. */
    @Test fun everyWorkFacetIsKeptOnlyWhileAnUncoveredWorkSuppliesIt() {
        val shown = work("Shown", "Writer").copy(
            workFandoms = listOf("Doctor Who (2005)"), workCharacters = listOf("Rose"),
            workRelationships = listOf("Rose/Ten"), workFreeforms = listOf("Fluff"),
            workTags = listOf("Doctor Who (2005)", "Rose", "Rose/Ten", "Fluff"), language = "English", rating = "Teen And Up Audiences"
        )
        val covered = work("Covered", "Hidden").copy(
            workFandoms = listOf("Hidden Fandom"), workCharacters = listOf("Secret"),
            workRelationships = listOf("Secret/Other"), workFreeforms = listOf("Dark"),
            workTags = listOf("Hidden Fandom", "Secret", "Secret/Other", "Dark"), language = "Deutsch", rating = "Explicit"
        )
        val everything = LibraryFilterState(
            fandoms = setOf("Doctor Who", "Hidden Fandom"), characters = setOf("Rose", "Secret"),
            relationships = setOf("Rose/Ten", "Secret/Other"), freeforms = setOf("Fluff", "Dark"),
            excludeTags = setOf("Fluff", "Dark"), authors = setOf("Writer", "Hidden"), language = "deutsch",
            ratings = setOf("explicit", " Teen And Up Audiences"), favoriteOnly = true, userTagIds = setOf("mine")
        )
        val kept = everything.keepingWorkFacets(listOf(shown))
        assertEquals(setOf("Doctor Who"), kept.fandoms)
        assertEquals(setOf("Rose"), kept.characters)
        assertEquals(setOf("Rose/Ten"), kept.relationships)
        assertEquals(setOf("Fluff"), kept.freeforms)
        assertEquals(setOf("Fluff"), kept.excludeTags)
        assertEquals(setOf("Writer"), kept.authors)
        assertEquals("", kept.language)
        assertEquals(setOf(" Teen And Up Audiences"), kept.ratings)
        // Not work metadata: a user tag and the Android status toggles stay.
        assertTrue(kept.favoriteOnly)
        assertEquals(setOf("mine"), kept.userTagIds)
        val untouched = LibraryFilterState(favoriteOnly = true, userTagIds = setOf("mine"))
        assertSame(untouched, untouched.keepingWorkFacets(emptyList()))
        val language = LibraryFilterState(language = "english").keepingWorkFacets(listOf(shown, covered))
        assertEquals("english", language.language)
    }

    /** iOS LibraryView `privacySafeFilters`: a relock takes a covered-only author off the shelves. */
    @Test fun relockUnderHideMatureDropsACoveredOnlyAuthorFromTheLibraryState() {
        val covered = work("Covered", "Hidden Writer").copy(rating = "Explicit", isSaved = true)
        val open = work("Open", "Open Writer").copy(rating = "General Audiences", isSaved = true)
        val snapshot = LibrarySnapshot(
            items = listOf(LibraryWorkListItem(covered), LibraryWorkListItem(open)),
            userTags = emptyList(), collections = emptyList(),
            privacy = PrivacySettings(hideMatureContent = true, matureContentMode = MatureContentMode.Obscure)
        )
        val filters = LibraryFilterState(authors = setOf("Hidden Writer", "Open Writer"))

        val revealed = LibraryQuery.buildState(snapshot, "", filters, LibrarySort.Natural, PrivacyRevealState(revealAll = true))
        assertEquals(filters.authors, revealed.filters.authors)
        assertTrue(revealed.items.isEmpty())

        val relocked = LibraryQuery.buildState(snapshot, "", filters, LibrarySort.Natural, PrivacyRevealState())
        assertEquals(setOf("Open Writer"), relocked.filters.authors)
        assertEquals(listOf("Open"), relocked.items.map { it.item.work.title })

        val off = LibraryQuery.buildState(
            snapshot.copy(privacy = PrivacySettings(hideMatureContent = false)), "", filters, LibrarySort.Natural
        )
        assertEquals(filters.authors, off.filters.authors)
    }
}
