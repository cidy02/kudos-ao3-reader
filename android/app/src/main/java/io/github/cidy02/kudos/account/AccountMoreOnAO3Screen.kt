package io.github.cidy02.kudos.account

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Article
import androidx.compose.material.icons.automirrored.outlined.Assignment
import androidx.compose.material.icons.automirrored.outlined.CallSplit
import androidx.compose.material.icons.automirrored.outlined.HelpOutline
import androidx.compose.material.icons.outlined.Badge
import androidx.compose.material.icons.outlined.BarChart
import androidx.compose.material.icons.outlined.CardGiftcard
import androidx.compose.material.icons.outlined.Checklist
import androidx.compose.material.icons.outlined.CollectionsBookmark
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.Drafts
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.EditNote
import androidx.compose.material.icons.outlined.Email
import androidx.compose.material.icons.outlined.FavoriteBorder
import androidx.compose.material.icons.outlined.FileDownload
import androidx.compose.material.icons.outlined.Flag
import androidx.compose.material.icons.outlined.Palette
import androidx.compose.material.icons.outlined.PanTool
import androidx.compose.material.icons.outlined.People
import androidx.compose.material.icons.outlined.PersonAdd
import androidx.compose.material.icons.outlined.QuestionAnswer
import androidx.compose.material.icons.outlined.ReportProblem
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.app.LocalPushedShellChrome
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.LocalSubjectPalette
import io.github.cidy02.kudos.ui.subject.SectionRuleHeader
import io.github.cidy02.kudos.ui.subject.SubjectFormRow
import io.github.cidy02.kudos.ui.subject.SubjectHeaderBlock
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.ui.subject.subjectPanel
import io.github.cidy02.kudos.ui.subject.subjectScreenWash

@Composable
fun AccountMoreOnAO3Screen(
    username: String?,
    onOpenWeb: (String) -> Unit
) {
    val chrome = LocalPushedShellChrome.current
    LaunchedEffect(Unit) {
        chrome.customTitle = null
        chrome.hasSubjectHeader = true
    }

    val palette = LocalSubjectPalette.current

    LazyColumn(
        modifier = Modifier
            .fillMaxSize()
            .subjectScreenWash(palette),
        contentPadding = PaddingValues(bottom = 20.dp)
    ) {
        item {
            // Below the status bar and the shell's floating back row, as the Settings hub does.
            Spacer(Modifier.height(WindowInsets.systemBars.asPaddingValues().calculateTopPadding() + 56.dp))
            // iOS titles this screen "Open AO3" (`subjectScreenWash(title:)`) and has no subtitle;
            // the AO3 section's footnote says where its pages open.
            SubjectHeaderBlock(
                kicker = "AO3 Account",
                title = MoreOnAO3.SCREEN_TITLE,
                palette = palette,
                gutter = SubjectMetrics.accountGutter
            )
        }

        MoreOnAO3.sections.forEach { section ->
            item(key = section.title) {
                Column(modifier = Modifier.padding(top = 18.dp)) {
                    SectionRuleHeader(section.title)
                    Column(
                        modifier = Modifier
                            .padding(top = 8.dp)
                            .padding(horizontal = SubjectMetrics.accountGutter)
                            .subjectPanel()
                    ) {
                        section.rows.forEachIndexed { index, row ->
                            if (index > 0) SubjectRowSeparator()
                            val url = MoreOnAO3.url(row.target, username)
                            SubjectFormRow(
                                label = row.title,
                                // A row that needs the account is dimmed and does nothing signed out,
                                // as iOS's `.disabled(isDisabled).opacity(0.45)`.
                                modifier = if (url == null) {
                                    Modifier
                                        .alpha(MoreOnAO3.DISABLED_ALPHA)
                                        .defaultMinSize(minHeight = 48.dp)
                                        .semantics { disabled() }
                                } else Modifier,
                                // iOS's glyph in the accent before each row; Android's had none.
                                leadingIcon = row.icon,
                                showsDisclosure = true,
                                onClick = url?.let { address -> { onOpenWeb(address) } }
                            )
                        }
                    }
                    section.footnote?.let { note ->
                        Text(
                            text = note,
                            style = MaterialTheme.typography.bodySmall,
                            color = LocalKudosTokens.current.secondaryInk,
                            modifier = Modifier
                                .padding(horizontal = SubjectMetrics.accountGutter)
                                .padding(top = 8.dp)
                        )
                    }
                }
            }
        }
    }
}

/**
 * iOS `AccountMoreOnAO3View` (artboard 1aa): the sections, rows and addresses, in its order.
 *
 * Each row used to hand the browser a bare path ("collections", "works/new"). The browser
 * keeps to AO3's own https addresses, refused it, and closed: **no row on this screen opened
 * anything.** Now every row has a full address: a page of the reader's own
 * (`/users/<name>/<suffix>`) or a site-wide one, as `AccountExternalNavCard.Target` has it.
 *
 * DATA-14: sections, headings, row titles and order follow iOS's `body` and its four panels
 * (`yourAccountPanel`, `archivePanel`, `postAndManagePanel`, `challengesPanel`). Three iOS rows
 * open a native screen Android does not have yet ("Co-creator requests" and "Related works"
 * open `WritingRequestsView`, "Import works" opens `ImportWorkView`); here they open the same
 * request or import page on AO3 in Browse, and, as iOS's `nativeUserRow`, only when signed in.
 */
internal object MoreOnAO3 {
    sealed interface Target {
        data class User(val suffix: String) : Target
        data class Site(val path: String) : Target

