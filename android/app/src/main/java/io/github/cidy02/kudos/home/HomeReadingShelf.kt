package io.github.cidy02.kudos.home

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.key
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.library.LibraryDisplayItem
import io.github.cidy02.kudos.library.LibraryPrivacyVisibility
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.carouselCardScale
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale

private const val readingShelfTitle = "Also Reading"
private const val readingShelfLimit = 3

internal class HomeReadingShelf(items: List<LibraryDisplayItem>) {
    // Keep obscured placeholders in their reading order. Hide mode omits the work entirely.
    val ordered = items.filter {
        it.privacyVisibility != LibraryPrivacyVisibility.Hidden && !it.item.work.isDeleted
    }.let { visible ->
        val byWork = visible.associateBy { it.item.work }
        HomeSectionKind.ReadingNow.works(visible.map { it.item.work }) { true }
            .distinctBy { it.id }
            .map { byWork.getValue(it) }
    }
    val hero = ordered.firstOrNull()
    val cards = ordered.drop(1).take(readingShelfLimit)
    val moreCount = (ordered.size - 1 - cards.size).coerceAtLeast(0)
}

@Composable
internal fun HomeReadingHeader(
    title: String,
    count: Int? = null,
    onSeeAll: (() -> Unit)? = null
) {
    val tokens = LocalKudosTokens.current
    val large = isAccessibilityFontScale()
    val titleBlock: @Composable (Modifier) -> Unit = { modifier ->
        Row(modifier, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(
                text = title,
                modifier = Modifier.alignByBaseline().weight(1f, fill = false).semantics { heading() },
                color = tokens.primaryInk,
                fontSize = 20.sp,
                letterSpacing = 0.sp,
                fontWeight = FontWeight.Bold
            )
            if (count != null) {
                Text(
                    text = count.toString(),
                    modifier = Modifier.alignByBaseline().testTag("homeReadingShownCount"),
                    color = tokens.secondaryInk,
                    fontSize = 15.sp
                )
            }
        }
    }
    val seeAll: @Composable (() -> Unit) -> Unit = { open ->
        Text(
            text = "See All",
            modifier = Modifier
                .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                .clickable(role = Role.Button, onClick = open)
                .padding(vertical = 12.dp)
                .semantics { contentDescription = "See All $title" },
            color = tokens.accentInk,
            fontSize = 17.sp
        )
    }
    val inset = Modifier.fillMaxWidth().padding(horizontal = 16.dp)
    if (large) {
        Column(inset, verticalArrangement = Arrangement.spacedBy(6.dp)) {
            titleBlock(Modifier.fillMaxWidth())
            onSeeAll?.let { seeAll(it) }
        }
    } else {
        Row(inset, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            titleBlock(Modifier.weight(1f))
            onSeeAll?.let { seeAll(it) }
        }
    }
}

@Composable
internal fun HomeReadingStrip(
    shelf: HomeReadingShelf,
    onSeeAll: () -> Unit,
    card: @Composable (LibraryDisplayItem, Dp) -> Unit
) {
    if (shelf.cards.isEmpty()) return
    val baseWidth = 120.dp
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val available = (maxWidth - 32.dp).coerceAtLeast(1.dp)
        val cardWidth = (baseWidth * carouselCardScale(baseWidth)).coerceAtMost(available)
        Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
            HomeReadingHeader(
                title = readingShelfTitle,
                // iOS HomeReadingNowCount (T-551): every work under the header, not only the cards drawn;
                // up to three cards, then "+N more".
                count = shelf.cards.size + shelf.moreCount,
                onSeeAll = onSeeAll.takeIf { shelf.moreCount > 0 }
            )
            Row(
                Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 16.dp, vertical = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalAlignment = Alignment.Top
            ) {
                shelf.cards.forEach { item ->
                    key(item.item.work.id) { card(item, cardWidth) }
                }
                if (shelf.moreCount > 0) {
                    HomeReadingMoreTile(shelf.moreCount, onSeeAll, minOf(96.dp, available), cardWidth)
                }
            }
        }
    }
}

@Composable
private fun HomeReadingMoreTile(count: Int, onSeeAll: () -> Unit, width: Dp, cardWidth: Dp) {
    val tokens = LocalKudosTokens.current
    Column(
        Modifier
            .width(width)
            .heightIn(min = maxOf(166.dp, cardWidth * 1.42f + 55.dp))
            .clip(RoundedCornerShape(16.dp))
            .background(tokens.theme.cardSurface)
            .clickable(role = Role.Button, onClick = onSeeAll)
            .clearAndSetSemantics { contentDescription = "$count more in $readingShelfTitle" }
            .padding(horizontal = 4.dp, vertical = 8.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterVertically)
    ) {
        Text("+$count", color = tokens.accentInk, fontSize = 22.sp, fontWeight = FontWeight.Bold)
        Text("more", color = tokens.accentInk, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
        Icon(
            Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null,
            tint = tokens.accentInk, modifier = Modifier.size(16.dp)
        )
    }
}
