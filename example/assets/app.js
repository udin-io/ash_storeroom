import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks, params, start} from "ash_storeroom"

const liveSocket = new LiveSocket("/live", Socket, {params, hooks})
start(liveSocket)
