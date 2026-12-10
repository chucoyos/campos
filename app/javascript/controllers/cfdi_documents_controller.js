import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static values = { url: String }

  connect() {
    this.observer = new MutationObserver(() => this.refresh())
    this.observer.observe(this.element, { childList: true })
    this.updateTimer()
    this.refresh()
  }

  disconnect() {
    this.observer.disconnect()
    clearInterval(this.timer)
    this.abortController?.abort()
  }

  visibilityChanged() {
    if (!document.hidden) this.refresh()
  }

  async refresh() {
    if (this.loading) {
      this.refreshAgain = true
      return
    }

    this.loading = true
    this.abortController = new AbortController()
    try {
      const response = await fetch(this.urlValue, {
        headers: { Accept: "text/html" },
        credentials: "same-origin",
        cache: "no-store",
        signal: this.abortController.signal
      })
      if (!response.ok || response.redirected) throw new Error(`HTTP ${response.status}`)

      const page = new DOMParser().parseFromString(await response.text(), "text/html")
      const fresh = page.getElementById("cfdi_documents_content")
      const current = this.element.querySelector("#cfdi_documents_content")
      const freshActions = page.getElementById("cfdi_invoice_actions")
      const currentActions = this.element.querySelector("#cfdi_invoice_actions")
      if (!fresh || !current || !freshActions || !currentActions) throw new Error("Sección de documentos no disponible")

      this.observer.disconnect()
      if (current.dataset.cfdiDocumentsState !== fresh.dataset.cfdiDocumentsState) {
        current.replaceWith(fresh)
      }
      if (!currentActions.querySelector("dialog[open]") && currentActions.dataset.cfdiActionsState !== freshActions.dataset.cfdiActionsState) {
        currentActions.replaceWith(freshActions)
      }
      this.observer.observe(this.element, { childList: true })
      this.updateTimer()
    } catch (error) {
      if (error.name !== "AbortError") console.error("No se pudo actualizar la sección de documentos:", error)
    } finally {
      this.loading = false
      if (this.refreshAgain && this.element.isConnected) {
        this.refreshAgain = false
        this.refresh()
      }
    }
  }

  updateTimer() {
    clearInterval(this.timer)
    if (this.element.querySelector("#cfdi_documents_content")?.dataset.cfdiDocumentsActive === "true") {
      this.timer = setInterval(() => this.refresh(), 6000)
    }
  }
}
