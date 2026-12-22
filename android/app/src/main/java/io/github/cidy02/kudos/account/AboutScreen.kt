package io.github.cidy02.kudos.account

import android.content.Context
import androidx.annotation.RawRes
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.OpenInNew
import androidx.compose.material.icons.outlined.Code
import androidx.compose.material.icons.outlined.FavoriteBorder
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import io.github.cidy02.kudos.BuildConfig
import io.github.cidy02.kudos.R
import io.github.cidy02.kudos.app.LocalAO3LinkOpener
import io.github.cidy02.kudos.settings.SettingsLinkRow
import io.github.cidy02.kudos.settings.SettingsPage
import io.github.cidy02.kudos.settings.SettingsPanel
import io.github.cidy02.kudos.settings.SettingsSection
import io.github.cidy02.kudos.support.Changelog
import io.github.cidy02.kudos.support.WhatsNewSheet
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.writing.rich.RichEditorAssets
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Settings › About (iOS `AboutView`): the app's identity, What's New, where to send feedback,
 * the licence, the open-source components, the legal notices and the AO3 disclaimer. Its pages
 * (Licence, Open-Source Components, Legal Notices and Third-Party Notices: iOS
 * `LegalNoticesView` and `SystemLegalNoticesOverview`) are pushed inside this one route, as
 * Settings' pages are, so the account sheet's route list is unchanged.
 */
@Composable
fun AboutScreen(
    onReportBug: () -> Unit,
    onMarkChangelogSeen: suspend () -> Unit = {},
    /** Rows Settings adds under the links (Android's Software Update), above the disclaimer. */
    extraItems: (LazyListScope.() -> Unit)? = null
) {
    val navController = rememberNavController()
    val back: () -> Unit = { navController.popBackStack() }
    NavHost(navController = navController, startDestination = AboutPage.Main) {
        composable(AboutPage.Main) {
            AboutMainPage(
                onReportBug = onReportBug,
                onMarkChangelogSeen = onMarkChangelogSeen,
                onOpen = { page -> navController.navigate(page) },
                extraItems = extraItems
            )
        }
        composable(AboutPage.Licence) { AboutDocumentPage(AboutDocument.Licence, onBack = back) }
        composable(AboutPage.Components) { AboutComponentsPage(onBack = back) }
        composable(AboutPage.Legal) {
            AboutLegalNoticesPage(
                onBack = back,
                onOpenNotices = { navController.navigate(AboutPage.Notices) },
                onOpenEditorNotices = { navController.navigate(AboutPage.EditorNotices) }
            )
        }
        composable(AboutPage.Notices) { AboutDocumentPage(AboutDocument.ThirdPartyNotices, onBack = back) }
        composable(AboutPage.EditorNotices) { AboutDocumentPage(AboutDocument.EditorNotices, onBack = back) }
    }
}

internal object AboutPage {
    const val Main = "about-main"
    const val Licence = "about-licence"
    const val Components = "about-components"
    const val Legal = "about-legal"
    const val Notices = "about-third-party-notices"
    const val EditorNotices = "about-editor-notices"
}

/**
 * The bundled texts About opens (iOS `LegalNoticesView.Document`), plus the Rich Text editor's notices, which ship
 * as assets beside the editor page (`assets/editor/`, WRITE-3) rather than as a raw resource.
 */
internal enum class AboutDocument(val title: String, @param:RawRes val resource: Int?) {
    Licence("GNU AGPL v3.0", R.raw.license),
    ThirdPartyNotices("Third-Party Notices", R.raw.third_party_notices),
    EditorNotices(AboutBoardCopy.EDITOR_NOTICES_TITLE, null)
}

