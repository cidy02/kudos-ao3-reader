package io.github.cidy02.kudos.writing.studio

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.outlined.List
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.EditNote
import androidx.compose.material.icons.outlined.Layers
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.author.AO3AuthorAvatar
import io.github.cidy02.kudos.network.ao3.author.AO3UserStats
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxItem
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.writing.DraftExpiry
import io.github.cidy02.kudos.ui.components.KudosButton
import io.github.cidy02.kudos.ui.components.KudosButtonVariant
import io.github.cidy02.kudos.ui.components.KudosRefreshBox
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.subjectControlShape
import io.github.cidy02.kudos.ui.subject.subjectPanel
import io.github.cidy02.kudos.writing.editor.EditorThisDeviceName
import java.time.Instant
import java.time.ZoneId

/** What Overview's actions do. The shell wires them to its routes. */
class StudioOverviewActions(
    val onTapGoal: () -> Unit = {},
    val onStartNewDocument: () -> Unit = {},
    val onOpenLocalDocument: (StudioLocalDocumentTarget) -> Unit = {},
    val onOpenAO3Draft: (Long) -> Unit = {},
    val onOpenAO3Work: (AO3WorkSummary) -> Unit = {},
    val onSelectSection: (StudioSection) -> Unit = {},
    /** Null hides the row: Android has no screen for it yet. */
    val onOpenRequests: (() -> Unit)? = null,
    val onOpenSeries: () -> Unit = {},
    val onOpenCollections: () -> Unit = {},
    /** Null hides the row: Android's author profile has no Gifts tab yet. */
    val onOpenGifts: (() -> Unit)? = null,
    val onSignIn: () -> Unit = {},
)

/**
 * iOS `StudioOverviewView` (`Studio-Overview`, `Studio-Offline`): Today ring, goal, streak and the seven-day strip;
 * Continue; the Comments and Stats glances when signed in; Recent; then Manage (signed in) or "Ready to share it?".
 */
@Composable
fun StudioOverview(
    model: WritingStudioModel,
    isSignedIn: Boolean,
    dailyGoal: Int?,
    postedWorks: List<AO3WorkSummary>,
    seriesCount: String?,
    collectionsCount: String?,
    draftTitle: (AO3WorkSummary) -> String,
    actions: StudioOverviewActions,
) {
    val gutter = SubjectMetrics.accountGutter
    val now = model.now
    val entries = model.recentEntries(isSignedIn, postedWorks, draftTitle)
    KudosRefreshBox(onRefresh = { model.refreshAll() }) {
        LazyColumn(
            Modifier.fillMaxSize(),
            contentPadding = PaddingValues(top = 14.dp, bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp),
        ) {
            item(key = "today") {
                StudioTodayCard(model.daySnapshot, dailyGoal, actions.onTapGoal, Modifier.padding(horizontal = gutter))
            }
            item(key = "continue") {
                Box(Modifier.padding(horizontal = gutter)) {
                    StudioContinueSection(model, isSignedIn, now, draftTitle, actions)
                }
            }
            if (isSignedIn) {
                item(key = "comments") {
                    Box(Modifier.padding(horizontal = gutter)) {
                        StudioCommentsGlanceSection(model.inboxPhase) { actions.onSelectSection(StudioSection.Comments) }
                    }
                }
                item(key = "stats") {
                    Box(Modifier.padding(horizontal = gutter)) {
                        StudioStatsGlanceSection(
                            stats = model.stats,
                            isLoading = model.isLoadingStats,
                            error = model.statsError,
                            onOpen = { actions.onSelectSection(StudioSection.Stats) },
                            onRetry = model::retryStats,
                        )
                    }
                }
            }
            item(key = "recent") {
                StudioRecentSection(entries, isSignedIn, now, actions)
            }
            item(key = "manage") {
                Box(Modifier.padding(horizontal = gutter)) {
                    if (isSignedIn) {
                        StudioManageSection(seriesCount, collectionsCount, actions)
                    } else {
                        StudioSignedOutShareCard(actions.onSignIn)
                    }
                }
            }
        }
    }
}

