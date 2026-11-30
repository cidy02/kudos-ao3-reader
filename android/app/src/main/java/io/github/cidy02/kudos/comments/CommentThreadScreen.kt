package io.github.cidy02.kudos.comments

import kotlinx.coroutines.launch
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.app.ProvidePushedShellChrome
import io.github.cidy02.kudos.network.ao3.comments.AO3Comment
import io.github.cidy02.kudos.ui.subject.SubjectHeaderBlock
import io.github.cidy02.kudos.ui.subject.SubjectPalette
import io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale
import io.github.cidy02.kudos.ui.subject.subjectScreenWash

/**
 * AO3's Thread / Parent Thread page natively (iOS `CommentThreadScreen.swift`).
 * Shows one comment and everything under it, fully expanded.
 */
@Composable
fun CommentThreadScreen(
    root: AO3Comment?,
    workTitle: String,
    workAuthors: List<String>,
    workAuthorUsernames: List<String>,
    palette: SubjectPalette,
    handlers: CommentThreadHandlers,
    onBack: () -> Unit
) {
    BackHandler(onBack = onBack)

    val swipeTracker = remember { CommentSwipeTracker() }

    val rows = remember(root) {
        if (root == null) emptyList()
        else {
            val rootId = root.numericId ?: 0L
            CommentConversationBuilder.rows(
                roots = listOf(root),
                repliesByRoot = mapOf(rootId to CommentThreadGeometry.flattenedReplies(root)),
                expandedRootIds = setOf(rootId),
                visibleReplyCounts = mapOf(rootId to Int.MAX_VALUE),
                maxDepth = Int.MAX_VALUE
            // No fold here, as iOS (`collapse: nil`): this screen exists to show one thread whole.
            ).map { it.copy(collapse = null) }
        }
    }

    // iOS `focus(_:proxy:)`: a comment already in this thread is scrolled to, not opened as a
    // narrower thread; one above it (Parent Thread) leaves for the list, which opens it (A63 F25).
    val listState = androidx.compose.foundation.lazy.rememberLazyListState()
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    val threadHandlers = remember(handlers, rows) {
        handlers.copy(onFocusThread = { target ->
            val index = rows.indexOfFirst { it.item.actionableComment?.numericId == target }
            if (index >= 0) scope.launch { listState.animateScrollToItem(index + 1) }
            else handlers.onFocusThread(target)
        })
    }

    val parentId = root?.parentCommentId
    ProvidePushedShellChrome(
        hasSubjectHeader = true,
        hideTabBar = true,
        onBack = onBack,
        trailingContent = parentId?.let { id ->
            { TextButton(onClick = { threadHandlers.onFocusThread(id) }) { Text("Parent Thread") } }
        }
    )

    BoxWithConstraints(
        modifier = Modifier
            .fillMaxSize()
            .subjectScreenWash(palette, 480.dp)
    ) {
        val containerWidth = maxWidth
        LazyColumn(
            state = listState,
            modifier = Modifier.fillMaxSize()
        ) {
            item {
                SubjectHeaderBlock(
                    kicker = workTitle,
                    kickerMaxLines = if (isAccessibilityFontScale()) 2 else 1,
                    title = "Thread",
                    palette = palette,
                    // Below the floating back circle, as Comments and every pushed subject screen
                    // (it sat under the status bar with the back arrow over "Thread").
                    modifier = Modifier.padding(
                        top = androidx.compose.foundation.layout.WindowInsets.systemBars
                            .asPaddingValues().calculateTopPadding() + 56.dp
                    )
                )
            }

            if (root == null) {
                item {
                    ContentUnavailableView(
                        title = "Thread Unavailable",
                        description = "This comment is no longer on this page. Go back to Comments to continue.",
                        palette = palette,
                        modifier = Modifier.padding(top = 32.dp)
                    )
                }
            } else {
                items(
                    items = rows,
                    key = { it.id }
                ) { row ->
                    CommentConversationRow(
                        row = row,
                        workAuthors = workAuthors,
                        workAuthorUsernames = workAuthorUsernames,
                        palette = palette,
                        handlers = threadHandlers,
                        swipeTracker = swipeTracker,
                        onExpand = {},
                        onContinueThread = {},
                        onToggleCollapse = {},
                        containerWidth = containerWidth
                    )
                }
            }

            item {
                Box(Modifier.padding(bottom = 64.dp))
            }
        }
    }
}
