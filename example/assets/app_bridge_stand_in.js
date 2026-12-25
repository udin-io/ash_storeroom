// Stands in for Shopify's App Bridge. The page around the frame draws the save
// bar and the menu, as the admin does.
let bar = false
const slow = new URLSearchParams(location.search).has("slow")
window.asked = 0
window.tokens = 0
const setBar = on => {
  bar = on
  window.parent.postMessage({unsaved: on}, location.origin)
}

// Outside the admin's frame there is nobody to ask for a token.
if (window.parent !== window) window.shopify = {
  idToken: async () => {
    window.tokens++
    return slow ? new Promise(() => {}) : (await fetch("/stand-in/token")).text()
  },
  saveBar: {
    show: async () => setBar(true),
    hide: async () => setBar(false),
    // The admin asks before it leaves unsaved changes. This one always leaves.
    leaveConfirmation: async () => {
      if (!bar) return
      window.asked++
      setBar(false)
    },
  },
}

window.addEventListener("message", ({origin, data}) => {
  if (origin !== location.origin) return
  const [save, discard] = document.querySelectorAll("ui-save-bar button")
  if (data.press === "save") save.click()
  if (data.press === "discard") discard.click()
  if (data.menu) {
    const link = document.querySelector(`s-app-nav s-link[href="${data.menu}"]`)
    const event = new CustomEvent("shopify:navigate", {bubbles: true, cancelable: true})
    if (link.dispatchEvent(event)) window.location.assign(data.menu)
  }
})