// region Today

/** iOS `StudioTodayCard`: words today over the ring, the goal and streak line, and the seven-day strip. */
@Composable
fun StudioTodayCard(snapshot: StudioDayLogSnapshot, dailyGoal: Int?, onTapGoal: () -> Unit, modifier: Modifier = Modifier) {
    val large = isAccessibilityFontScale()
    val label = StudioTodayCopy.accessibilityLabel(snapshot.wordsToday, dailyGoal, snapshot.streak)
    val content: @Composable () -> Unit = {
        if (large) {
            Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
                TodayMetrics(snapshot, dailyGoal, Modifier.fillMaxWidth())
                TodayRing(snapshot.wordsToday, dailyGoal)
            }
        } else {
            Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                TodayMetrics(snapshot, dailyGoal, Modifier.weight(1f))
                TodayRing(snapshot.wordsToday, dailyGoal)
            }
        }
    }
    Box(
        modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(18.dp))
            .subjectPanel(cornerRadius = 18.dp)
            .clickable(role = Role.Button, onClickLabel = "Adjusts your daily writing goal", onClick = onTapGoal)
            .clearAndSetSemantics { contentDescription = label }
            .padding(14.dp)
    ) { content() }
}

@Composable
private fun TodayMetrics(snapshot: StudioDayLogSnapshot, dailyGoal: Int?, modifier: Modifier) {
    val tokens = LocalKudosTokens.current
    Column(modifier, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text("Today", color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp, fontWeight = FontWeight.SemiBold)
        Text(StudioWordCount.label(snapshot.wordsToday), color = tokens.primaryInk, fontSize = 28.sp, lineHeight = 34.sp,
            fontWeight = FontWeight.Bold)
        Text(StudioTodayCopy.subtitle(dailyGoal, snapshot.streak), color = tokens.secondaryInk, fontSize = 13.sp,
            lineHeight = 18.sp)
        if (snapshot.recentDays.isNotEmpty()) {
            SevenDayBars(snapshot.recentDays, dailyGoal, Modifier.padding(top = 8.dp))
        }
    }
}

/** iOS `sevenDayBars`: bars against the larger of the goal and the busiest day, today in the accent. */
@Composable
private fun SevenDayBars(days: List<StudioDayWords>, dailyGoal: Int?, modifier: Modifier) {
    val tokens = LocalKudosTokens.current
    val ceiling = maxOf(dailyGoal ?: 0, days.maxOf { it.words }, 1)
    Row(modifier.height(48.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.Bottom) {
        days.forEach { day ->
            val ratio = minOf(1.0, day.words.toDouble() / ceiling)
            val barHeight = maxOf(3.0, ratio * 32).dp
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Box(
                    Modifier.width(14.dp).height(barHeight).background(
                        if (day.isToday) tokens.accentInk else tokens.primaryInk.copy(alpha = 0.20f),
                        RoundedCornerShape(4.dp),
                    )
                )
                Text(day.weekdayInitial, color = tokens.secondaryInk, fontSize = 11.sp, lineHeight = 13.sp,
                    fontWeight = if (day.isToday) FontWeight.Bold else FontWeight.Medium)
            }
        }
    }
}