@Composable
private fun AboutMainPage(
    onReportBug: () -> Unit,
    onMarkChangelogSeen: suspend () -> Unit,
    onOpen: (String) -> Unit,
    extraItems: (LazyListScope.() -> Unit)?
) {
    // Every link goes through the app's link router (iOS `router.open`): http(s) only, AO3 pages in
    // the app's web view, the rest in the browser.
    val linkOpener = LocalAO3LinkOpener.current
    val tokens = LocalKudosTokens.current
    val scope = rememberCoroutineScope()
    var showingWhatsNew by rememberSaveable { mutableStateOf(false) }

    if (showingWhatsNew) {
        WhatsNewSheet(
            entries = Changelog.entries,
            onDone = {
                showingWhatsNew = false
                scope.launch { onMarkChangelogSeen() }
            },
            onDismiss = { showingWhatsNew = false }
        )
    }

    SettingsPage(title = "About") {
        item {
            SettingsPanel(Modifier.padding(top = 22.dp)) {
                Column(
                    Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 13.dp, vertical = 18.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    // iOS AboutView.identity: AppIconArt at 60 pt, corner 13.5, a soft shadow (SHELL-10).
                    Image(
                        painter = painterResource(R.drawable.ic_kudos_mark),
                        contentDescription = null,
                        modifier = Modifier
                            .size(60.dp)
                            .shadow(6.dp, RoundedCornerShape(13.5.dp))
                            .clip(RoundedCornerShape(13.5.dp))
                    )
                    Text("Kudos", color = tokens.primaryInk, fontSize = 22.sp, fontWeight = FontWeight.Bold)
                    Text(
                        // The same string a bug report carries: with the commit, on a build
                        // that knows it (iOS `AboutView.versionString`).
                        text = "Version " + bugReportVersionString(
                            versionName = BuildConfig.VERSION_NAME,
                            versionCode = BuildConfig.VERSION_CODE,
                            gitCommitSha = BuildConfig.GIT_COMMIT_SHA
                        ) + aboutBranchSuffix(BuildConfig.GIT_BRANCH),
                        color = tokens.secondaryInk,
                        fontSize = 13.sp
                    )
                    Text(
                        text = "Read and save Archive of Our Own works on your Android devices.",
                        color = tokens.secondaryInk,
                        fontSize = 15.sp,
                        textAlign = TextAlign.Center
                    )
                }
            }
        }
        item {
            // iOS `AboutView.whatsNewCard`: the title opens the full changelog; the bullets are
            // the headline changes.
            SettingsPanel(Modifier.padding(top = 16.dp)) {
                Column(
                    Modifier.padding(horizontal = 16.dp, vertical = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(
                        text = "What's New",
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable(role = Role.Button) { showingWhatsNew = true }
                            .semantics { heading() },
                        color = tokens.primaryInk,
                        fontSize = 17.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                    AboutBoardCopy.whatsNewItems.forEach { item -> WhatsNewBullet(item) }
                }
            }
        }
        item {
            // iOS `AboutView.aboutLinks`, in the same order.
            SettingsSection(footnote = null, top = 16.dp) {
                SettingsLinkRow(label = "Help & Feedback", onClick = { linkOpener.open(AboutBoardCopy.ISSUES) })
                SubjectRowSeparator()
                SettingsLinkRow(label = "Report a Bug", onClick = onReportBug)
                SubjectRowSeparator()
                SettingsLinkRow(label = "Source on GitHub", onClick = { linkOpener.open(AboutBoardCopy.REPOSITORY) })
                SubjectRowSeparator()
                SettingsLinkRow(label = "Licence", value = "AGPL-3.0", onClick = { onOpen(AboutPage.Licence) })
                SubjectRowSeparator()
                SettingsLinkRow(label = "Open-Source Components", onClick = { onOpen(AboutPage.Components) })
                SubjectRowSeparator()
                SettingsLinkRow(label = "Legal Notices", onClick = { onOpen(AboutPage.Legal) })
            }
        }
        extraItems?.invoke(this)
        item {
            Text(
                text = AboutBoardCopy.DISCLAIMER,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 24.dp)
                    .padding(top = 16.dp),
                color = tokens.secondaryInk,
                fontSize = 13.sp,
                lineHeight = 18.sp,
                textAlign = TextAlign.Center
            )
        }
    }
}

@Composable
private fun WhatsNewBullet(text: String) {
    val tokens = LocalKudosTokens.current
    Row(
        Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.Top
    ) {
        Box(
            Modifier
                .padding(top = 7.dp)
                .size(6.dp)
                .background(tokens.accentInk, CircleShape)
        )
        Text(text, color = tokens.primaryInk, fontSize = 15.sp, lineHeight = 20.sp)
    }
}

/** iOS `AboutView.components`: every shipped part with its licence, what it does and where it lives. */
@Composable
private fun AboutComponentsPage(onBack: () -> Unit) {
    SettingsPage(title = "Open-Source Components", kicker = "ABOUT", onBack = onBack) {
        item {
            SettingsSection(footnote = null) {
                AboutBoardCopy.components.forEachIndexed { index, credit ->
                    if (index > 0) SubjectRowSeparator()
                    CreditRow(credit)
                }
            }
        }
    }
}

/** iOS `SystemLegalNoticesOverview`. */
@Composable
private fun AboutLegalNoticesPage(onBack: () -> Unit, onOpenNotices: () -> Unit, onOpenEditorNotices: () -> Unit) {
    val linkOpener = LocalAO3LinkOpener.current
    SettingsPage(title = "Legal Notices", kicker = "ABOUT", onBack = onBack) {
        item {
            SettingsSection(footnote = null, label = "Kudos") {
                NoticeRow(
                    title = "Kudos",
                    detail = "AGPL-3.0 · source on GitHub",
                    icon = Icons.Outlined.FavoriteBorder,
                    modifier = Modifier.clickable(role = Role.Button) { linkOpener.open(AboutBoardCopy.REPOSITORY) },
                    trailing = Icons.AutoMirrored.Outlined.OpenInNew
                )
            }
        }
        item {
            SettingsSection(footnote = null, label = "Open-source parts") {
                AboutBoardCopy.legalNoticeParts.forEach { (name, license) ->
                    NoticeRow(title = name, detail = license, icon = Icons.Outlined.Code)
                    SubjectRowSeparator()
                }
                SettingsLinkRow(label = "Third-Party Notices", onClick = onOpenNotices)
                SubjectRowSeparator()
                SettingsLinkRow(label = AboutBoardCopy.EDITOR_NOTICES_TITLE, onClick = onOpenEditorNotices)
            }
        }
        item {
            SettingsSection(footnote = null, label = "AO3") {
                NoticeRow(
                    title = "Not affiliated with the OTW",
                    detail = "Kudos is an independent reader for Archive of Our Own",
                    icon = Icons.Outlined.Info
                )
            }
        }
    }
}

/**
 * The full text of a bundled document (iOS `LegalNoticesView`): small monospaced type that can
 * be selected and copied. Each paragraph is its own row, so a long file lays out as it scrolls.
 */
@Composable
private fun AboutDocumentPage(document: AboutDocument, onBack: () -> Unit) {
    val context = LocalContext.current
    val tokens = LocalKudosTokens.current
    val text by produceState<String?>(initialValue = null, document) {
        value = withContext(Dispatchers.IO) { loadAboutDocument(context, document) }
    }
    val paragraphs = text?.let(::aboutDocumentParagraphs).orEmpty()
    SettingsPage(title = document.title, kicker = "ABOUT", onBack = onBack) {
        items(paragraphs.size) { index ->
            SelectionContainer {
                Text(
                    text = paragraphs[index],
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp)
                        .padding(top = if (index == 0) 16.dp else 0.dp),
                    color = tokens.primaryInk,
                    fontFamily = FontFamily.Monospace,
                    fontSize = 11.sp,
                    lineHeight = 15.sp
                )
            }
        }
    }
}

