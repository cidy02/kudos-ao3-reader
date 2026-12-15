package io.github.cidy02.kudos.data.local

import java.io.File
import org.junit.Test

/** Temporary (DATA-2): copies the KSP-exported schema 17 into the uploaded reports so it can be committed. */
class Data2SchemaProbeTest {
    @Test
    fun copyGeneratedSchema17IntoReports() {
        val schema = File("schemas/io.github.cidy02.kudos.data.local.KudosDatabase/17.json")
        val target = File("build/reports/data2-schema/17.json")
        target.parentFile.mkdirs()
        schema.copyTo(target, overwrite = true)
    }
}
