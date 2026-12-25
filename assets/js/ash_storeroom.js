// The browser's part of an embedded page. See docs/embedded-pages.md.
//
//     import {start, params, hooks} from "ash_storeroom"
//
//     const liveSocket = new LiveSocket("/live", Socket, {
//       params: () => ({...params()}),
//       hooks: {...hooks},
//     })
//     start(liveSocket)
//
// Your page must load Shopify's App Bridge before this script.

// Pages run inside the Shopify admin's frame, where browsers drop our cookies.
// Shopify's ID token signs each live connection in instead. It lives about a
// minute, and LiveView reads `params` at once on every connect and reconnect,
// so we keep a fresh token in a variable: fetched before the first connect,
// then every 30 seconds and whenever the tab returns.
let idToken = new URLSearchParams(window.location.search).get("id_token")
let liveSocket = null

const refreshToken = async () => {
  if (!window.shopify?.idToken) return
  try {
    const token = await window.shopify.idToken()
    if (token) idToken = token
  } catch (_error) {
    // Keep the last token. The server refuses it once it expires.
  }
}

// App Bridge may never answer, so a connection or a move waits for it 2 seconds
// at most.
const refreshTokenSoon = () =>
  Promise.race([refreshToken(), new Promise(resolve => setTimeout(resolve, 2_000))])

/** The parameters each live connection needs. */
export const params = () => ({id_token: idToken})

// A page that arrived without a usable token (a first load, a reload of an old
// address, a refused live connection) asks App Bridge for one and reloads with
// it. It does so at most 3 times in 5 minutes, so a token the server keeps
// refusing never loops. Outside the admin there is no App Bridge, and the page
// keeps its line that says to open the app from Shopify. A page that goes live
// clears the count.
const RELOAD_LIMIT = 3
const RELOAD_WINDOW_MS = 5 * 60_000
const RELOADS = "ash_storeroom:reloads"

const recentReloads = () => {
  try {
    const stamps = JSON.parse(sessionStorage.getItem(RELOADS) || "[]")
    return stamps.filter(stamp => Date.now() - stamp < RELOAD_WINDOW_MS)
  } catch (_error) {
    return []
  }
}

const withToken = href => {
  const url = new URL(href, window.location.href)
  if (idToken) url.searchParams.set("id_token", idToken)
  return url.toString()
}

const reloadWithToken = async () => {
  const stamps = recentReloads()
  if (!window.shopify?.idToken || stamps.length >= RELOAD_LIMIT) return
  await refreshToken()
  if (!idToken) return
  try {
    sessionStorage.setItem(RELOADS, JSON.stringify([...stamps, Date.now()]))
  } catch (_error) {
    // With storage blocked we could not count, so we do not reload.
    return
  }
  window.location.replace(withToken(window.location.href))
}

// Once the page is live, the token leaves the address, so a later reload does
// not carry one that has expired. A refused connection never gets this far.
const onLive = () => {
  if (!document.querySelector("[data-phx-main].phx-connected")) return
  try {
    sessionStorage.removeItem(RELOADS)
  } catch (_error) {
    // Storage is blocked, and so there is no count.
  }
  const url = new URL(window.location.href)
  if (!url.searchParams.has("id_token")) return
  url.searchParams.delete("id_token")
  window.history.replaceState(window.history.state, "", url)
}

// Links in the page and in the admin's menu change pages in place, over the
// connection we have. A plain link would load a page with no token. A tab that
// slept holds an expired one, so we ask for a fresh one before each move and
// wait at most 2 seconds for it. Of two quick clicks, the last one wins. App
// Bridge asks about unsaved changes only on moves it sees, so we ask before
// ours.
let lastMove = 0

const openInPlace = async (href, replace = false) => {
  const move = ++lastMove
  await confirmLeave()
  await refreshTokenSoon()
  if (move !== lastMove) return
  // The merchant may have typed again while we waited.
  await confirmLeave()
  if (move !== lastMove) return
  if (liveSocket?.isConnected()) return liveSocket.js().navigate(href, {replace})
  window.location.assign(withToken(href))
}

// The address of a link to another page of this app in this frame, or null.
// Shopify's own pages open in the top window.
const ownPage = link => {
  const href = link?.getAttribute?.("href")
  if (!href || !["", "_self"].includes(link.getAttribute("target") || "")) return null
  const url = new URL(href, window.location.href)
  return url.origin === window.location.origin ? url.href : null
}

const onClick = event => {
  if (event.defaultPrevented || event.button !== 0) return
  // A merchant who holds a key asks for a new tab or window.
  if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
  // LiveView follows its own links and asks nobody. So we take them while there
  // is something to lose, before the click reaches LiveView on the window.
  const links = "s-link[href], s-button[href]" + (shown ? ", a[data-phx-link=redirect]" : "")
  const link = event.target.closest?.(links)
  const href = ownPage(link)
  if (!href) return
  event.preventDefault()
  if (link.localName === "a") event.stopPropagation()
  openInPlace(href, link.getAttribute("data-phx-link-state") === "replace")
}

