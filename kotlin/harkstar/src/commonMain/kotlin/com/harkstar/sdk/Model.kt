package com.harkstar.sdk

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

// The wire (contract §4), and what the library keeps between launches. Internal: kotlinx.serialization
// types stay out of the public API, so the Kotlin Multiplatform build exports none of them to Swift.

@Serializable
internal data class LibraryInfo(val name: String, val version: String)

/**
 * Every event carries all of it but `campaign_id` and `push_token` — except the unlink sent by a
 * `reset()` while opted out, which carries only the library and the push token (contract §10).
 */
@Serializable
internal data class Context(
    val platform: String? = null,
    val library: LibraryInfo,
    val app_version: String? = null,
    val os_version: String? = null,
    val device_model: String? = null,
    val locale: String? = null,
    val timezone: String? = null,
    val session_id: String? = null,
    val campaign_id: String? = null,
    val push_token: String? = null,
)

@Serializable
internal data class Event(
    val type: String,
    val event: String? = null,
    val message_id: String,
    val timestamp: String,
    val anonymous_id: String,
    val user_id: String? = null,
    val user_hash: String? = null,
    val properties: JsonObject? = null,
    val traits: JsonObject? = null,
    val context: Context,
)

/** An event, and when the call that made it happened — kept so the 7-day rule needs no date parsing. */
@Serializable
internal data class Queued(val at: Long, val event: Event)

@Serializable
internal data class Batch(val batch: List<Event>)

@Serializable
internal data class State(
    val anonymousId: String,
    val sessionId: String? = null,
    val userId: String? = null,
    val userHash: String? = null,
    val pushToken: String? = null,
    val campaignId: String? = null,
    val backgroundAt: Long? = null,
    /** The person's choice, once made: out (`optedOut`) or in (`optedIn`). Neither, and `startOptedOut` decides. */
    val optedOut: Boolean = false,
    val optedIn: Boolean = false,
    val recentOpens: List<String> = emptyList(),
    /** Events that start a request of their own: none before them goes in it (contract §9). */
    val requestStarts: List<String> = emptyList(),
    /**
     * A signed-in identify has been queued since the last `reset()`: the server may have this device
     * linked to someone, so a `reset()` while opted out has someone to unlink (contract §10).
     */
    val linked: Boolean = false,
    /**
     * The unlink a `reset()` while opted out sends — the one thing sent while opted out — until the
     * server confirms it or `optIn()` supersedes it. Kept here, not in the queue, which opted out is
     * always empty.
     */
    val pendingUnlink: Queued? = null,
    /**
     * The message id of a sign-out's identify queued from a device the server may have as the leaving
     * person's: if `optOut()` discards it undelivered, an unlink is held in its place.
     */
    val queuedSignOut: String? = null,
)

/** An app's properties or traits, as JSON. */
internal fun toJson(value: Any?): JsonElement = when (value) {
    null -> JsonNull
    is JsonElement -> value
    is String -> JsonPrimitive(value)
    is Boolean -> JsonPrimitive(value)
    // JSON has no NaN or infinity; written as null, as JavaScript's JSON.stringify does.
    is Double -> if (value.isFinite()) JsonPrimitive(value) else JsonNull
    is Float -> if (value.isFinite()) JsonPrimitive(value) else JsonNull
    is Number -> JsonPrimitive(value)
    is Map<*, *> -> JsonObject(value.entries.associate { (k, v) -> k.toString() to toJson(v) })
    is Iterable<*> -> JsonArray(value.map(::toJson))
    is Array<*> -> JsonArray(value.map(::toJson))
    else -> JsonPrimitive(value.toString())
}

internal fun toJsonObject(map: Map<String, Any?>): JsonObject = JsonObject(map.mapValues { (_, v) -> toJson(v) })
