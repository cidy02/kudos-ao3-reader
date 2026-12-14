package io.github.cidy02.kudos.home

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.os.ConfigurationCompat
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.ui.components.ChapterBarScale
import io.github.cidy02.kudos.ui.components.ChapterBars
import io.github.cidy02.kudos.ui.components.WorkReadingCardBackground
import io.github.cidy02.kudos.ui.components.generatedCoverRecipe
import io.github.cidy02.kudos.ui.components.hiddenMatureWorkSemantics
import io.github.cidy02.kudos.ui.subject.HomeStatusArrangement
import io.github.cidy02.kudos.ui.subject.HomeStatusTray
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.ReaderTheme
import io.github.cidy02.kudos.ui.subject.RevealCapsule
import io.github.cidy02.kudos.ui.subject.SelectionChrome
import io.github.cidy02.kudos.ui.subject.WorkReadingOrDownloadRing
import io.github.cidy02.kudos.ui.subject.downloadDimmed
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.works.detail.ResumeCircleAction
import io.github.cidy02.kudos.works.detail.ResumePrimaryPill
import io.github.cidy02.kudos.works.detail.VerifiedAuthorByline
import io.github.cidy02.kudos.works.detail.WorkDetailDates
import io.github.cidy02.kudos.works.rememberChapterLengths
import io.github.cidy02.kudos.works.rememberWorkEmbeddedCoverArt
import java.text.NumberFormat
import java.time.Instant
import java.util.Locale

private val heroInk = Color.White
private val heroSecondaryInk = Color.White.copy(alpha = 0.85f)

/** Home's reading card. The frame handles card taps, reveal, selection and the long-press menu. */
@Composable
fun HomeResumeHero(
    work: SavedWork,
    downloadFraction: Double?,
    obscured: Boolean,
    isSelecting: Boolean,
    isSelected: Boolean,
    modifier: Modifier = Modifier,
    now: Instant = Instant.now(),
    onResume: () -> Unit = {},
    onReadAloud: () -> Unit = {}
) {
    val tokens = LocalKudosTokens.current
    val recipe = remember(work) { work.generatedCoverRecipe() }
    val coverArt = rememberWorkEmbeddedCoverArt(work, enabled = !obscured)
    val shape = RoundedCornerShape(16.dp)
    val dim by animateFloatAsState(
        targetValue = if (downloadFraction != null && !obscured) 1f else 0f,
        animationSpec = tween(250),
        label = "heroDim"
    )
    Box(
        modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp)
            .shadow(8.dp, shape)
            .clip(shape)
            .downloadDimmed(dim)
            .hiddenMatureWorkSemantics(obscured, isSelecting, isSelected)
    ) {
        WorkReadingCardBackground(
            recipe = recipe,
            coverArt = coverArt,
            modifier = Modifier.matchParentSize().then(if (obscured) Modifier.blur(6.dp) else Modifier),
            generatedModifier = if (obscured) Modifier else Modifier.testTag("homeResumeGeneratedCover"),
            showsArt = !obscured,
            artOpacity = 0.4f
        )
        if (obscured) {
            Spacer(Modifier.height(250.dp))
            if (!isSelecting) RevealCapsule(Modifier.align(Alignment.Center))
        } else {
            // The cover stays dark in every theme, including for the shared work symbols.
            CompositionLocalProvider(
                LocalKudosTokens provides tokens.copy(theme = ReaderTheme.Dark),
                LocalTextStyle provides TextStyle(letterSpacing = 0.sp)
            ) {
                HomeResumeContent(work, downloadFraction, now, !isSelecting, onResume, onReadAloud)
            }
        }
        Box(Modifier.matchParentSize().border(0.5.dp, Color.White.copy(alpha = 0.12f), shape))
        if (isSelecting) SelectionChrome(isSelected = isSelected, shape = shape)
    }
}

@Composable
private fun HomeResumeContent(
    work: SavedWork,
    downloadFraction: Double?,
    now: Instant,
    interactive: Boolean,
    onResume: () -> Unit,
    onReadAloud: () -> Unit
) {
    val chapterLengths = rememberChapterLengths(work)
    val model = remember(work, chapterLengths, now) {
        ResumeCardModel.fromWork(work, chapterLengths?.positions, now)
    }
    val barLayout = remember(model, chapterLengths) { model.chapterBarLayout(chapterLengths) }
    val large = isAccessibilityFontScale()
    val fontScale = LocalDensity.current.fontScale
    val dial: @Composable () -> Unit = {
        WorkReadingOrDownloadRing(
            downloadFraction = downloadFraction,
            progress = model.progress ?: 0.0,
            state = "Read",
            diameter = if (large) 130.dp else 96.dp,
            tint = heroInk,
            showsZeroPercent = true,
            onGradient = true,
            downloadState = "Download"
        )
    }
    BoxWithConstraints(Modifier.fillMaxWidth().padding(16.dp)) {
        val stackActions = large || maxWidth < 280.dp * fontScale
        Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            if (large) {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    dial()
                    HomeResumeIdentity(work, large, interactive)
                }
            } else {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(14.dp)
                ) {
                    dial()
                    HomeResumeIdentity(work, large, interactive, Modifier.weight(1f))
                }
            }
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                ChapterBars(layout = barLayout, scale = ChapterBarScale.Card, onGradient = true, height = 52.dp)
                HomeResumeChapterCaption(model, stacked = large)
                model.lastReadLabel?.let { Text(it, Modifier.fillMaxWidth(), color = heroSecondaryInk, fontSize = 12.sp) }
            }
            HomeResumeActions(work, stackActions, large, interactive, onResume, onReadAloud)
        }
    }
}

