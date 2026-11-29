// WOOWTECH fork: the upstream flavor keeps the system font. Not part of upstream Mika; see docs-woowtech/FORK.md.
package com.wangzan101.mika.woowtech

import androidx.compose.ui.text.font.FontFamily

/** Upstream flavor: no bundled font, text stays on the system font. The woowtech flavor bundles Geist. */
object BrandFont {
    val sans: FontFamily? = null
}
