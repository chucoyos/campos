import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["lines", "line", "template", "totals", "unavailable", "subtotal", "tax", "total"]

  connect() {
    this.nextIndex = this.lineTargets.length
    this.calculate()
  }

  add() {
    this.linesTarget.insertAdjacentHTML("beforeend", this.templateTarget.innerHTML.replaceAll("NEW_RECORD", this.nextIndex++))
    this.calculate()
  }

  remove(event) {
    event.target.closest("fieldset").remove()
    this.calculate()
  }

  selectService(event) {
    const line = event.target.closest("fieldset")
    const option = event.target.selectedOptions[0]
    const price = line.querySelector('[data-cfdi-form-target="price"]')
    const description = line.querySelector('[data-cfdi-form-target="description"]')
    price.value = option.dataset.price || ""
    if (!description.value.trim()) description.value = option.dataset.description || ""
    this.calculate()
  }

  calculate() {
    let subtotal = 0n
    let tax = 0n
    let valid = this.lineTargets.length > 0

    for (const line of this.lineTargets) {
      const option = line.querySelector('[data-cfdi-form-target="service"]').selectedOptions[0]
      const quantity = line.querySelector('[data-cfdi-form-target="quantity"]').value
      const price = line.querySelector('[data-cfdi-form-target="price"]').value
      if (!option.value || !/^\d+$/.test(quantity) || !/^\d+(?:\.\d{1,2})?$/.test(price)) {
        valid = false
        break
      }

      const count = BigInt(quantity)
      const [whole, fraction = ""] = price.split(".")
      const cents = BigInt(whole) * 100n + BigInt(fraction.padEnd(2, "0"))
      if (count < 1n || count > 2147483647n || cents > 999999999999n || !["01", "02"].includes(option.dataset.tax)) {
        valid = false
        break
      }
      const lineSubtotal = count * cents
      subtotal += lineSubtotal
      if (option.dataset.tax === "02") tax += (lineSubtotal * 16n + 50n) / 100n
    }

    if (subtotal + tax > 999999999999999999n) valid = false
    this.totalsTarget.classList.toggle("hidden", !valid)
    this.unavailableTarget.classList.toggle("hidden", valid)
    if (!valid) return

    this.subtotalTarget.textContent = this.formatMoney(subtotal)
    this.taxTarget.textContent = this.formatMoney(tax)
    this.totalTarget.textContent = this.formatMoney(subtotal + tax)
  }

  formatMoney(cents) {
    return `$${(cents / 100n).toLocaleString("es-MX")}.${(cents % 100n).toString().padStart(2, "0")} MXN`
  }
}
