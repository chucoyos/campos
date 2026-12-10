import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static targets = ["motive", "replacement"]

  connect() {
    this.toggleReplacement()
  }

  toggleReplacement() {
    const required = this.motiveTarget.value === "01"
    this.replacementTarget.hidden = !required
    this.replacementTarget.querySelector("input").required = required
  }
}
