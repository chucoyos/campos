import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["user"]

  connect() {
    this.defaultConfirmation = this.element.dataset.turboConfirm
    this.update()
  }

  update() {
    this.element.dataset.turboConfirm = this.userTarget.selectedOptions[0]?.dataset.confirmation || this.defaultConfirmation
  }
}
