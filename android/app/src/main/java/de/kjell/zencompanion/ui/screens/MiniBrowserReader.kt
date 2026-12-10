package de.kjell.zencompanion.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import de.kjell.zencompanion.R
import de.kjell.zencompanion.ui.browser.ReaderArticle
import de.kjell.zencompanion.ui.browser.ReaderBlock
import de.kjell.zencompanion.ui.browser.ReaderFind
import de.kjell.zencompanion.ui.theme.LocalZenColors
import de.kjell.zencompanion.ui.theme.ZenType

/**
 * The page as plain text, over the web pane and under the bar (port of iOS
 * `ReaderView`). The page stays loaded underneath, so closing it is instant.
 * While the find bar is open, [find] marks its matches in the text.
 */
@Composable
internal fun MiniBrowserReader(
    article: ReaderArticle,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
    find: ReaderFind? = null,
) {
    val colors = LocalZenColors.current
    val blocks = remember(article) { article.shownBlocks() }
    val marks = remember(find) { FindMarks(find) }
    val listState = rememberLazyListState()

    // The highlighted match comes into view as the bar steps to it.
    // shortcut: scrolls to the top of the item that holds the match, so a
    // match deep in a block taller than the screen stays below the fold;
    // scroll by the text's layout if such blocks turn up.
    val target = find?.activeMatch
    LaunchedEffect(target) {
        val match = target ?: return@LaunchedEffect
        val item = if (match.text < ReaderFind.HEADER_TEXTS) 0 else match.text - ReaderFind.HEADER_TEXTS + 1
        listState.animateScrollToItem(item)
    }

    LazyColumn(
        state = listState,
        modifier = modifier
            .fillMaxSize()
            .background(colors.background),
        contentPadding = PaddingValues(horizontal = 22.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        item(key = "reader-header") {
            ReaderHeader(article = article, marks = marks, onClose = onClose)
        }
        itemsIndexed(blocks, key = { index, _ -> "reader-$index" }) { index, block ->
            ReaderBlockView(block, marks.text(block.text, ReaderFind.HEADER_TEXTS + index))
        }
        item(key = "reader-footer") {
            Spacer(Modifier.height(20.dp))
        }
    }
}

@Composable
private fun ReaderHeader(article: ReaderArticle, marks: FindMarks, onClose: () -> Unit) {
    val colors = LocalZenColors.current
    Column {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                text = marks.text(article.site.ifEmpty { article.title }, 0),
                style = ZenType.rounded(12, FontWeight.SemiBold),
                color = colors.ink.copy(alpha = 0.45f),
                maxLines = 1,
                modifier = Modifier.weight(1f),
            )
            Spacer(Modifier.width(8.dp))
            IconButton(
                onClick = onClose,
                shapes = IconButtonDefaults.shapes(shape = CircleShape),
                colors = IconButtonDefaults.iconButtonColors(containerColor = colors.lift),
            ) {
                Icon(
                    imageVector = Icons.Outlined.Close,
                    contentDescription = stringResource(R.string.common_done),
                    tint = colors.ink.copy(alpha = 0.6f),
                )
            }
        }
        if (article.title.isNotEmpty()) {
            Text(
                text = marks.text(article.title, 1),
                style = ZenType.rounded(26, FontWeight.Bold),
                color = colors.ink,
                modifier = Modifier.padding(top = 10.dp),
            )
        }
        if (article.byline.isNotEmpty()) {
            Text(
                text = marks.text(article.byline, 2),
                style = ZenType.rounded(13, FontWeight.Medium),
                color = colors.ink.copy(alpha = 0.5f),
                modifier = Modifier.padding(top = 6.dp),
            )
        }
    }
}

@Composable
private fun ReaderBlockView(block: ReaderBlock, text: AnnotatedString) {
    val colors = LocalZenColors.current
    when (block.kind) {
        "h1", "h2" -> Text(
            text = text,
            style = ZenType.rounded(20, FontWeight.SemiBold),
            color = colors.ink,
        )

        "h3", "h4", "h5", "h6" -> Text(
            text = text,
            style = ZenType.rounded(17, FontWeight.SemiBold),
            color = colors.ink,
        )

        "blockquote" -> Box(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 14.dp),
        ) {
            Box(
                modifier = Modifier
                    .align(Alignment.CenterStart)
                    .width(2.dp)
                    .height(24.dp)
                    .background(colors.ink.copy(alpha = 0.25f)),
            )
            Text(
                text = text,
                style = ZenType.rounded(16, FontWeight.Normal).copy(fontStyle = FontStyle.Italic),
                color = colors.ink.copy(alpha = 0.7f),
                modifier = Modifier.padding(start = 14.dp),
            )
        }

        "pre" -> Text(
            text = text,
            style = ZenType.rounded(13, FontWeight.Normal).copy(fontFamily = FontFamily.Monospace),
            color = colors.ink.copy(alpha = 0.85f),
            modifier = Modifier
                .fillMaxWidth()
                .background(colors.lift, RoundedCornerShape(10.dp))
                .padding(12.dp),
        )

        "li" -> Row(modifier = Modifier.fillMaxWidth()) {
            Text(
                text = "•",
                style = ZenType.rounded(15, FontWeight.Bold),
                color = colors.ink.copy(alpha = 0.6f),
            )
            Spacer(Modifier.width(9.dp))
            Text(
                text = text,
                style = ZenType.rounded(17, FontWeight.Normal),
                color = colors.ink.copy(alpha = 0.9f),
            )
        }

        else -> Text(
            text = text,
            style = ZenType.rounded(17, FontWeight.Normal).copy(lineHeight = 25.sp),
            color = colors.ink.copy(alpha = 0.9f),
        )
    }
}

/**
 * The find bar's matches, sorted by the text they are in, so each text marks
 * its own without going through all of them.
 */
private class FindMarks(find: ReaderFind?) {
    private val active = find?.activeMatch
    private val byText = find?.matches.orEmpty().groupBy { it.text }

    /** Text number [index] (see [ReaderFind.texts]) with its matches marked. */
    fun text(text: String, index: Int): AnnotatedString {
        val matches = byText[index] ?: return AnnotatedString(text)
        return buildAnnotatedString {
            append(text)
            matches.forEach { match ->
                addStyle(if (match == active) ActiveMatchStyle else MatchStyle, match.start, match.end)
            }
        }
    }
}

// The page's own find colours: yellow for every match, orange for the one the
// bar is on, with dark ink on both in either mode so the word stays readable.
private val MatchStyle = SpanStyle(color = Color.Black, background = Color(0xFFFFEB3B))
private val ActiveMatchStyle = SpanStyle(color = Color.Black, background = Color(0xFFFF9632))