// A press of a marked button, or a submit of a marked form, brings a fresh ID
// token to its event, so the server can act with the staff member's own rights.
// A token lives about a minute and App Bridge gives it only later, so we hold
// the press, ask for one and press again. LiveView reads the `phx-value-`
// attributes at once on the second press, and then the token leaves the page.
const AS_STAFF = "data-ash-storeroom-as-staff"
const TOKEN_VALUE = "phx-value-id_token"
const held = new WeakSet()
let pressingAgain = false

// What a press sends, but for what the person types. The server can draw the
// page again while we wait, and the same button may then be for another order.
const FIXED = ["hidden", "checkbox", "radio"]
const pair = ({name, value}) => [name, value]
const meaning = (el, submitter) => JSON.stringify([
  [...el.attributes].filter(({name}) => name.startsWith("phx-") || name === "value").map(pair),
  [...(el.elements ?? [])].filter(({type}) => FIXED.includes(type)).map(pair),
  submitter && pair(submitter),
])

const bringToken = async event => {
  // LiveView also takes the nearest element with the event.
  const el = event.target.closest?.(`[phx-${event.type}]`)
  if (pressingAgain || !el?.hasAttribute(AS_STAFF)) return
  event.preventDefault()
  event.stopPropagation()
  if (held.has(el)) return
  held.add(el)
  const {submitter} = event
  const pressed = meaning(el, submitter)
  await refreshTokenSoon()
  held.delete(el)
  if (!el.isConnected || meaning(el, submitter) !== pressed) return
  pressingAgain = true
  // Without a token the server refuses the call.
  if (idToken) el.setAttribute(TOKEN_VALUE, idToken)
  try {
    if (event.type === "click") el.click()
    else el.requestSubmit(submitter?.form === el ? submitter : null)
  } finally {
    el.removeAttribute(TOKEN_VALUE)
    pressingAgain = false
  }
}

// The admin draws the menu outside our frame. App Bridge fires this event on
// the menu's link, and loads the page itself unless we cancel it. The event is
// in App Bridge's script and not in Shopify's docs.
const onMenu = event => {
  const href = ownPage(event.target)
  if (!href) return
  event.preventDefault()
  openInPlace(href)
}

// LiveView finds a form's `phx-change` through the field's `form`. Shopify's own
// components take part in a form and have no such property, so they get it before
// LiveView hears of their first change.
const giveForm = ({target: field}) => {
  if (!field.localName?.startsWith("s-") || "form" in field) return
  const get = () => [...document.forms].find(form => [...form.elements].includes(field)) ?? null
  Object.defineProperty(field, "form", {configurable: true, get})
}

// A choice that joins an open page does not read the value it came with, and
// Shopify's list then sends "on" and keeps no choice picked. It reads a value we
// write, so we write each new choice's again.
const giveValues = changes => {
  for (const {addedNodes} of changes) for (const node of addedNodes) {
    if (node.nodeType !== Node.ELEMENT_NODE) continue
    for (const choice of [node, ...node.querySelectorAll("s-choice[value]")]) {
      if (!choice.matches("s-choice[value]")) continue
      const value = choice.getAttribute("value")
      choice.setAttribute("value", "")
      choice.setAttribute("value", value)
    }
  }
}

/**
 * Connects `socket`, or gets a token first when the server refused the page.
 * Call it once, and do not call `socket.connect()` yourself.
 */
export const start = async socket => {
  liveSocket = socket
  if (document.querySelector("[data-ash-storeroom-needs-token]")) return reloadWithToken()

  window.addEventListener("input", giveForm, true)
  window.addEventListener("change", giveForm, true)
  new MutationObserver(giveValues).observe(document, {childList: true, subtree: true})
  // Before the element's own listeners, so they run once, on the second press.
  document.addEventListener("click", bringToken, true)
  document.addEventListener("submit", bringToken, true)
  document.addEventListener("click", onClick)
  document.addEventListener("shopify:navigate", onMenu)
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") refreshToken()
  })
  setInterval(refreshToken, 30_000)

  await refreshTokenSoon()
  window.addEventListener("phx:page-loading-stop", onLive)
  socket.connect()
}

