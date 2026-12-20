package io.github.cidy02.kudos.reader.settings

import io.github.cidy02.kudos.core.model.ReaderPageTurnStyle

/** What a directional turn looks like on Android (READ-10). */
enum class ReaderPageTransition {
    /** The page changes at once. */
    None,

    /** Readium's own animated turn (`goForward(animated = true)`). */
    Slide,

    /** A cross-dissolve from the old page to the new one, drawn by the reader host. */
    Fade
}

/**
 * iOS `ReaderPageTurnPolicy` (Features/Reader/ReaderStyle.swift): whether a directional turn (edge
 * tap, arrow or space, `goForward` / `goBackward`) animates, and how.
 *
 * Locator seeks (Contents, search, the slider, Read Aloud) are a different path and never consult
 * this; they stay unanimated or keep their own call site's choice.
 */
object ReaderPageTurnPolicy {
    /**
     * iOS `animatedTransition(style:readingMode:reduceMotion:)`, unchanged: Slide animates in paged
     * mode, Fast Fade and Curl animate in paged mode unless Reduce Motion is on, None never, and
     * scroll mode is instant. [reduceMotion] is Android's "Remove animations".
     */
    fun animatedTransition(style: ReaderPageTurnStyle, scroll: Boolean, reduceMotion: Boolean): Boolean =
        when (style) {
            ReaderPageTurnStyle.Slide -> !scroll
            ReaderPageTurnStyle.Fade, ReaderPageTurnStyle.Curl -> !scroll && !reduceMotion
            ReaderPageTurnStyle.None -> false
        }

    /**
     * How Android draws a turn [animatedTransition] allows. iOS's Readium fork turns a Slide asked
     * for under Reduce Motion into a Fast Fade; this does the same. Curl has no renderer here, so a
     * Curl chosen on iOS slides (READ-10 decision).
     */
    fun transition(style: ReaderPageTurnStyle, scroll: Boolean, reduceMotion: Boolean): ReaderPageTransition {
        if (!animatedTransition(style, scroll, reduceMotion)) return ReaderPageTransition.None
        return when (style) {
            ReaderPageTurnStyle.Slide, ReaderPageTurnStyle.Curl ->
                if (reduceMotion) ReaderPageTransition.Fade else ReaderPageTransition.Slide
            ReaderPageTurnStyle.Fade -> ReaderPageTransition.Fade
            ReaderPageTurnStyle.None -> ReaderPageTransition.None
        }
    }
}
