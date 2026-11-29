// WOOWTECH fork: the woowtech flavor's Latin font. Not part of upstream Mika; see docs-woowtech/FORK.md.
package com.wangzan101.mika.woowtech

import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import com.wangzan101.mika.R

/**
 * woowtechbot's site sets its Latin text and digits in Geist and leaves Chinese to the system font (owner 2026-11-29: the app
 * does the same). Geist 1.9.2 from vercel/geist-font's GitHub release, only the three weights the site's chat and settings
 * use (400, 500, 600); SIL Open Font License 1.1, listed on the licenses page (BrandLicenses, assets/licenses/Geist-OFL-1.1.txt).
 * Characters Geist does not have, Chinese among them, fall back to the system fonts as on the site.
 */
object BrandFont {
    val sans: FontFamily? = FontFamily(
        Font(R.font.geist_regular, FontWeight.Normal),
        Font(R.font.geist_medium, FontWeight.Medium),
        Font(R.font.geist_semibold, FontWeight.SemiBold),
    )
}
