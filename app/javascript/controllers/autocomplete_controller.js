import { Controller } from "@hotwired/stimulus"

// Selector con búsqueda local o remota que guarda el valor elegido en un campo oculto.
export default class extends Controller {
  static targets = [ "input", "value", "list", "clear", "empty", "error", "loading" ]
  static values = { options: Array, max: { type: Number, default: 6 }, required: Boolean, url: String }

  connect() {
    this.index = -1
    this.matches = []
    this.selected = this.optionsValue.find((option) => String(option.value) === this.valueTarget.value) || null
    this.syncInput()
    this.validate()
  }

  disconnect() {
    this.cancelSearch()
  }

  open() {
    this.filter(this.selected && this.inputTarget.value === this.selected.label ? "" : this.inputTarget.value)
  }

  input() {
    this.selected = null
    this.valueTarget.value = ""
    this.validate()
    this.filter(this.inputTarget.value)
    this.toggleClear()
  }

  keydown(event) {
    const isOpen = !this.listTarget.hidden
    switch (event.key) {
      case "ArrowDown":
        event.preventDefault()
        if (!isOpen) this.open()
        else this.move(1)
        break
      case "ArrowUp":
        event.preventDefault()
        if (!isOpen) this.open()
        else this.move(-1)
        break
      case "Enter":
        if (isOpen && this.matches[this.index]) {
          event.preventDefault()
          this.select(this.matches[this.index])
        }
        break
      case "Escape":
        if (isOpen || this.hasUrlValue) {
          event.preventDefault()
          this.close()
          this.syncInput()
        }
        break
      case "Tab":
        this.commitOnLeave()
        break
    }
  }

  blur() {
    // Espera al clic en una opción antes de cerrar la lista.
    if (this.hasUrlValue) this.cancelSearch()
    setTimeout(() => {
      if (document.activeElement !== this.inputTarget) this.commitOnLeave()
    }, 120)
  }

  pick(event) {
    event.preventDefault()
    const option = this.matches[Number(event.currentTarget.dataset.index)]
    if (option) this.select(option)
  }

  clear() {
    this.selected = null
    this.valueTarget.value = ""
    this.inputTarget.value = ""
    this.validate()
    this.toggleClear()
    this.inputTarget.focus()
    this.filter("")
  }

  select(option) {
    this.selected = option
    this.valueTarget.value = option.value
    this.inputTarget.value = option.label
    this.validate()
    this.toggleClear()
    this.close()
    this.valueTarget.dispatchEvent(new Event("change", { bubbles: true }))
  }

  commitOnLeave() {
    if (!this.selected) {
      const options = this.hasUrlValue ? this.matches : this.optionsValue
      const exact = options.find((option) => this.normalize(option.label) === this.normalize(this.inputTarget.value))
      if (exact) this.select(exact)
    }
    this.close()
    this.syncInput()
  }

  filter(query) {
    if (this.hasUrlValue) {
      this.search(query)
      return
    }
    const term = this.normalize(query)
    const starts = []
    const contains = []
    for (const option of this.optionsValue) {
      const label = this.normalize(option.label)
      if (term === "" || label.startsWith(term)) starts.push(option)
      else if (label.includes(term)) contains.push(option)
      if (starts.length >= this.maxValue && term === "") break
    }
    this.matches = starts.concat(contains).slice(0, this.maxValue)
    this.index = this.matches.length > 0 ? 0 : -1
    this.render(term)
  }

