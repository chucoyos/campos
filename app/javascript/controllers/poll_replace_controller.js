import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static values = { active: Boolean, url: String, interval: { type: Number, default: 6000 } }

  connect() {
    if (this.activeValue) this.timer = setInterval(() => this.refresh(), this.intervalValue)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  async refresh() {
    const response = await fetch(this.hasUrlValue ? this.urlValue : window.location.href, {
      headers: { Accept: "text/html" },
      credentials: "same-origin"
    })
    if (!response.ok) return

    const page = new DOMParser().parseFromString(await response.text(), "text/html")
    const fresh = page.getElementById(this.element.id)
    if (fresh) this.element.replaceWith(fresh)
  }
}
