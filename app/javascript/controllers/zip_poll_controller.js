import { Controller } from "@hotwired/stimulus"

// Consulta la página mientras el ZIP se prepara y reemplaza el bloque solo cuando ya está listo.
// Tras el tiempo límite reemplaza el bloque con el estado actual para permitir reintentar.
export default class extends Controller {
  static values = { interval: { type: Number, default: 6000 }, timeout: { type: Number, default: 300000 } }

  connect() {
    this.startedAt = Date.now()
    this.timer = setInterval(() => this.refresh(), this.intervalValue)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  async refresh() {
    const timedOut = Date.now() - this.startedAt >= this.timeoutValue
    const response = await fetch(window.location.href, { headers: { Accept: "text/html" }, credentials: "same-origin" })
    if (!response.ok) return

    const page = new DOMParser().parseFromString(await response.text(), "text/html")
    const fresh = page.getElementById(this.element.id)
    if (!fresh) return

    if (timedOut || fresh.dataset.zipState === "ready") this.element.replaceWith(fresh)
  }
}