// Shopify's save bar. The admin draws the bar, with our `ui-save-bar` element's
// two buttons in it. It shows once a merchant changes a field, and goes only
// when the server says the form is saved, or on Discard. Shopify's own
// `data-save-bar` would count the form as saved before the server answered.
const forms = new Set()
const bar = () => document.querySelector("ui-save-bar")
const fields = form => [...form.elements].filter(({name}) => name)
// A checkbox's answer is whether it is ticked. Its value never changes.
const isBox = field => field.localName === "s-checkbox" || ["checkbox", "radio"].includes(field.type)
// A list with several answers is one text here, so two of them compare.
const isList = field => field.localName === "select" && field.multiple
const chosen = (field, key) =>
  JSON.stringify([...field.options].filter(option => option[key]).map(({value}) => value))
const current = field => {
  if (isBox(field)) return field.checked
  return isList(field) ? chosen(field, "selected") : field.value ?? ""
}
// Nothing for a field that has no default, such as a button.
const stored = field => {
  if (isBox(field)) return field.defaultChecked
  if (isList(field)) return chosen(field, "defaultSelected")
  if (field.localName === "select") {
    const option = [...field.options].find(option => option.defaultSelected) ?? field.options[0]
    return option?.value ?? ""
  }
  return field.type === "hidden" ? field.value : field.defaultValue
}
const put = (field, value) => {
  if (isBox(field)) field.checked = value
  else if (isList(field)) {
    const values = JSON.parse(value)
    for (const option of field.options) option.selected = values.includes(option.value)
  } else field.value = value
}

// What each form knows: `saved` holds each field's stored value, and `edited`
// the fields a merchant has changed. A field's own default cannot tell, because
// the server writes a refused value back into the page too.
const learn = ({el, saved, edited}) => fields(el).forEach(field => {
  if (!edited.has(field)) saved.set(field, stored(field) ?? current(field))
})
const unsaved = ({el, saved, edited}) => fields(el).some(field =>
  field.hasAttribute("error") || edited.has(field) && current(field) !== saved.get(field))

let shown = false

const show = wanted => {
  if (wanted === shown || !bar()) return
  shown = wanted
  window.shopify?.saveBar?.[wanted ? "show" : "hide"](bar().id).catch(() => {
    // The admin showed no bar, so the next change asks for it again.
    if (wanted) shown = false
  })
}

const refresh = () => show([...forms].some(unsaved))

const putBack = () => forms.forEach(({el, saved, edited}) => {
  edited.forEach(field => put(field, saved.get(field)))
  edited.clear()
  fields(el).forEach(field => field.removeAttribute("error"))
})

/**
 * Asks the merchant about unsaved changes. It resolves at once when there are
 * none, and never when they choose to stay. Call it before you move them away
 * yourself.
 */
export const confirmLeave = async () => {
  const asking = shown
  await window.shopify?.saveBar?.leaveConfirmation?.()
  if (!asking) return
  putBack()
  // Shopify hid the bar.
  shown = false
}

const SavedForm = {
  mounted() {
    this.saved = new Map()
    this.edited = new Set()
    learn(this)
    forms.add(this)
    this.onInput = ({target}) => {
      if (!this.saved.has(target)) return
      // A press on one radio button also changes the others of its group.
      const group = ({name, type}) => type === "radio" && type === target.type && name === target.name
      fields(this.el).filter(group).concat(target).forEach(field => this.edited.add(field))
      refresh()
    }
    this.el.addEventListener("input", this.onInput)
    this.el.addEventListener("change", this.onInput)
    this.el.addEventListener("submit", () => {
      // LiveView drops a second save while the first is on its way.
      if (this.el.classList.contains("phx-submit-loading")) return
      this.sent = new Map(fields(this.el).map(field => [field, current(field)]))
    })
    // The page now holds the stored values. A field the merchant changed again
    // since the save keeps what they typed.
    this.handleEvent("ash_storeroom:saved", ({form}) => {
      if (form !== this.el.id) return
      this.sent?.forEach((value, field) => {
        const now = stored(field) ?? value
        const typed = ![value, now].includes(current(field))
        if (typed) return this.saved.set(field, value)
        this.edited.delete(field)
        this.saved.set(field, now)
        put(field, now)
      })
      refresh()
    })
  },
  updated() {
    learn(this)
    refresh()
  },
  // LiveView has drawn the form again, and some edits may be gone.
  reconnected() {
    learn(this)
    refresh()
  },
  destroyed() {
    forms.delete(this)
    refresh()
  },
}

const SaveBar = {
  mounted() {
    shown = false
    const [save, discard] = this.el.querySelectorAll("button")
    save.addEventListener("click", () => {
      [...forms].filter(unsaved).forEach(({el}) => el.requestSubmit())
    })
    // The bar goes at once. The server only has its errors to take away.
    discard.addEventListener("click", () => {
      putBack()
      show(false)
      const event = this.el.dataset.discard
      if (event) this.pushEvent(event, {})?.catch?.(() => {})
    })
  },
}

/** Add these to your LiveSocket's hooks. */
export const hooks = {AshStoreroomSaveBar: SaveBar, AshStoreroomSavedForm: SavedForm}
