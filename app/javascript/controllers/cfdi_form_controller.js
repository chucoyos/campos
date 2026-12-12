import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = [
    "editor", "service", "quantity", "price", "description",
    "items", "item", "template", "noticeTemplate", "empty", "totals", "unavailable", "subtotal", "tax", "total"
  ]

  connect() {
    this.nextIndex = this.itemTargets.length
    this.calculate()
  }

  add() {
    if (!this.editorValid()) return

    const option = this.serviceTarget.selectedOptions[0]
    this.itemsTarget.insertAdjacentHTML("beforeend", this.templateTarget.innerHTML.replaceAll("NEW_RECORD", this.nextIndex++))
    const item = this.itemsTarget.lastElementChild
    item.dataset.tax = option.dataset.tax
    this.setSlot(item, "service_catalog_item_id", option.value)
    this.setSlot(item, "quantity", this.quantityTarget.value)
    this.setSlot(item, "unit_price", this.priceTarget.value)
    this.setSlot(item, "description", this.descriptionTarget.value.trim())
    this.setSlot(item, "name", option.dataset.description)
    this.setSlot(item, "description_text", this.descriptionTarget.value.trim())
    this.setSlot(item, "amount", `${this.quantityTarget.value} × ${this.formatPrice(this.priceTarget.value)}`)
    this.setSlot(item, "row_quantity", this.quantityTarget.value)
    this.setSlot(item, "row_unit", option.dataset.unitLabel)
    this.setSlot(item, "row_tax", option.dataset.taxLabel)
    this.setSlot(item, "row_amount", this.formatPrice(Number(this.quantityTarget.value) * Number(this.priceTarget.value)))

    this.resetEditor()
    this.calculate()
    const messages = document.getElementById("flash-messages")
    messages.querySelector("[data-cfdi-line-notice]")?.remove()
    const notice = this.noticeTemplateTarget.content.firstElementChild.cloneNode(true)
    notice.dataset.cfdiLineNotice = ""
    messages.append(notice)
    item.scrollIntoView({ block: "center", behavior: "auto" })
  }

  editLine(event) {
    const item = this.itemOf(event)
    this.serviceTarget.value = this.slot(item, "service_catalog_item_id").value
    this.quantityTarget.value = this.slot(item, "quantity").value
    this.priceTarget.value = this.slot(item, "unit_price").value
    this.descriptionTarget.value = this.slot(item, "description").value
    item.remove()
    this.calculate()
    this.serviceTarget.focus()
  }

  removeLine(event) {
    this.itemOf(event).remove()
    this.calculate()
  }

  toggleMenu(event) {
    const menu = event.currentTarget.parentElement.querySelector('[role="menu"]')
    this.element.querySelectorAll('[role="menu"]').forEach((other) => {
      if (other !== menu) other.classList.add("hidden")
    })
    menu.classList.toggle("hidden")
  }

  selectService(event) {
    const option = event.target.selectedOptions[0]
    this.priceTarget.value = option.dataset.price || ""
    if (!this.descriptionTarget.value.trim()) this.descriptionTarget.value = option.dataset.description || ""
  }

  editorValid() {
    const fields = this.editorTarget.querySelectorAll("select, input, textarea")
    return [...fields].every((field) => {
      field.required = true
      const valid = field.reportValidity()
      field.required = false
      return valid
    })
  }

  resetEditor() {
    this.serviceTarget.value = ""
    this.quantityTarget.value = "1"
    this.priceTarget.value = ""
    this.descriptionTarget.value = ""
    this.serviceTarget.focus({ preventScroll: true })
  }

  itemOf(event) {
    return event.currentTarget.closest('[data-cfdi-form-target="item"]')
  }

  slot(item, name) {
    return item.querySelector(`[data-field="${name}"]`)
  }

  setSlot(item, name, value) {
    const element = this.slot(item, name)
    if (element.tagName === "INPUT") element.value = value
    else element.textContent = value
  }

  formatPrice(value) {
    return `$${Number(value).toLocaleString("es-MX", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`
  }

  calculate() {
    let subtotal = 0n
    let tax = 0n
    let valid = this.itemTargets.length > 0

    for (const item of this.itemTargets) {
      const serviceId = this.slot(item, "service_catalog_item_id").value
      const quantity = this.slot(item, "quantity").value
      const price = this.slot(item, "unit_price").value
      const taxCode = item.dataset.tax
      if (!serviceId || !/^\d+$/.test(quantity) || !/^\d+(?:\.\d{1,2})?$/.test(price)) {
        valid = false
        break
      }

      const count = BigInt(quantity)
      const [whole, fraction = ""] = price.split(".")
      const cents = BigInt(whole) * 100n + BigInt(fraction.padEnd(2, "0"))
      if (count < 1n || count > 2147483647n || cents > 999999999999n || !["01", "02"].includes(taxCode)) {
        valid = false
        break
      }
      const lineSubtotal = count * cents
      subtotal += lineSubtotal
      if (taxCode === "02") tax += (lineSubtotal * 16n + 50n) / 100n
    }

    if (subtotal + tax > 999999999999999999n) valid = false
    this.itemTargets.forEach((item, position) => this.setSlot(item, "row_number", position + 1))
    this.itemsTarget.toggleAttribute("data-empty", this.itemTargets.length === 0)
    this.emptyTarget.classList.toggle("hidden", this.itemTargets.length > 0)
    this.totalsTarget.classList.toggle("hidden", !valid)
    this.unavailableTarget.classList.toggle("hidden", valid || this.itemTargets.length === 0)
    if (!valid) return

    this.subtotalTarget.textContent = this.formatMoney(subtotal)
    this.taxTarget.textContent = this.formatMoney(tax)
    this.totalTarget.textContent = this.formatMoney(subtotal + tax)
  }

  formatMoney(cents) {
    return `$${(cents / 100n).toLocaleString("es-MX")}.${(cents % 100n).toString().padStart(2, "0")} MXN`
  }
}