@Composable
private fun CreditRow(credit: OpenSourceCredit) {
    val linkOpener = LocalAO3LinkOpener.current
    val tokens = LocalKudosTokens.current
    Column(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = 13.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(3.dp)
    ) {
        Text(credit.name, color = tokens.primaryInk, fontSize = 16.sp, fontWeight = FontWeight.Medium)
        Text(credit.license, color = tokens.secondaryInk, fontSize = 13.sp)
        Text(credit.detail, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 17.sp)
        credit.url?.let { url ->
            Text(
                text = url.removePrefix("https://"),
                modifier = Modifier.clickable(role = Role.Button) { linkOpener.open(url) },
                color = tokens.accentInk,
                fontSize = 13.sp
            )
        }
    }
}

@Composable
private fun NoticeRow(
    title: String,
    detail: String,
    icon: ImageVector,
    modifier: Modifier = Modifier,
    trailing: ImageVector? = null
) {
    val tokens = LocalKudosTokens.current
    Row(
        modifier
            .fillMaxWidth()
            .semantics(mergeDescendants = true) {}
            .padding(horizontal = 13.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(icon, contentDescription = null, tint = tokens.accentInk, modifier = Modifier.size(22.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, color = tokens.primaryInk, fontSize = 16.sp)
            Text(detail, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 17.sp)
        }
        if (trailing != null) {
            Icon(trailing, contentDescription = null, tint = tokens.secondaryInk, modifier = Modifier.size(16.dp))
        }
    }
}

/** Reads a bundled document; a missing one is a packaging bug, said in place (iOS `LegalNoticesView.load`). */
internal fun loadAboutDocument(context: Context, document: AboutDocument): String =
    runCatching {
        val resource = document.resource
        if (resource == null) {
            RichEditorAssets.readNotices(context.assets)
        } else {
            context.resources.openRawResource(resource).bufferedReader(Charsets.UTF_8).use { it.readText() }
        }
    }.getOrNull()?.takeIf { it.isNotBlank() } ?: AboutBoardCopy.MISSING_DOCUMENT

internal fun aboutBranchSuffix(branch: String): String =
    branch.trim().takeIf { it.isNotEmpty() && it != "main" }?.let { " · $it" }.orEmpty()
