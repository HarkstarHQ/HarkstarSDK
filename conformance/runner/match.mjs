// How a scenario's expectations are matched against what a library sent.
//
// An expectation is a partial copy of the request: keys it leaves out are not checked. Strings of
// the form "<…>" are patterns:
//
//   "<any>"          present, any value          "<absent>"       the key must not be there
//   "<platform>"     ios, android or web — whichever the library under test runs on
//   "<uuid>"         a UUID                       "<iso>"          an ISO-8601 time with an offset
//   "<at:+N>"        the scenario's start time plus N seconds — when the call was made
//   "<capture:x>"    remember this value as x     "<eq:x>"         equal to the value remembered as x
//   "<ne:x>"         different from x
//
// Arrays match element by element and must be the same length — unless the last expected element
// is "<...>", which allows anything after it.
//
// On a request, "same_messages_as": N says it carries exactly the message_ids of request N: a retry.

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
const ISO = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$/

export function matches(want, got, path, vars, start) {
  const problems = []
  match(want, got, path, vars, start, problems)
  return problems
}

function match(want, got, path, vars, start, problems) {
  if (typeof want === "string" && want.startsWith("<") && want.endsWith(">")) {
    return pattern(want.slice(1, -1), got, path, vars, start, problems)
  }

  if (Array.isArray(want)) {
    if (!Array.isArray(got)) return problems.push(`${path}: expected an array, got ${show(got)}`)
    const open = want[want.length - 1] === "<...>"
    const items = open ? want.slice(0, -1) : want
    if (open ? got.length < items.length : got.length !== items.length)
      problems.push(`${path}: expected ${items.length}${open ? "+" : ""} items, got ${got.length}`)
    items.forEach((w, i) => match(w, got[i], `${path}[${i}]`, vars, start, problems))
    return
  }

  if (want !== null && typeof want === "object") {
    if (got === null || typeof got !== "object") return problems.push(`${path}: expected an object, got ${show(got)}`)
    for (const [key, w] of Object.entries(want)) {
      if (w === "<absent>") {
        if (key in got) problems.push(`${path}.${key}: should be absent, was ${show(got[key])}`)
        continue
      }
      if (!(key in got)) {
        problems.push(`${path}.${key}: missing`)
        continue
      }
      match(w, got[key], `${path}.${key}`, vars, start, problems)
    }
    return
  }

  if (want !== got) problems.push(`${path}: expected ${show(want)}, got ${show(got)}`)
}

function pattern(p, got, path, vars, start, problems) {
  const [kind, arg] = p.split(":")
  const fail = (what) => problems.push(`${path}: expected ${what}, got ${show(got)}`)

  switch (kind) {
    case "any":
      return got === undefined ? fail("a value") : null
    case "platform":
      return ["ios", "android", "web"].includes(got) ? null : fail("ios, android or web")
    case "uuid":
      return UUID.test(got ?? "") ? null : fail("a UUID")
    case "iso":
      return ISO.test(got ?? "") ? null : fail("an ISO-8601 time with an offset")
    case "at": {
      const expected = start + Number(arg) * 1000
      return Date.parse(got) === expected ? null : fail(new Date(expected).toISOString())
    }
    case "capture":
      vars[arg] = got
      return null
    case "eq":
      return JSON.stringify(got) === JSON.stringify(vars[arg]) ? null : fail(`the value captured as ${arg} (${show(vars[arg])})`)
    case "ne":
      return JSON.stringify(got) !== JSON.stringify(vars[arg]) ? null : fail(`something other than ${arg} (${show(vars[arg])})`)
    default:
      return fail(`<${p}> — an unknown pattern`)
  }
}

function show(value) {
  const s = JSON.stringify(value)
  return s && s.length > 80 ? `${s.slice(0, 77)}...` : s
}
