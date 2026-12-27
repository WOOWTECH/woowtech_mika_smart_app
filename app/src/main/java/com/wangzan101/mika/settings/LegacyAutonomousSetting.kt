package com.wangzan101.mika.settings

import java.io.File

/**
 * WOOWTECH fork(1227):「自主模式」(开着时连付款也不先问)拿掉了,跟上游 0.1.61 一致。
 *
 * 以前它存在 filesDir/approvals.json(`{"autonomous":true}`,更旧的版本里还有审批档位 mode 和长期授权 grants)。
 * 现在整个 App 再也不读这个文件,所以升级上来、以前开过自主模式的用户,第一个任务起就回到询问:付款一律先问。
 * 这里只是顺手把留下的旧文件(和写一半的 .tmp)删掉,免得以后有人以为它还管用;删不掉也不影响行为,下次启动再删。
 */
object LegacyAutonomousSetting {
    /** 以前存询问 / 自主的文件名(在 filesDir 底下)。 */
    const val FILE_NAME = "approvals.json"

    /** 删掉 [filesDir] 里的旧设置文件;真的删掉了至少一个时回 true。 */
    fun discard(filesDir: File): Boolean {
        var removed = false
        for (f in listOf(File(filesDir, FILE_NAME), File(filesDir, "$FILE_NAME.tmp"))) {
            if (f.isFile && f.delete()) removed = true
        }
        return removed
    }
}
