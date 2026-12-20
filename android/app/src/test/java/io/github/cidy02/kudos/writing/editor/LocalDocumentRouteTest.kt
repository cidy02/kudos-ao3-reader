package io.github.cidy02.kudos.writing.editor

import io.github.cidy02.kudos.app.Routes
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The local-document route: pushed chrome, no tab bar, and its arguments encoded. */
class LocalDocumentRouteTest {
    @Test fun theLocalDocumentRouteHidesTheTabBarAndEncodesItsArguments() {
        assertTrue(Routes.hasSubjectHeader(Routes.LocalDocument))
        assertTrue(Routes.hidesTabBar(Routes.LocalDocument))
        assertEquals("Document", Routes.titleFor(Routes.LocalDocument))
        assertEquals("writing-local-document?workId=&chapterId=&title=", Routes.localDocument())
        assertEquals(
            "writing-local-document?workId=0F8E2C1A-0000-4000-8000-000000000001&chapterId=&title=Tide%20%26%20Salt%3F",
            Routes.localDocument(workId = "0F8E2C1A-0000-4000-8000-000000000001", title = "Tide & Salt?"),
        )
        assertTrue(Routes.hidesTabBar(Routes.localDocument(title = "x")))
    }
}
