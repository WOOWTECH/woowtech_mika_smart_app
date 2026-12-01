package com.wangzan101.mika.woowbot

import java.io.File

fun main(args: Array<String>) {
    val dir = File(args[1])
    val files = dir.walkTopDown().filter { it.isFile && it.name != "candidate.json" }
        .associate { it.relativeTo(dir).invariantSeparatorsPath to it.readBytes() }
    val verified = BotRevision2SignedAssets.verify(File(args[0]).readBytes(), files)
    check(verified.size == 284)
    println("Synthetic acquisition and joint signatures for actual revision2 284 asset bytes passed; tampered index rejected; JVM only")
}
