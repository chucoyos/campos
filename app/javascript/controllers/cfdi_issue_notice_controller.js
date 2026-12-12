import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["template"]
  static values = { url: String, user: String, operation: String }

  connect() {
    this.storageKey = `cfdi-issue-notices-${this.userValue}`
    this.resolvedKey = `${this.storageKey}-resolved`
    this.pending = new Set(JSON.parse(sessionStorage.getItem(this.storageKey) || "[]"))
    this.resolved = new Set(JSON.parse(sessionStorage.getItem(this.resolvedKey) || "[]"))
    if (this.operationValue && !this.resolved.has(this.operationValue)) this.pending.add(this.operationValue)
    this.save()
    this.refresh()
    this.timer = setInterval(() => this.refresh(), 6000)
  }

  disconnect() {
    clearInterval(this.timer)
    this.abortController?.abort()
  }

  async refresh() {
    if (!this.pending.size || this.loading) return

    this.loading = true
    this.abortController = new AbortController()
    try {
      const url = new URL(this.urlValue, window.location.origin)
      const ids = [...this.pending].slice(0, 50)
      ids.forEach((id) => url.searchParams.append("ids[]", id))
      const response = await fetch(url, { credentials: "same-origin", cache: "no-store", signal: this.abortController.signal })
      if (!response.ok || response.redirected) throw new Error(`HTTP ${response.status}`)

      const operations = await response.json()
      const returned = new Set(operations.map((operation) => operation.id))
      ids.filter((id) => !returned.has(id)).forEach((id) => this.resolve(id))
      operations.forEach((operation) => {
        if (operation.status === "confirmed") {
          this.resolve(operation.id)
          document.getElementById("flash-messages").append(this.templateTarget.content.cloneNode(true))
        } else if (operation.status === "failed") {
          this.resolve(operation.id)
        }
      })
      this.save()
    } catch (error) {
      if (error.name !== "AbortError") console.error("No se pudo consultar la confirmación de emisión:", error)
    } finally {
      this.loading = false
    }
  }

  save() {
    sessionStorage.setItem(this.storageKey, JSON.stringify([...this.pending]))
    sessionStorage.setItem(this.resolvedKey, JSON.stringify([...this.resolved].slice(-100)))
  }

  resolve(id) {
    this.pending.delete(id)
    this.resolved.add(id)
  }
}