  search(query) {
    this.cancelSearch()
    this.errorTarget.hidden = true
    this.matches = []
    this.index = -1
    if (query.trim().length < 2) {
      this.close()
      return
    }

    this.listTarget.hidden = true
    this.inputTarget.setAttribute("aria-expanded", "false")
    this.inputTarget.removeAttribute("aria-activedescendant")
    this.inputTarget.setAttribute("aria-busy", "true")
    this.loadingTarget.hidden = false
    this.searchTimer = setTimeout(async () => {
      const request = new AbortController()
      this.searchRequest = request
      const url = new URL(this.urlValue, window.location.origin)
      url.searchParams.set("q", query)
      try {
        const response = await fetch(url, { signal: request.signal, headers: { Accept: "application/json" } })
        if (!response.ok || response.redirected) throw new Error(`HTTP ${response.status}`)
        const options = await response.json()
        if (request.signal.aborted) return
        this.finishSearch()
        this.matches = options.slice(0, 20)
        this.index = this.matches.length > 0 ? 0 : -1
        this.render(this.normalize(query))
      } catch (error) {
        if (request.signal.aborted || error.name === "AbortError") return
        this.finishSearch()
        console.error("No se pudo buscar mercancía", error)
        this.errorTarget.textContent = this.element.dataset.autocompleteSearchError
        this.errorTarget.hidden = false
      }
    }, 200)
  }

  cancelSearch() {
    clearTimeout(this.searchTimer)
    this.searchRequest?.abort()
    if (this.hasLoadingTarget) this.finishSearch()
  }

  finishSearch() {
    this.loadingTarget.hidden = true
    this.inputTarget.removeAttribute("aria-busy")
  }

  render(term) {
    this.listTarget.querySelectorAll("[data-option]").forEach((node) => node.remove())
    this.matches.forEach((option, position) => {
      const item = document.createElement("li")
      item.id = `${this.listTarget.id}-option-${position}`
      item.dataset.option = ""
      item.dataset.index = position
      item.setAttribute("role", "option")
      item.className = "flex min-h-12 cursor-pointer items-center px-4 text-sm text-slate-800 transition-colors duration-200 ease-out"
      item.dataset.action = "mousedown->autocomplete#pick mousemove->autocomplete#hover"
      this.fillLabel(item, option.label, term)
      this.listTarget.insertBefore(item, this.emptyTarget)
    })
    this.emptyTarget.hidden = this.matches.length > 0
    this.listTarget.hidden = false
    this.inputTarget.setAttribute("aria-expanded", "true")
    this.paint()
  }

  fillLabel(item, label, term) {
    const start = term ? this.normalize(label).indexOf(term) : -1
    if (start < 0) {
      item.textContent = label
      return
    }
    const end = start + term.length
    const strong = document.createElement("span")
    strong.className = "font-semibold text-indigo-700"
    strong.textContent = label.slice(start, end)
    item.append(label.slice(0, start), strong, label.slice(end))
  }

  hover(event) {
    this.index = Number(event.currentTarget.dataset.index)
    this.paint()
  }

  move(step) {
    if (this.matches.length === 0) return
    this.index = (this.index + step + this.matches.length) % this.matches.length
    this.paint()
  }

  paint() {
    this.listTarget.querySelectorAll("[data-option]").forEach((node) => {
      const active = Number(node.dataset.index) === this.index
      node.classList.toggle("bg-indigo-50", active)
      node.setAttribute("aria-selected", String(active))
      if (active) {
        this.inputTarget.setAttribute("aria-activedescendant", node.id)
        node.scrollIntoView({ block: "nearest" })
      }
    })
    if (this.index < 0) this.inputTarget.removeAttribute("aria-activedescendant")
  }

  close() {
    if (this.hasUrlValue) this.cancelSearch()
    this.listTarget.hidden = true
    this.inputTarget.setAttribute("aria-expanded", "false")
    this.inputTarget.removeAttribute("aria-activedescendant")
  }

  syncInput() {
    this.inputTarget.value = this.selected ? this.selected.label : ""
    this.toggleClear()
  }

  toggleClear() {
    this.clearTarget.hidden = this.inputTarget.value === ""
  }

  validate() {
    const missing = this.requiredValue && this.valueTarget.value === ""
    this.inputTarget.setCustomValidity(missing ? this.element.dataset.autocompleteMessage || "Selecciona una opción" : "")
  }

  normalize(text) {
    return String(text).normalize("NFD").replace(/[̀-ͯ]/g, "").toLocaleLowerCase().trim()
  }
}