/** iOS `progressRing`: 72 pt, a 7 pt track, the goal's share in the accent with the percent, or "Off". */
@Composable
private fun TodayRing(wordsToday: Int, dailyGoal: Int?) {
    val tokens = LocalKudosTokens.current
    val progress = StudioWritingGoal.progress(wordsToday, dailyGoal)
    val track = tokens.glassStroke(0.24)
    val accent = tokens.accentInk
    Box(Modifier.size(72.dp), contentAlignment = Alignment.Center) {
        Canvas(Modifier.size(72.dp)) {
            val stroke = 7.dp.toPx()
            val inset = stroke / 2
            val arcSize = Size(size.width - stroke, size.height - stroke)
            drawArc(track, 0f, 360f, false, Offset(inset, inset), arcSize, style = Stroke(stroke))
            if (dailyGoal != null && progress > 0) {
                drawArc(accent, -90f, (360 * progress).toFloat(), false, Offset(inset, inset), arcSize,
                    style = Stroke(stroke, cap = StrokeCap.Round))
            }
        }
        if (dailyGoal != null) {
            Text("${StudioWritingGoal.percent(wordsToday, dailyGoal)}%", color = tokens.primaryInk, fontSize = 16.sp,
                lineHeight = 21.sp, fontWeight = FontWeight.Bold)
        } else {
            Text("Off", color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp, fontWeight = FontWeight.SemiBold)
        }
    }
}

// endregion

// region Continue

@Composable
private fun StudioContinueSection(
    model: WritingStudioModel,
    isSignedIn: Boolean,
    now: Instant,
    draftTitle: (AO3WorkSummary) -> String,
    actions: StudioOverviewActions,
) {
    val tokens = LocalKudosTokens.current
    val target = model.continueTarget(isSignedIn)
    val draftsError = model.draftsError
    when {
        target != null -> StudioContinueCard(target, now, draftTitle) {
            when (target) {
                is StudioContinueItem.Local -> actions.onOpenLocalDocument(target.document.target())
                is StudioContinueItem.AO3Draft -> actions.onOpenAO3Draft(target.work.id)
            }
        }
        isSignedIn && model.isLoadingDrafts -> PanelRow {
            CircularProgressIndicator(Modifier.size(18.dp), color = tokens.scopePalette.controlInk, strokeWidth = 2.dp)
            Text("Loading your latest draft…", color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp)
        }
        isSignedIn && draftsError != null -> PanelColumn {
            Text("Couldn't load AO3 drafts", color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp,
                fontWeight = FontWeight.SemiBold)
            Text(draftsError, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                KudosButton("Try Again", onClick = model::retryDrafts, variant = KudosButtonVariant.Secondary)
                KudosButton("New Document", onClick = actions.onStartNewDocument)
            }
        }
        else -> PanelColumn {
            Text("Start writing", color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp,
                fontWeight = FontWeight.SemiBold)
            Text("Your manuscripts stay on this $EditorThisDeviceName as you write. Post to AO3 whenever you're ready.",
                color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp)
            KudosButton(onClick = actions.onStartNewDocument, accessibilityLabel = "Start a new document") {
                Icon(Icons.Outlined.EditNote, contentDescription = null, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(6.dp))
                Text("New Document")
            }
        }
    }
}

@Composable
private fun StudioContinueCard(
    item: StudioContinueItem,
    now: Instant,
    draftTitle: (AO3WorkSummary) -> String,
    onContinue: () -> Unit,
) {
    val tokens = LocalKudosTokens.current
    val text = StudioContinueCardText.of(item, now, draftTitle)
    val paper = StudioTonePalette.paperBackground(tokens.theme)
    val shape = RoundedCornerShape(18.dp)
    val large = isAccessibilityFontScale()
    Column(
        Modifier.fillMaxWidth().background(paper, shape).border(0.5.dp, StudioTonePalette.paperBorder(tokens.theme), shape)
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(
            buildAnnotatedString {
                withStyle(SpanStyle(color = tokens.primaryInk, fontWeight = FontWeight.SemiBold)) { append(text.workTitle) }
                withStyle(SpanStyle(color = tokens.secondaryInk)) { append(" · ${text.contextDetail}") }
            },
            fontSize = 13.sp, lineHeight = 18.sp,
        )
        if (text.preview.isEmpty()) {
            Text("Open the editor to start writing your first lines.", color = tokens.secondaryInk,
                fontFamily = FontFamily.Serif, fontStyle = FontStyle.Italic, fontSize = 17.sp, lineHeight = 26.sp)
        } else {
            Text(
                text.preview, color = tokens.primaryInk, fontFamily = FontFamily.Serif, fontSize = 17.sp, lineHeight = 26.sp,
                maxLines = if (large) 6 else 5, overflow = TextOverflow.Clip,
                modifier = Modifier.fillMaxWidth().drawWithContent {
                    drawContent()
                    val fade = 48.dp.toPx().coerceAtMost(size.height)
                    drawRect(Brush.verticalGradient(listOf(paper.copy(alpha = 0f), paper), startY = size.height - fade,
                        endY = size.height), topLeft = Offset(0f, size.height - fade), size = Size(size.width, fade))
                },
            )
        }
        val meta: @Composable ColumnScope.() -> Unit = {
            Text(text.wordAndEditLine, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
            text.expiryLine?.let { Text(it, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp) }
        }
        val button: @Composable () -> Unit = {
            KudosButton(onClick = onContinue, accessibilityLabel = "Continue writing ${text.workTitle}") { Text("Continue") }
        }
        if (large) {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Column(verticalArrangement = Arrangement.spacedBy(2.dp), content = meta)
                button()
            }
        } else {
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp), content = meta)
                button()
            }
        }
    }
}