        /**
         * A site-wide page standing in for an iOS native screen that needs the account
         * (`nativeUserRow`, disabled signed out). Has no address when nobody is signed in.
         */
        data class SignedInSite(val path: String) : Target
    }

    data class Row(val title: String, val target: Target, val icon: ImageVector)
    data class Section(val title: String, val rows: List<Row>, val footnote: String? = null)

    private fun user(title: String, suffix: String, icon: ImageVector) = Row(title, Target.User(suffix), icon)
    private fun site(title: String, path: String, icon: ImageVector) = Row(title, Target.Site(path), icon)
    private fun signedInSite(title: String, path: String, icon: ImageVector) =
        Row(title, Target.SignedInSite(path), icon)

    /** iOS `AO3MoreOnAO3Route`: the routes that are easy to point at the wrong AO3 path. */
    object Route {
        const val IMPORT_WORK = "/works/new?import=true"
        const val EDIT_WORKS_IN_BULK = "works/show_multiple"
        const val COLLECTION_ITEMS = "collection_items"
        const val INVITATIONS = "invitations"
    }

    /** iOS `AO3ArchivePage`, in `archivePanel`'s order. */
    enum class ArchivePage(val path: String, val title: String, val icon: ImageVector) {
        Faqs("/faq", "FAQ", Icons.Outlined.QuestionAnswer),
        TermsOfService("/tos", "Terms of Service", Icons.Outlined.Description),
        ContentPolicy("/content", "Content Policy", Icons.AutoMirrored.Outlined.Article),
        Donate("/donate", "Donate to the OTW", Icons.Outlined.FavoriteBorder),
        Support("/support", "Support and feedback", Icons.AutoMirrored.Outlined.HelpOutline),
        ReportAbuse("/abuse_reports/new", "Report abuse", Icons.Outlined.ReportProblem),
        PrivacyPolicy("/privacy", "Privacy policy", Icons.Outlined.PanTool)
    }

    const val CREATOR_TOOLS_FOOTNOTE =
        "These open your AO3 pages in Browse. You can find works, series, bookmarks, history and inbox " +
            "in the Reading, Writing and Activity sections of Account."
    const val ARCHIVE_FOOTNOTE = "These open AO3 in the in-app browser."
    const val SCREEN_TITLE = "Open AO3"
    const val DISABLED_ALPHA = 0.45f

    val sections = listOf(
        Section(
            "Your account",
            listOf(
                user("Gifts", "gifts", Icons.Outlined.CardGiftcard),
                user("Claims", "claims", Icons.Outlined.Flag),
                // iOS: native `WritingRequestsView`. Android: AO3's co-creator requests page.
                user("Co-creator requests", "creatorships", Icons.Outlined.PersonAdd),
                user("Invitations", Route.INVITATIONS, Icons.Outlined.Email),
                // iOS: native `ImportWorkView` sheet. Android: AO3's import form, signed in only.
                signedInSite("Import works", Route.IMPORT_WORK, Icons.Outlined.FileDownload),
                user("Profile", "profile", Icons.Outlined.Badge),
                user("Skins and site styles", "skins", Icons.Outlined.Palette),
                user("Pseuds", "pseuds", Icons.Outlined.People),
                user("Statistics", "stats", Icons.Outlined.BarChart)
            )
        ),
        Section(
            "AO3",
            ArchivePage.entries.map { site(it.title, it.path, it.icon) },
            ARCHIVE_FOOTNOTE
        ),
        Section(
            "Post and Manage",
            listOf(
                site("Post new work", "/works/new", Icons.Outlined.Edit),
                user("Edit works in bulk", Route.EDIT_WORKS_IN_BULK, Icons.Outlined.Checklist),
                user("Manage collection items", Route.COLLECTION_ITEMS, Icons.Outlined.CollectionsBookmark),
                // iOS: native `WritingRequestsView`. Android: AO3's related works page.
                user("Related works", "related_works", Icons.AutoMirrored.Outlined.CallSplit),
                user("Drafts", "works/drafts", Icons.Outlined.Drafts)
            ),
            CREATOR_TOOLS_FOOTNOTE
        ),
        Section(
            "Challenges",
            listOf(
                user("Sign-Ups", "signups", Icons.Outlined.EditNote),
                user("Assignments", "assignments", Icons.AutoMirrored.Outlined.Assignment)
            )
        )
    )

    /** iOS `AccountExternalNavCard.Target.requiresAuth` and `nativeUserRow`'s signed-out state. */
    fun requiresSignIn(target: Target): Boolean = target !is Target.Site

    /** The full address, or null for a row that needs the account when nobody is signed in. */
    fun url(target: Target, username: String?): String? {
        val signedInName = username?.trim()?.takeIf { it.isNotEmpty() }
        return when (target) {
            // As iOS's `siteWideURL` and `userURL`: one slash before a path, none after the account's root.
            is Target.Site -> siteUrl(target.path)
            is Target.SignedInSite -> signedInName?.let { siteUrl(target.path) }
            is Target.User -> signedInName?.let { name ->
                val encoded = java.net.URLEncoder.encode(name, "UTF-8").replace("+", "%20")
                "https://archiveofourown.org/users/$encoded" + target.suffix.takeIf { it.isNotEmpty() }?.let { "/$it" }.orEmpty()
            }
        }
    }

    private fun siteUrl(path: String) = "https://archiveofourown.org/${path.removePrefix("/")}"
}
