package com.wangzan101.mika.woowbot

import java.nio.file.Files
import java.util.UUID
import org.junit.Assert.*
import org.junit.Test

class BotNativeWorkspaceStagingTest {
    @Test fun cleansAbandonedGenerationsWithoutTouchingLiveOnesOrFollowingSymlinks() {
        val root = Files.createTempDirectory("workspace-root")
        val outside = Files.createTempDirectory("workspace-outside")
        try {
            val keep = Files.write(outside.resolve("important"), "untouched".toByteArray())
            val unrelated = Files.createDirectory(root.resolve("unrelated"))
            val stale = Files.createDirectory(root.resolve("workspace-${UUID.randomUUID()}"))
            Files.createFile(stale.resolve(".owner-lock"))
            Files.write(stale.resolve("abandoned"), "test".toByteArray())
            Files.createSymbolicLink(stale.resolve("link"), outside)
            val namedLink = root.resolve("workspace-${UUID.randomUUID()}")
            Files.createSymbolicLink(namedLink, outside)
            BotNativeWorkspaceStaging.create(root).use { live ->
                Files.write(live.directory.resolve("in-progress"), "test".toByteArray())
                assertEquals(1, BotNativeWorkspaceStaging.cleanAbandoned(root))
                assertTrue(Files.exists(live.directory.resolve("in-progress")))
                assertTrue(Files.exists(keep)); assertTrue(Files.exists(unrelated))
                assertTrue(Files.isSymbolicLink(namedLink)); assertFalse(Files.exists(stale))
            }
            assertEquals(0, BotNativeWorkspaceStaging.cleanAbandoned(root))
        } finally { root.toFile().deleteRecursively(); outside.toFile().deleteRecursively() }
    }
}
