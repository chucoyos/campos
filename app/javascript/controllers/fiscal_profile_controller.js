import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["country", "mexicanState", "foreignState", "stateLabel", "method", "form"]

  connect() {
    this.country()
    this.payment()
  }

  country() {
    const mexico = this.countryTarget.value === "MEX"
    this.mexicanStateTarget.disabled = !mexico
    this.mexicanStateTarget.required = mexico
    this.mexicanStateTarget.classList.toggle("hidden", !mexico)
    this.foreignStateTarget.disabled = mexico
    this.foreignStateTarget.required = !mexico
    this.foreignStateTarget.classList.toggle("hidden", mexico)
    this.stateLabelTarget.htmlFor = mexico ? this.mexicanStateTarget.id : this.foreignStateTarget.id
  }

  payment() {
    const deferred = this.methodTarget.value === "PPD"
    if (deferred) this.formTarget.value = "99"
    this.formTarget.disabled = deferred
    this.formTarget.required = !deferred
  }
}
