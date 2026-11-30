import Foundation

/// How a token count is written, on the Token usage page and in the chat (Android UsageCopy.tokens):
/// up to 9 999 as it is; above, three significant digits rounded half up without trailing zeros,
/// in 萬 and 億 for Chinese (1.23 萬, 12.3 萬, 1235 萬, 1.5 億) and K, M and B for English (12.3K, 1.5M).
public enum TokenAmount {
    public static func text(_ count: Int64, chinese: Bool) -> String {
        let count = max(0, count)
        if count < 10_000 { return String(count) }
        if chinese {
            let wan = significant(count, 10_000)
            // Rounding up to 10 000 萬 is written in 億.
            if wan.digits < 10_000 * power(wan.decimals) { return written(wan) + " 萬" }
            return written(significant(count, 100_000_000)) + " 億"
        }
        for (unit, size) in [("K", Int64(1_000)), ("M", 1_000_000), ("B", 1_000_000_000)] {
            let value = significant(count, size)
            if value.digits < 1_000 * power(value.decimals) || unit == "B" { return written(value) + unit }
        }
        return String(count)
    }

    /// count / unit to three significant digits: the decimals follow the unrounded value, as Android's
    /// round3; the value is digits / 10^decimals.
    private static func significant(_ count: Int64, _ unit: Int64) -> (digits: Int64, decimals: Int) {
        let decimals = count < 10 * unit ? 2 : count < 100 * unit ? 1 : 0
        var exact = Decimal(count) * Decimal(power(decimals)) / Decimal(unit)
        var whole = Decimal()
        NSDecimalRound(&whole, &exact, 0, .plain)
        return (NSDecimalNumber(decimal: whole).int64Value, decimals)
    }

    private static func written(_ value: (digits: Int64, decimals: Int)) -> String {
        var (digits, decimals) = value
        while decimals > 0 && digits % 10 == 0 { digits /= 10; decimals -= 1 }
        guard decimals > 0 else { return String(digits) }
        let fraction = String(digits % power(decimals))
        return String(digits / power(decimals)) + "." + String(repeating: "0", count: decimals - fraction.count) + fraction
    }

    private static func power(_ decimals: Int) -> Int64 { decimals == 2 ? 100 : decimals == 1 ? 10 : 1 }
}
