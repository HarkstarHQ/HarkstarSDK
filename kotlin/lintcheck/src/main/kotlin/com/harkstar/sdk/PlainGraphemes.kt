package com.harkstar.sdk

// The library's `expect`/`actual` pair, as one plain function: this module is not multiplatform.
internal fun graphemeCount(text: String): Int {
    val iterator = java.text.BreakIterator.getCharacterInstance()
    iterator.setText(text)
    var count = 0
    while (iterator.next() != java.text.BreakIterator.DONE) count++
    return count
}
