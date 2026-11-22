package com.harkstar.sdk

/** User-perceived characters: a Bengali conjunct or an emoji with modifiers is one. */
internal expect fun graphemeCount(text: String): Int