// endregion

// region Glances

@Composable
private fun StudioCommentsGlanceSection(phase: StudioInboxPhase, onOpen: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val subtitle = (phase as? StudioInboxPhase.Loaded)?.let { StudioOverviewCopy.commentsGlanceSubtitle(it.items) }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        StudioSectionHeader("Comments", subtitle, "Open", "Open Comments", onOpen)
        when (phase) {
            StudioInboxPhase.Idle, StudioInboxPhase.Loading -> PanelRow(padding = 14.dp) {
                CircularProgressIndicator(Modifier.size(18.dp), color = tokens.scopePalette.controlInk, strokeWidth = 2.dp)
                Text("Loading comments…", color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
            }
            is StudioInboxPhase.Failed -> PanelColumn(padding = 14.dp, spacing = 8.dp) {
                Text(phase.message, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
                Text("Open Comments", color = tokens.accentInk, fontSize = 13.sp, lineHeight = 18.sp,
                    fontWeight = FontWeight.SemiBold, modifier = Modifier.clickable(role = Role.Button, onClick = onOpen))
            }
            is StudioInboxPhase.Loaded -> {
                val previews = StudioCommentsGlance.previews(phase.items).take(2)
                if (previews.isEmpty()) {
                    Row(
                        Modifier.fillMaxWidth().clip(RoundedCornerShape(SubjectMetrics.cornerRadius)).subjectPanel()
                            .clickable(role = Role.Button, onClick = onOpen)
                            .clearAndSetSemantics { contentDescription = "Comments, none waiting for a reply. Open Comments" }
                            .padding(14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text("No comments waiting for a reply.", color = tokens.secondaryInk, fontSize = 15.sp,
                            lineHeight = 20.sp, modifier = Modifier.weight(1f))
                        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = tokens.tertiaryInk,
                            modifier = Modifier.size(16.dp))
                    }
                } else {
                    Column {
                        previews.forEachIndexed { index, item ->
                            if (index > 0) SubjectRowSeparator(inset = 0.dp)
                            StudioOverviewCommentRow(item, onOpen)
                        }
                    }
                }
            }
        }
    }
}

/** iOS `StudioOverviewCommentRow`. */
@Composable
private fun StudioOverviewCommentRow(item: AO3InboxItem, onTap: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val large = isAccessibilityFontScale()
    val workTitle = item.workTitle
    val spoken = buildList<String> {
        add("Comment from ${item.commenterName}")
        if (workTitle.isNotEmpty()) add("on $workTitle")
        if (item.postedAgo.isNotEmpty()) add(item.postedAgo)
        if (item.excerpt.isNotEmpty()) add(item.excerpt)
    }.joinToString(", ")
    val showsReply = item.canReply && !item.isReplied
    val body: @Composable (Modifier) -> Unit = { modifier ->
        Row(modifier, horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.Top) {
            AO3AuthorAvatar(url = item.avatarUrl, name = item.commenterName, size = 32.dp, isCircular = true)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    buildAnnotatedString {
                        withStyle(SpanStyle(color = tokens.primaryInk, fontWeight = FontWeight.SemiBold)) { append(item.commenterName) }
                        withStyle(SpanStyle(color = tokens.secondaryInk)) {
                            if (workTitle.isNotEmpty()) append(" on $workTitle")
                            if (item.postedAgo.isNotEmpty()) append(" · ${item.postedAgo}")
                        }
                    },
                    fontSize = 13.sp, lineHeight = 18.sp, maxLines = if (large) 3 else 1, overflow = TextOverflow.Ellipsis,
                )
                if (item.excerpt.isNotEmpty()) {
                    Text(item.excerpt, color = tokens.primaryInk, fontSize = 15.sp, lineHeight = 20.sp, maxLines = 2,
                        overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
    val reply: @Composable () -> Unit = {
        Text("Reply", color = tokens.accentInk, fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold,
            modifier = Modifier.heightIn(min = 32.dp).background(StudioTonePalette.softAccentFill(tokens),
                RoundedCornerShape(50)).padding(horizontal = 12.dp, vertical = 6.dp))
    }
    val rowModifier = Modifier.fillMaxWidth().clickable(role = Role.Button, onClickLabel = "Opens Comments", onClick = onTap)
        .clearAndSetSemantics { contentDescription = spoken }.padding(vertical = 10.dp)
    if (large) {
        Column(rowModifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            body(Modifier.fillMaxWidth())
            if (showsReply) reply()
        }
    } else {
        Row(rowModifier, horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            body(Modifier.weight(1f))
            if (showsReply) reply()
        }
    }
}

/**
 * iOS's Stats glance. Android keeps no stats history yet (WRITE-11), so there is no baseline: the subtitle reads
 * "All Years" and each figure is the total, with no sparkline, as iOS shows before its first saved snapshot.
 */
@Composable
private fun StudioStatsGlanceSection(
    stats: AO3UserStats?,
    isLoading: Boolean,
    error: String?,
    onOpen: () -> Unit,
    onRetry: () -> Unit,
) {
    val tokens = LocalKudosTokens.current
    val subtitle = StudioOverviewCopy.statsSubtitle(baselineDate = null)
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        StudioSectionHeader("Stats", subtitle, "Open", "Open Stats", onOpen)
        when {
            stats != null && !stats.isEmpty -> {
                val spoken = buildList<String> {
                    add("Stats, $subtitle")
                    stats.kudos?.let { add("${StudioOverviewCopy.statsGlanceValue(it, null)} Kudos") }
                    stats.hits?.let { add("${StudioOverviewCopy.statsGlanceValue(it, null)} Hits") }
                }.joinToString(", ")
                val cards = buildList<Triple<String, String, Boolean>> {
                    stats.kudos?.let { add(Triple("Kudos", StudioOverviewCopy.statsGlanceValue(it, null), true)) }
                    stats.hits?.let { add(Triple("Hits", StudioOverviewCopy.statsGlanceValue(it, null), false)) }
                }
                val large = isAccessibilityFontScale()
                Column(
                    Modifier.fillMaxWidth().clickable(role = Role.Button, onClickLabel = "Opens the Stats section", onClick = onOpen)
                        .clearAndSetSemantics { contentDescription = spoken },
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    cards.chunked(if (large) 1 else 2).forEach { row ->
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            row.forEach { (title, value, accented) ->
                                Column(Modifier.weight(1f).subjectPanel().padding(12.dp),
                                    verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                    Text(title, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
                                    Text(value, color = if (accented) tokens.accentInk else tokens.primaryInk, fontSize = 22.sp,
                                        lineHeight = 28.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                                }
                            }
                            if (row.size == 1 && !large) Spacer(Modifier.weight(1f))
                        }
                    }
                }
            }
            isLoading -> PanelRow(padding = 14.dp) {
                CircularProgressIndicator(Modifier.size(18.dp), color = tokens.scopePalette.controlInk, strokeWidth = 2.dp)
                Text("Loading stats…", color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
            }
            error != null -> PanelColumn(padding = 14.dp, spacing = 8.dp) {
                Text(error, color = tokens.secondaryInk, fontSize = 13.sp, lineHeight = 18.sp)
                Text("Try Again", color = tokens.accentInk, fontSize = 13.sp, lineHeight = 18.sp,
                    fontWeight = FontWeight.SemiBold, modifier = Modifier.clickable(role = Role.Button, onClick = onRetry))
            }
            else -> Text(
                "AO3 has no posted-work statistics yet.", color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp,
                modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(SubjectMetrics.cornerRadius)).subjectPanel()
                    .clickable(role = Role.Button, onClick = onOpen)
                    .clearAndSetSemantics { contentDescription = "Stats, no posted-work statistics yet. Open Stats" }
                    .padding(14.dp),
            )
        }
    }
}

// endregion

// region Recent

@Composable
private fun StudioRecentSection(
    entries: List<StudioRecentEntry>,
    isSignedIn: Boolean,
    now: Instant,
    actions: StudioOverviewActions,
) {
    val title = if (isSignedIn) "Recent" else "Documents"
    val subtitle = if (isSignedIn || entries.isEmpty()) null else "${entries.size}"
    val actionTitle = if (isSignedIn) "All Documents" else "All"
    val showsNewTile = !isSignedIn || entries.isEmpty()
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.padding(horizontal = SubjectMetrics.accountGutter)) {
            StudioSectionHeader(title, subtitle, actionTitle, "Open all documents") {
                actions.onSelectSection(StudioSection.Documents)
            }
        }
        Row(
            Modifier.fillMaxWidth().horizontalScroll(rememberScrollState())
                .padding(horizontal = SubjectMetrics.accountGutter, vertical = 2.dp),
            horizontalArrangement = Arrangement.spacedBy(14.dp),
            verticalAlignment = Alignment.Top,
        ) {
            entries.forEach { entry ->
                StudioRecentPaperCard(entry, now) {
                    when (val action = entry.action) {
                        is StudioRecentEntry.Action.Local -> actions.onOpenLocalDocument(action.target)
                        is StudioRecentEntry.Action.AO3Draft -> actions.onOpenAO3Draft(action.workID)
                        is StudioRecentEntry.Action.AO3Work -> actions.onOpenAO3Work(action.work)
                    }
                }
            }
            if (showsNewTile) StudioNewDocumentPaperTile(actions.onStartNewDocument)
        }
    }
}

@Composable
private fun paperCardSize(): Pair<androidx.compose.ui.unit.Dp, androidx.compose.ui.unit.Dp> {
    val scale = LocalDensity.current.fontScale
    // iOS `@ScaledMetric` 112×146, clamped at 168×196.
    return minOf(112f * scale, 168f).dp to minOf(146f * scale, 196f).dp
}

/** iOS `StudioRecentPaperCard`: a small page with the title and ruled lines, then the title and meta under it. */
@Composable
private fun StudioRecentPaperCard(entry: StudioRecentEntry, now: Instant, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val (width, height) = paperCardSize()
    val meta = StudioOverviewCopy.recentMetaLine(entry.subtitle, entry.editedAt, entry.editedFallback, now)
    val lineColor = when (tokens.theme) {
        io.github.cidy02.kudos.ui.subject.ReaderTheme.Light -> Color(0.851f, 0.831f, 0.784f)
        io.github.cidy02.kudos.ui.subject.ReaderTheme.Sepia -> Color(0.74f, 0.67f, 0.56f).copy(alpha = 0.6f)
        else -> tokens.glassStroke(0.24)
    }
    val shape = RoundedCornerShape(6.dp)
    Column(
        Modifier.width(width).clickable(role = Role.Button, onClick = onClick)
            .clearAndSetSemantics { contentDescription = "${entry.title}, $meta" },
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Column(
            Modifier.width(width).height(height).background(StudioTonePalette.paperBackground(tokens.theme), shape)
                .border(0.5.dp, StudioTonePalette.paperBorder(tokens.theme), shape).padding(horizontal = 9.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            Text(entry.title, color = tokens.primaryInk, fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold,
                fontSize = 10.sp, lineHeight = 13.sp, maxLines = 3, overflow = TextOverflow.Ellipsis)
            entry.lineWidths.forEach { fraction ->
                Box(Modifier.fillMaxWidth(fraction.toFloat()).height(3.dp).background(lineColor, RoundedCornerShape(2.dp)))
            }
        }
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(entry.title, color = tokens.primaryInk, fontSize = 13.sp, lineHeight = 18.sp, fontWeight = FontWeight.SemiBold,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(meta, color = tokens.secondaryInk, fontSize = 12.sp, lineHeight = 16.sp, maxLines = 1,
                overflow = TextOverflow.Ellipsis)
        }
    }
}

/** iOS `StudioNewDocumentPaperTile`: a dashed page with a plus. */
@Composable
private fun StudioNewDocumentPaperTile(onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val (width, height) = paperCardSize()
    val dash = tokens.glassStroke(0.32)
    Column(
        Modifier.width(width).height(height).clip(RoundedCornerShape(6.dp))
            .drawWithContent {
                drawContent()
                val strokeWidth = 1.5.dp.toPx()
                drawRoundRect(dash, topLeft = Offset(strokeWidth / 2, strokeWidth / 2),
                    size = Size(size.width - strokeWidth, size.height - strokeWidth),
                    cornerRadius = androidx.compose.ui.geometry.CornerRadius(6.dp.toPx()),
                    style = Stroke(strokeWidth, pathEffect = PathEffect.dashPathEffect(floatArrayOf(5.dp.toPx(), 4.dp.toPx()))))
            }
            .clickable(role = Role.Button, onClickLabel = "Creates a new local document on this $EditorThisDeviceName",
                onClick = onClick)
            .semantics(mergeDescendants = true) { contentDescription = "New Document" }
            .padding(10.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterVertically),
    ) {
        Icon(Icons.Outlined.Add, contentDescription = null, tint = tokens.accentInk, modifier = Modifier.size(26.dp))
        Text("New Document", color = tokens.accentInk, fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold,
            textAlign = TextAlign.Center, modifier = Modifier.clearAndSetSemantics {})
    }
}

// endregion

// region Manage and share

/**
 * iOS `manageSection` (signed in): Requests, Series, Collections & Challenges, Gifts. Requests and Gifts have no Android
 * screen yet, so their rows are left out until they do.
 */
@Composable
private fun StudioManageSection(seriesCount: String?, collectionsCount: String?, actions: StudioOverviewActions) {
    val rows = buildList<Triple<String, String?, () -> Unit>> {
        actions.onOpenRequests?.let { add(Triple("Requests", null, it)) }
        add(Triple("Series", seriesCount, actions.onOpenSeries))
        add(Triple("Collections & Challenges", collectionsCount, actions.onOpenCollections))
        actions.onOpenGifts?.let { add(Triple("Gifts", null, it)) }
    }
    Column(Modifier.semantics { contentDescription = "Manage" }) {
        rows.forEachIndexed { index, (title, count, action) ->
            if (index > 0) SubjectRowSeparator(inset = 36.dp)
            ManageRow(title, count, action)
        }
    }
}

@Composable
private fun ManageRow(title: String, count: String?, onClick: () -> Unit) {
    val tokens = LocalKudosTokens.current
    val icon = when (title) {
        "Series" -> Icons.AutoMirrored.Outlined.List
        else -> Icons.Outlined.Layers
    }
    Row(
        Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(role = Role.Button, onClick = onClick)
            .clearAndSetSemantics { contentDescription = count?.let { "$title, $it" } ?: title }
            .padding(vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(icon, contentDescription = null, tint = tokens.accentInk, modifier = Modifier.width(22.dp))
        Text(title, color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp, modifier = Modifier.weight(1f))
        count?.let { Text(it, color = tokens.secondaryInk, fontSize = 17.sp, lineHeight = 22.sp) }
        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = tokens.tertiaryInk, modifier = Modifier.size(16.dp))
    }
}

/** iOS `signedOutShareCard` (`Studio-Offline`). */
@Composable
private fun StudioSignedOutShareCard(onSignIn: () -> Unit) {
    val tokens = LocalKudosTokens.current
    Column(
        Modifier.fillMaxWidth().subjectPanel(cornerRadius = 18.dp, isFilled = false).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Text("Ready to share it?", color = tokens.primaryInk, fontSize = 17.sp, lineHeight = 22.sp,
            fontWeight = FontWeight.Bold, modifier = Modifier.semantics { heading() })
        Text("Sign in to AO3 to post your documents, save AO3 drafts, answer comments and follow your stats. " +
            "Writing, editing and goals work without an account.",
            color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp)
        val shape = subjectControlShape()
        Text("Sign In to AO3", color = tokens.accentInk, fontSize = 16.sp, lineHeight = 21.sp, fontWeight = FontWeight.SemiBold,
            modifier = Modifier.heightIn(min = 40.dp).clip(shape).background(StudioTonePalette.softAccentFill(tokens), shape)
                .clickable(role = Role.Button, onClick = onSignIn).padding(horizontal = 16.dp, vertical = 8.dp))
    }
}

/** iOS `sectionHeader`: a bold title with an optional subtitle, and a text action that stacks at large sizes. */
@Composable
private fun StudioSectionHeader(
    title: String,
    subtitle: String?,
    actionTitle: String?,
    actionLabel: String?,
    action: (() -> Unit)?,
) {
    val tokens = LocalKudosTokens.current
    val large = isAccessibilityFontScale()
    val heading: @Composable (Modifier) -> Unit = { modifier ->
        Row(modifier, horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.Bottom) {
            Text(title, color = tokens.primaryInk, fontSize = 20.sp, lineHeight = 25.sp, fontWeight = FontWeight.Bold,
                modifier = Modifier.semantics { heading() })
            subtitle?.let {
                Text(it, color = tokens.secondaryInk, fontSize = 15.sp, lineHeight = 20.sp, maxLines = if (large) 2 else 1,
                    overflow = TextOverflow.Ellipsis)
            }
        }
    }
    val button: @Composable () -> Unit = {
        if (actionTitle != null && action != null) {
            Text(actionTitle, color = tokens.accentInk, fontSize = 17.sp, lineHeight = 22.sp,
                modifier = Modifier.clickable(role = Role.Button, onClick = action)
                    .semantics { contentDescription = actionLabel ?: actionTitle }.padding(vertical = 4.dp))
        }
    }
    if (large) {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            heading(Modifier)
            button()
        }
    } else {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Bottom) {
            heading(Modifier.weight(1f))
            button()
        }
    }
}

@Composable
private fun PanelRow(padding: androidx.compose.ui.unit.Dp = 16.dp, content: @Composable () -> Unit) {
    Row(Modifier.fillMaxWidth().subjectPanel().padding(padding), horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically) { content() }
}

@Composable
private fun PanelColumn(
    padding: androidx.compose.ui.unit.Dp = 16.dp,
    spacing: androidx.compose.ui.unit.Dp = 10.dp,
    content: @Composable ColumnScope.() -> Unit,
) {
    Column(Modifier.fillMaxWidth().subjectPanel().padding(padding), verticalArrangement = Arrangement.spacedBy(spacing),
        content = content)
}

// endregion