@Composable
private fun HomeResumeIdentity(
    work: SavedWork,
    large: Boolean,
    interactive: Boolean,
    modifier: Modifier = Modifier
) {
    val fandom = HomeFacts.primaryFandom(work.workFandoms)
    val extraFandoms = work.workFandoms.count { it.isNotBlank() } - 1
    val locale = ConfigurationCompat.getLocales(LocalConfiguration.current)[0] ?: Locale.getDefault()
    val figures = remember(work.wordCount, work.kudos, locale) {
        val number = NumberFormat.getIntegerInstance(locale)
        buildList {
            if (work.wordCount > 0) add("${number.format(work.wordCount)} words")
            if (work.kudos > 0) add("♥ ${number.format(work.kudos)}")
        }.joinToString(" · ")
    }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        if (fandom != null) {
            val label: @Composable (Modifier) -> Unit = {
                Text(
                    fandom.uppercase(locale), it, color = heroInk.copy(alpha = 0.9f),
                    fontSize = 12.sp, fontWeight = FontWeight.SemiBold, letterSpacing = 0.8.sp,
                    maxLines = if (large) Int.MAX_VALUE else 2,
                    overflow = TextOverflow.Ellipsis
                )
            }
            val extra: @Composable () -> Unit = {
                if (extraFandoms > 0) {
                    Text("+$extraFandoms", color = heroInk, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                }
            }
            if (large) {
                label(Modifier.fillMaxWidth())
                extra()
            } else {
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    label(Modifier.weight(1f, fill = false))
                    extra()
                }
            }
            Box(Modifier.padding(top = 2.dp, bottom = 3.dp).width(14.dp).height(2.dp)
                .background(heroInk, RoundedCornerShape(1.dp)))
        }
        Text(
            work.title, color = heroInk, fontSize = 22.sp, fontFamily = FontFamily.Serif,
            fontWeight = FontWeight.SemiBold, letterSpacing = (-0.3).sp,
            maxLines = if (large) Int.MAX_VALUE else 2, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.fillMaxWidth()
        )
        VerifiedAuthorByline(
            author = work.author, identities = work.authorIdentitiesJSON,
            onGradient = true, wrapNames = large, interactive = interactive
        )
        if (figures.isNotEmpty()) Text(figures, color = heroSecondaryInk, fontSize = 13.sp)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun HomeResumeChapterCaption(model: ResumeCardModel, stacked: Boolean) {
    val place = listOf(model.displayedChapterName, model.postedLabel).filter { it.isNotBlank() }.joinToString(" · ")
    val locale = ConfigurationCompat.getLocales(LocalConfiguration.current)[0] ?: Locale.getDefault()
    val updated = model.updated.takeIf { it.isNotBlank() }?.let {
        "Updated ${WorkDetailDates.displayAbbreviatedDate(it, locale)}"
    }
    if (stacked || updated == null) {
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(place, Modifier.fillMaxWidth(), color = heroSecondaryInk, fontSize = 12.sp)
            if (updated != null) {
                Text(updated, Modifier.fillMaxWidth(), color = heroSecondaryInk, fontSize = 12.sp)
            }
        }
    } else {
        FlowRow(
            Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(place, Modifier.padding(end = 8.dp), color = heroSecondaryInk, fontSize = 12.sp)
            Text(updated, color = heroSecondaryInk, fontSize = 12.sp)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun HomeResumeActions(
    work: SavedWork,
    stacked: Boolean,
    large: Boolean,
    interactive: Boolean,
    onResume: () -> Unit,
    onReadAloud: () -> Unit
) {
    val status: @Composable () -> Unit = {
        HomeStatusTray(
            rating = work.rating,
            categories = work.workCategories,
            warnings = work.workWarnings,
            isComplete = work.knownCompletion,
            arrangement = HomeStatusArrangement.Strip,
            tileSize = 22.dp,
            announces = true,
            backed = false
        )
    }
    val controls: @Composable () -> Unit = {
        ResumeCircleAction(
            icon = Icons.AutoMirrored.Filled.VolumeUp,
            accessibilityLabel = "Read Aloud",
            enabled = interactive,
            badge = null,
            badgeInk = heroInk,
            onClick = onReadAloud
        )
        ResumePrimaryPill(
            actionTitle = "Resume",
            spokenTitle = "Resume",
            ink = LocalKudosTokens.current.accent,
            isBusy = false,
            labelSize = 17.sp,
            enabled = interactive,
            accessible = large,
            onClick = onResume,
            stackIcon = large
        )
    }
    if (stacked) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            status()
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
                itemVerticalAlignment = Alignment.CenterVertically
            ) { controls() }
        }
    } else {
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            status()
            Spacer(Modifier.weight(1f))
            controls()
        }
    }
}
