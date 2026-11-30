package com.wangzan101.mika.woowtech

import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import com.wangzan101.mika.R

/** Geist 1.9.2, SIL OFL 1.1; Chinese glyphs fall back to Android's system font. */
internal object BrandChatFont {
    val sans: FontFamily? = FontFamily(
        Font(R.font.geist_regular, FontWeight.Normal),
        Font(R.font.geist_medium, FontWeight.Medium),
        Font(R.font.geist_semibold, FontWeight.SemiBold),
    )
}
