// What the scenarios cannot reach, because their driver awaits every step: an app that does not.
//
//   node --test conformance/reference-client/

import { test } from "node:test"
import assert from "node:assert/strict"
import { ReferenceClient } from "./client.mjs"

// The network as a delay, answering every batch with 202.
class SlowClient extends ReferenceClient {
  sent = []
  requests = []
  async send(batch) {
    await new Promise((resolve) => setTimeout(resolve, 50))
    this.sent.push(...batch)
    this.requests.push(batch)
    return "remove"
  }
}

function client() {
  return new SlowClient({
    apiKey: "pk_live_test",
    endpoint: "http://unused",
    clock: { now: () => Date.now() },
    disk: {},
    device: { platform: "web", appVersion: "1.0.0", osVersion: "1", model: "test", locale: "en-US", timezone: "Asia/Dhaka" },
  })
}

test("a call made just after reset(), not awaited, goes out as the person who signed in next", async () => {
  const c = client()
  await c.start()
  await c.identify("alice")
  c.track("alice_event")
  c.reset()
  c.track("after_reset")
  c.identify("bob")
  c.track("bob_purchase")
  while (!c.sent.some((e) => e.event === "bob_purchase")) await new Promise((r) => setTimeout(r, 20))
  await c.flush()

  const byName = Object.fromEntries(c.sent.filter((e) => e.type !== "identify").map((e) => [e.event, e]))
  assert.equal(byName.alice_event.user_id, "alice")
  assert.equal(byName.after_reset.user_id ?? null, null)
  assert.equal(byName.bob_purchase.user_id, "bob")
  // The id reset made is the one Bob signs in on: no second reset.
  assert.equal(byName.bob_purchase.anonymous_id, byName.after_reset.anonymous_id)
})

test("the leaving person's events go in requests of their own, even when a flush is already under way", async () => {
  const c = client()
  await c.start()
  c.identify("alice") // its flush is still out while the rest happens
  c.track("alice_1")
  c.track("alice_2")
  c.reset()
  c.track("anonymous_1")
  c.identify("bob")
  c.track("bob_1")
  while (!c.sent.some((e) => e.event === "bob_1")) await new Promise((r) => setTimeout(r, 20))
  await c.flush()

  // Whatever Alice did is sent with nothing that came after she signed out. (Anonymous events and
  // the sign-in that follows them may share a request: that is an ordinary sign-in.)
  const aliceRequests = c.requests.filter((r) => r.some((e) => e.user_id === "alice"))
  assert.ok(aliceRequests.length > 0)
  for (const request of aliceRequests) {
    assert.ok(request.every((e) => e.user_id === "alice"), JSON.stringify(request.map((e) => [e.event ?? e.type, e.user_id])))
  }
})
